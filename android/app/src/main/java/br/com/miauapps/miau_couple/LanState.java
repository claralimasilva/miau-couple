package br.com.miauapps.miau_couple;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Set;
import java.util.UUID;

/** Legacy mood wire contract and durable pairing marker. Never accepts CoupleData. */
record LanState(String pin, String epoch, long issued, long pending, String mood,
                long received, String peerMood, long receivedAt, boolean sharedRequired) {
    LanState(String pin, String epoch, long issued, long pending, String mood,
             long received, String peerMood, long receivedAt) {
        this(pin, epoch, issued, pending, mood, received, peerMood, receivedAt, false);
    }
    static final Set<String> MOODS = Set.of("happy", "love", "sad", "angry", "scared", "shocked");
    static final LanState EMPTY = new LanState("", "", 0, 0, "", 0, "", 0);

    LanState {
        if (pin.isEmpty()) {
            if (!epoch.isEmpty() || issued != 0 || pending != 0 || !mood.isEmpty() ||
                received != 0 || !peerMood.isEmpty() || receivedAt != 0 || sharedRequired)
                throw new IllegalArgumentException("Invalid empty state");
        } else if (!validPin(pin) || !validId(epoch) || issued < 0 || pending < 0 ||
            pending > issued || received < 0 || receivedAt < 0 ||
            (pending == 0 ? !mood.isEmpty() : !MOODS.contains(mood)) ||
            (received == 0 ? (!peerMood.isEmpty() || receivedAt != 0) :
                (!MOODS.contains(peerMood) || receivedAt == 0))) {
            throw new IllegalArgumentException("Invalid peer state");
        }
    }

    boolean paired() { return !pin.isEmpty(); }

    LanState requireShared() {
        if (!paired()) throw new IllegalStateException("No peer");
        if (sharedRequired) return this;
        return new LanState(pin, epoch, issued, pending, mood, received, peerMood, receivedAt, true);
    }

    static boolean validPin(String value) { return value.matches("[0-9a-f]{64}"); }

    static boolean validId(String value) {
        try { return UUID.fromString(value).toString().equals(value); }
        catch (IllegalArgumentException failure) { return false; }
    }

    LanState pair(String peer, String newEpoch) {
        if (paired()) {
            if (!pin.equals(peer) || !epoch.equals(newEpoch))
                throw new IllegalStateException("Old or different peer");
            return this;
        }
        return new LanState(peer, newEpoch, 0, 0, "", 0, "", 0);
    }

    LanState queue(String value) {
        if (!paired() || !MOODS.contains(value) || issued == Long.MAX_VALUE)
            throw new IllegalArgumentException("Invalid mood");
        long next = issued + 1;
        return new LanState(pin, epoch, next, next, value, received, peerMood, receivedAt, sharedRequired);
    }

    record Frame(String epoch, long sequence, String mood, long ack) {
        Frame {
            if (!validId(epoch) || sequence < 0 || ack < 0 ||
                (sequence == 0 ? !mood.isEmpty() : !MOODS.contains(mood)))
                throw new IllegalArgumentException("Invalid frame");
        }
    }

    Frame frame() {
        if (!paired()) throw new IllegalStateException("No peer");
        return new Frame(epoch, pending, mood, received);
    }

    LanState receive(Frame frame, long now) {
        if (!paired() || !epoch.equals(frame.epoch()) || frame.ack() > issued)
            throw new IllegalArgumentException("Wrong epoch or acknowledgement");
        long nextPending = pending;
        String nextMood = mood;
        if (pending != 0 && frame.ack() == pending) {
            nextPending = 0;
            nextMood = "";
        }
        long nextReceived = received, nextAt = receivedAt;
        String nextPeerMood = peerMood;
        if (frame.sequence() > received) {
            if (now <= 0) throw new IllegalArgumentException("Invalid clock");
            nextReceived = frame.sequence();
            nextPeerMood = frame.mood();
            nextAt = now;
        } else if (frame.sequence() != 0 && frame.sequence() == received &&
                   !frame.mood().equals(peerMood)) {
            throw new IllegalArgumentException("Conflicting duplicate");
        }
        return new LanState(pin, epoch, issued, nextPending, nextMood,
            nextReceived, nextPeerMood, nextAt, sharedRequired);
    }

    String encode() {
        return String.join("\n", sharedRequired ? "miau-lan-state-v2" : "miau-lan-state-v1", pin, epoch,
            Long.toString(issued), Long.toString(pending), mood,
            Long.toString(received), peerMood, Long.toString(receivedAt));
    }

    static LanState decode(String raw) {
        if (raw == null) return EMPTY;
        if (raw.length() > 512) throw new IllegalArgumentException("Invalid state length");
        String[] parts = raw.split("\n", -1);
        if (parts.length != 9 || (!parts[0].equals("miau-lan-state-v1") &&
                !parts[0].equals("miau-lan-state-v2")))
            throw new IllegalArgumentException("Invalid version");
        return new LanState(parts[1], parts[2], Long.parseLong(parts[3]),
            Long.parseLong(parts[4]), parts[5], Long.parseLong(parts[6]), parts[7],
            Long.parseLong(parts[8]), parts[0].equals("miau-lan-state-v2"));
    }

    static String hex(byte[] bytes, int count) {
        final char[] alphabet = "0123456789abcdef".toCharArray();
        char[] result = new char[count * 2];
        for (int i = 0; i < count; i++) {
            result[i * 2] = alphabet[(bytes[i] & 0xff) >>> 4];
            result[i * 2 + 1] = alphabet[bytes[i] & 15];
        }
        return new String(result);
    }

    static String nonce() {
        byte[] bytes = new byte[16];
        new SecureRandom().nextBytes(bytes);
        return hex(bytes, bytes.length);
    }

    static boolean validNonce(String value) { return value.matches("[0-9a-f]{32}"); }

    static String confirmationCode(String serverPin, String clientPin, String invite,
                                   String serverNonce, String clientNonce) throws Exception {
        if (!validPin(serverPin) || !validPin(clientPin) || !validId(invite) ||
            !validNonce(serverNonce) || !validNonce(clientNonce) || serverPin.equals(clientPin))
            throw new IllegalArgumentException("Invalid confirmation");
        byte[] digest = MessageDigest.getInstance("SHA-256").digest(String.join("\n",
            "miau-couple/lan-confirmation/v1", serverPin, clientPin, invite,
            serverNonce, clientNonce).getBytes(StandardCharsets.US_ASCII));
        // 40 bits of the transcript digest, grouped for physical comparison.
        String hex = hex(digest, 5).toUpperCase(java.util.Locale.ROOT);
        return hex.substring(0, 5) + " " + hex.substring(5);
    }

    static String sharedConfirmationCode(String serverPin, String clientPin, String invite,
                                         String epoch, String serverNonce, String clientNonce) throws Exception {
        if (!validPin(serverPin) || !validPin(clientPin) || !validId(invite) || !validId(epoch) ||
            !validNonce(serverNonce) || !validNonce(clientNonce) || serverPin.equals(clientPin))
            throw new IllegalArgumentException("Invalid shared confirmation");
        byte[] digest = MessageDigest.getInstance("SHA-256").digest(String.join("\n",
            "miau-couple/lan-confirmation/v2", "miau-couple-lan-v2", serverPin, clientPin,
            invite, epoch, serverNonce, clientNonce).getBytes(StandardCharsets.US_ASCII));
        String code = hex(digest, 5).toUpperCase(java.util.Locale.ROOT);
        return code.substring(0, 5) + " " + code.substring(5);
    }

    static void writeField(DataOutputStream out, String value) throws IOException {
        byte[] bytes = value.getBytes(StandardCharsets.US_ASCII);
        if (bytes.length > 128 || !value.matches("[ -~]*"))
            throw new IOException("Invalid field");
        out.writeByte(bytes.length);
        out.write(bytes);
    }

    static String readField(DataInputStream in) throws IOException {
        int length = in.readUnsignedByte();
        if (length > 128) throw new IOException("Invalid field length");
        byte[] bytes = new byte[length];
        in.readFully(bytes);
        for (byte b : bytes)
            if (b < 32 || b > 126) throw new IOException("Invalid field encoding");
        return new String(bytes, StandardCharsets.US_ASCII);
    }

    static void writeFrame(DataOutputStream out, Frame frame) throws IOException {
        out.writeInt(0x4d435031);
        writeField(out, frame.epoch());
        out.writeLong(frame.sequence());
        writeField(out, frame.mood());
        out.writeLong(frame.ack());
        out.flush();
    }

    static Frame readFrame(DataInputStream in) throws IOException {
        if (in.readInt() != 0x4d435031) throw new IOException("Invalid frame type");
        return new Frame(readField(in), in.readLong(), readField(in), in.readLong());
    }
}
