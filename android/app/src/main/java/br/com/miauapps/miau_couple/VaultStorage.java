package br.com.miauapps.miau_couple;

import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.security.SecureRandom;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

final class VaultStorage {
    private static final String KEY_ALIAS = "miau-couple-vault-v1";
    private static final String ALGORITHM = "AES/GCM/NoPadding";
    private static final int NONCE_BYTES = 12;
    private static final int TAG_BITS = 128;
    static final int MAX_BYTES = 8 * 1024 * 1024;
    private static final byte[] WRAP_CONTEXT = "miau-couple/wrapped-key/v1".getBytes(StandardCharsets.UTF_8);
    private static final byte[] DATA_CONTEXT = "miau-couple/snapshot/v1".getBytes(StandardCharsets.UTF_8);
    private static final byte[] LAN_CONTEXT = "miau-couple/lan-state/v1".getBytes(StandardCharsets.UTF_8);
    private static final byte[] SHARED_CONTEXT = "miau-couple/shared-journal/v2".getBytes(StandardCharsets.UTF_8);
    private final AtomicFile lan;
    private final AtomicFile shared;
    private final AtomicFile wrapped;
    private final AtomicFile snapshot;
    private byte[] sessionKey;

    VaultStorage(File directory) {
        wrapped = new AtomicFile(new File(directory, "wrapped-key.v1"));
        lan = new AtomicFile(new File(directory, "lan-state.v1"));
        shared = new AtomicFile(new File(directory, "shared-journal.v2"));
        snapshot = new AtomicFile(new File(directory, "snapshot.v1"));
    }

