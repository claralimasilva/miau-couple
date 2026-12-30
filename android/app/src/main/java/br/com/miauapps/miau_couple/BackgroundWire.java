package br.com.miauapps.miau_couple;

import java.io.*;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.cert.X509Certificate;
import javax.net.ssl.SSLSocket;

/** One bounded ciphertext delivery on a distinct mutually pinned TLS
 * connection. The caller supplies the current enrollment/stop gate.
 * The only reply is a storage receipt, never a SharedJournal.Receipt.
 * No access to the biometric key or decrypted content is required. */
final class BackgroundWire {
    private static final int MAGIC = 0x4d434257; // MCBW
    private static final int VERSION = 1;
    private BackgroundWire() {}
    interface Current { void check() throws Exception; }
    interface Inbox {
        BackgroundMailbox.Arrival receive(byte[] packet) throws Exception;
    }
    interface Stored {
        void newCiphertext();
    }

    private static byte[] digest(byte[] packet) throws Exception {
        return MessageDigest.getInstance("SHA-256").digest(packet);
    }
    private static void checkOwn(BackgroundEnvelope.Scope scope, LanTls.Identity identity,
                                 boolean sending) throws Exception {
        if (!(sending ? scope.sender() : scope.recipient())
                .equals(LanTls.fingerprint(identity.certificate())))
            throw new IOException("Background local identity changed");
    }
    private static void header(DataOutputStream out) throws IOException {
        out.writeInt(MAGIC);
        out.writeByte(VERSION);
    }
    private static void header(DataInputStream in) throws IOException {
        if (in.readInt() != MAGIC || in.readUnsignedByte() != VERSION)
            throw new IOException("Background transport protocol");
    }
    static void send(Socket raw, LanTls.Identity identity, BackgroundEnvelope.Scope scope,
                     byte[] packet, Current current) throws Exception {
        byte[] stable = packet.clone();
        current.check();
        checkOwn(scope, identity, true);
        var verified = BackgroundEnvelope.verify(stable, scope, identity.certificate());
        try (SSLSocket tls = LanTls.secure(raw, identity, scope.recipient(), false)) {
            tls.setSoTimeout(10000);
            var out = new DataOutputStream(tls.getOutputStream());
            var in = new DataInputStream(tls.getInputStream());
            current.check();
            header(out);
            out.writeInt(stable.length);
            out.write(stable);
            out.flush();
            header(in);
            byte[] id = new byte[36], hash = new byte[32];
            in.readFully(id);
            in.readFully(hash);
            current.check();
            if (!MessageDigest.isEqual(id, verified.id().getBytes(StandardCharsets.US_ASCII)) ||
                    !MessageDigest.isEqual(hash, digest(stable)))
                throw new IOException("Background storage receipt mismatch");
        }
    }
    static BackgroundMailbox.Arrival receive(Socket raw, LanTls.Identity identity,
                     BackgroundEnvelope.Scope scope, Inbox inbox, Current current,
                     Stored stored) throws Exception {
        current.check();
        checkOwn(scope, identity, false);
        try (SSLSocket tls = LanTls.secure(raw, identity, scope.sender(), true)) {
            tls.setSoTimeout(10000);
            var out = new DataOutputStream(tls.getOutputStream());
            var in = new DataInputStream(tls.getInputStream());
            current.check();
            header(in);
            int length = in.readInt();
            if (length < 1 || length > BackgroundEnvelope.MAX_PACKET)
                throw new IOException("Background transport size");
            byte[] packet = new byte[length];
            in.readFully(packet);
            var cert = (X509Certificate) tls.getSession().getPeerCertificates()[0];
            var verified = BackgroundEnvelope.verify(packet, scope, cert);
            current.check();
            // The mailbox contract includes durable commit and exact readback.
            var arrival = inbox.receive(verified.packet());
            current.check();
            header(out);
            out.write(verified.id().getBytes(StandardCharsets.US_ASCII));
            out.write(digest(packet));
            out.flush();
            if (arrival == BackgroundMailbox.Arrival.STORED) {
                // Notification failure cannot undo a durable receipt.
                try { stored.newCiphertext(); } catch (RuntimeException ignored) {}
            }
            return arrival;
        }
    }
}
