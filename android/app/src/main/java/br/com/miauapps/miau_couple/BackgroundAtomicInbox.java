package br.com.miauapps.miau_couple;

import android.util.AtomicFile;
import java.io.*;
import java.security.cert.X509Certificate;
import java.util.Arrays;
import java.util.List;

/** Android ciphertext-only inbox. All instances in this process share
 * one monitor, including the unlocked importer and the transport.
 * File belongs in getNoBackupFilesDir(), not exported or backed up.
 * A missing enrolled file is an error; only explicit enrollment creates it. */
final class BackgroundAtomicInbox {
    private static final Object MONITOR = new Object();
    private final AtomicFile file;
    private final BackgroundEnvelope.Scope scope;
    private final X509Certificate sender;

    BackgroundAtomicInbox(File noBackupDirectory, BackgroundEnvelope.Scope scope,
                         X509Certificate sender) {
        this.file = new AtomicFile(new File(noBackupDirectory,
            "background-inbox-" + scope.epoch() + ".v1"));
        this.scope = scope;
        this.sender = sender;
    }
    X509Certificate sender() { return sender; }
    private boolean artifact() {
        File base = file.getBaseFile();
        return base.exists() || new File(base.getPath()+".bak").exists() ||
                new File(base.getPath()+".new").exists();
    }
    private BackgroundMailbox mailbox(boolean create) {
        return new BackgroundMailbox(new BackgroundMailbox.Disk() {
            @Override public byte[] read() throws Exception {
                if (!artifact()) return null;
                try (FileInputStream stream = file.openRead()) {
                    long length = stream.getChannel().size();
                    if (length < 1 || length > BackgroundMailbox.MAX_BYTES)
                        throw new IOException("Background inbox size");
                    byte[] bytes = new byte[(int)length];
                    var in = new DataInputStream(stream);
                    in.readFully(bytes);
                    if (in.read() != -1) throw new IOException("Background inbox changed");
                    return bytes;
                }
            }
            @Override public void commit(byte[] candidate) throws Exception {
                if (candidate.length > BackgroundMailbox.MAX_BYTES)
                    throw new IOException("Background inbox size");
                FileOutputStream output = file.startWrite();
                try {
                    output.write(candidate);
                    output.getFD().sync();
                    file.finishWrite(output);
                } catch (IOException | RuntimeException failure) {
                    file.failWrite(output);
                    throw failure;
                }
                if (!Arrays.equals(candidate, read()))
                    throw new IOException("Background inbox commit not confirmed");
            }
        }, scope, sender, create);
    }
    void initialize() throws Exception {
        synchronized (MONITOR) { mailbox(true).initialize(); }
    }
    BackgroundMailbox.Arrival receive(byte[] packet, BackgroundWire.Current current)
            throws Exception {
        synchronized (MONITOR) {
            current.check();
            var result = mailbox(false).receive(packet);
            current.check();
            return result;
        }
    }
    List<BackgroundMailbox.Item> pending() throws Exception {
        synchronized (MONITOR) { return mailbox(false).pending(); }
    }
    void applied(BackgroundMailbox.Item item) throws Exception {
        synchronized (MONITOR) { mailbox(false).applied(item); }
    }
    /** Caller must durably retire enrollment and stop transport first.
     * A new pairing has a different epoch and cannot access this file. */
    void deleteRetired() {
        synchronized (MONITOR) { file.delete(); }
    }
}