    UnlockOperation prepareUnlock() throws Exception {
        boolean existing = wrapped.getBaseFile().exists();
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        if ((existing && !store.containsAlias(KEY_ALIAS)) || (!existing && (snapshot.getBaseFile().exists() || lan.getBaseFile().exists() || shared.getBaseFile().exists()))) {
            throw new IllegalStateException("Missing vault key");
        }
        if (!store.containsAlias(KEY_ALIAS)) {
            KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
            generator.init(new KeyGenParameterSpec.Builder(KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(true)
                .setUserAuthenticationParameters(0,
                    KeyProperties.AUTH_BIOMETRIC_STRONG | KeyProperties.AUTH_DEVICE_CREDENTIAL)
                .build());
            generator.generateKey();
        }
        SecretKey wrappingKey = (SecretKey) store.getKey(KEY_ALIAS, null);
        return new UnlockOperation(
            newCipher(wrappingKey, existing ? wrapped.readFully() : null), existing);
    }

    record UnlockOperation(Cipher cipher, boolean existing) {}

    synchronized String completeUnlock(UnlockOperation operation, Cipher authenticatedCipher) throws Exception {
        byte[] key;
        if (operation.existing()) {
            byte[] stored = wrapped.readFully();
            authenticatedCipher.updateAAD(WRAP_CONTEXT);
            key = authenticatedCipher.doFinal(stored, NONCE_BYTES, stored.length - NONCE_BYTES);
        } else {
            key = new byte[32];
            new SecureRandom().nextBytes(key);
            try {
                atomicWrite(wrapped, encrypt(authenticatedCipher, WRAP_CONTEXT, key));
            } catch (Exception failure) {
                Arrays.fill(key, (byte) 0);
                throw failure;
            }
        }
        lock();
        sessionKey = key;
        try {
            return snapshot.getBaseFile().exists() ? read() : null;
        } catch (Exception failure) {
            lock();
            throw failure;
        }
    }

    synchronized void lock() {
        if (sessionKey != null) {
            Arrays.fill(sessionKey, (byte) 0);
            sessionKey = null;
        }
    }

    synchronized boolean isUnlocked() {
        return sessionKey != null;
    }

    private SecretKey dataKey() {
        if (!isUnlocked()) throw new IllegalStateException("Vault locked");
        return new SecretKeySpec(sessionKey, "AES");
    }

    synchronized String read() throws Exception {
        byte[] encrypted = snapshot.readFully();
        Cipher cipher = newCipher(dataKey(), encrypted);
        cipher.updateAAD(DATA_CONTEXT);
        byte[] plain = cipher.doFinal(encrypted, NONCE_BYTES, encrypted.length - NONCE_BYTES);
        try {
            return new String(plain, StandardCharsets.UTF_8);
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    synchronized void save(String json) throws Exception {
        byte[] plain = json.getBytes(StandardCharsets.UTF_8);
        try {
            if (plain.length > MAX_BYTES) throw new IOException("Vault size limit");
            atomicWrite(snapshot, encrypt(newCipher(dataKey(), null), DATA_CONTEXT, plain));
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    synchronized LanState readLan() throws Exception {
        SecretKey key = dataKey();
        byte[] encrypted;
        try {
            // AtomicFile.openRead also performs Android's legacy backup recovery.
            encrypted = lan.readFully();
        } catch (java.io.FileNotFoundException absent) {
            if (lan.getBaseFile().exists()) throw absent;
            return LanState.EMPTY;
        }
        if (encrypted.length > 1024) throw new IOException("LAN state size limit");
        Cipher cipher = newCipher(key, encrypted);
        cipher.updateAAD(LAN_CONTEXT);
        byte[] plain = cipher.doFinal(encrypted, NONCE_BYTES, encrypted.length - NONCE_BYTES);
        try {
            return LanState.decode(new String(plain, StandardCharsets.UTF_8));
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    synchronized void saveLan(LanState state) throws Exception {
        byte[] plain = state.encode().getBytes(StandardCharsets.UTF_8);
        try {
            if (plain.length > 512) throw new IOException("LAN state size limit");
            atomicWrite(lan, encrypt(newCipher(dataKey(), null), LAN_CONTEXT, plain));
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    private LanState requirePair(String epoch, String peer) throws Exception {
        LanState state = readLan();
        if (!state.paired() || !state.epoch().equals(epoch) || !state.pin().equals(peer))
            throw new IOException("Shared journal has no active peer");
        return state;
    }

    /**
     * Initializing a v2 pairing is two ordered durable writes: journal, then
     * state marker. No message or projection can escape before both succeed.
     * If the marker exists but the journal is missing/corrupt, never recreate
     * it under the same epoch. If process dies between writes, authenticate the
     * existing exact journal before completing its marker on next open.
     */
    synchronized SharedJournal openShared(String epoch, String own, String peer) throws Exception {
        LanState state = requirePair(epoch, peer);
        SecretKey key = dataKey();
        SharedJournal journal;
        byte[] sealed;
        try {
            sealed = readSharedSealed();
        } catch (java.io.FileNotFoundException absent) {
            if (shared.getBaseFile().exists() || state.sharedRequired()) throw absent;
            journal = new SharedJournal(epoch, own, peer);
            saveSharedBytes(key, journal);
            saveLan(state.requireShared());
            return journal;
        }
        Cipher cipher = newCipher(key, sealed);
        cipher.updateAAD(SHARED_CONTEXT);
        byte[] plain = cipher.doFinal(sealed, NONCE_BYTES, sealed.length - NONCE_BYTES);
        try {
            journal = SharedJournal.decode(plain, epoch, own, peer);
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
        if (!state.sharedRequired()) saveLan(state.requireShared());
        return journal;
    }

    synchronized void saveShared(SharedJournal candidate, String own) throws Exception {
        LanState state = requirePair(candidate.epoch(), candidate.peer());
        if (!state.sharedRequired() || !candidate.own().equals(own))
            throw new IOException("Wrong shared journal identity");
        saveSharedBytes(dataKey(), candidate);
    }

    private void saveSharedBytes(SecretKey key, SharedJournal journal) throws Exception {
        byte[] plain = journal.encode();
        try {
            if (plain.length > SharedJournal.MAX_STATE_BYTES) throw new IOException("Shared journal limit");
            atomicWrite(shared, encrypt(newCipher(key, null), SHARED_CONTEXT, plain));
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    private byte[] readSharedSealed() throws Exception {
        try (java.io.FileInputStream in = shared.openRead()) {
            long length = in.getChannel().size();
            if (length < NONCE_BYTES + TAG_BITS / 8 ||
                    length > SharedJournal.MAX_STATE_BYTES + NONCE_BYTES + TAG_BITS / 8)
                throw new IOException("Shared journal container size");
            byte[] sealed = new byte[(int) length];
            new java.io.DataInputStream(in).readFully(sealed);
            if (in.read() != -1) throw new IOException("Shared journal changed during read");
            return sealed;
        }
    }

    /** Only after the old pairing is durably revoked, never on ordinary lock. */
    synchronized void discardSharedAfterForget() throws Exception {
        if (readLan().paired()) throw new IOException("Pair still active");
        shared.delete();
        if (shared.getBaseFile().exists()) throw new IOException("Shared journal removal failed");
    }

    private static Cipher newCipher(SecretKey key, byte[] sealed) throws Exception {
        Cipher cipher = Cipher.getInstance(ALGORITHM);
        if (sealed == null) {
            cipher.init(Cipher.ENCRYPT_MODE, key);
        } else {
            if (sealed.length < NONCE_BYTES + TAG_BITS / 8) throw new IOException("Invalid vault file");
            cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(TAG_BITS, sealed, 0, NONCE_BYTES));
        }
        return cipher;
    }

    private static byte[] encrypt(Cipher cipher, byte[] context, byte[] plain) throws Exception {
        byte[] iv = cipher.getIV();
        if (iv.length != NONCE_BYTES || cipher.getParameters()
            .getParameterSpec(GCMParameterSpec.class).getTLen() != TAG_BITS) {
            throw new IllegalStateException("Unexpected AES-GCM parameters");
        }
        cipher.updateAAD(context);
        byte[] encrypted = cipher.doFinal(plain);
        return ByteBuffer.allocate(iv.length + encrypted.length).put(iv).put(encrypted).array();
    }

    private static void atomicWrite(AtomicFile file, byte[] bytes) throws IOException {
        FileOutputStream stream = file.startWrite();
        try {
            stream.write(bytes);
            stream.getFD().sync();
            file.finishWrite(stream);
        } catch (IOException | RuntimeException failure) {
            file.failWrite(stream);
            throw failure;
        }
        // AtomicFile.finishWrite logs rename errors; verify the committed bytes before reporting success.
        if (!Arrays.equals(file.readFully(), bytes)) throw new IOException("Vault commit failed");
    }
}
