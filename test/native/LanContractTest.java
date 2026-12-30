package br.com.miauapps.miau_couple;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.FileInputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.SSLSocket;

/** Pure JVM fixture: no real identities, user data, Wi-Fi, cloud, or Android keys. */
public final class LanContractTest {
    private static final String EPOCH = "0c57eac7-9603-4b56-9aaf-5a7b2f02b15a";
    private static final String OTHER = "db9f58a6-1ead-46d8-a264-a20a47dd9af0";
    private static final String A = "a".repeat(64), B = "b".repeat(64);
    private static int checks;

    private static void check(boolean value) {
        if (!value) throw new AssertionError("Check " + (checks + 1));
        checks++;
    }
    private interface Throwing { void run() throws Exception; }
    private static void rejects(Throwing action) throws Exception {
        boolean failed = false;
        try { action.run(); } catch (Exception expected) { failed = true; }
        check(failed);
    }

    private static LanTls.Identity identity(String path) throws Exception {
        KeyStore store = KeyStore.getInstance("PKCS12");
        char[] password = "fixture-only".toCharArray();
        try (var in = new FileInputStream(path)) { store.load(in, password); }
        return new LanTls.Identity((PrivateKey) store.getKey("fixture", password),
            (X509Certificate) store.getCertificate("fixture"));
    }

    private static void runTls(LanTls.Identity server, LanTls.Identity client, String serverTrust,
                               String clientTrust, boolean expectSuccess) throws Exception {
        var executor = Executors.newSingleThreadExecutor();
        try (ServerSocket listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
            listener.setSoTimeout(5000);
            var serverResult = executor.submit(() -> {
                try (Socket raw = listener.accept();
                     SSLSocket tls = LanTls.secure(raw, server, serverTrust, true)) {
                    if (!LanTls.peerPin(tls).equals(LanTls.fingerprint(client.certificate())))
                        throw new AssertionError("Wrong client identity");
                    LanState incoming = LanState.EMPTY.pair(
                        LanTls.fingerprint(client.certificate()), EPOCH);
                    incoming = incoming.receive(LanState.readFrame(new DataInputStream(tls.getInputStream())), 10);
                    LanState.writeFrame(new DataOutputStream(tls.getOutputStream()), incoming.frame());
                    return incoming.peerMood().equals("happy");
                } catch (Exception rejected) { return false; }
            });
            boolean clientSuccess = false;
            try (Socket raw = new Socket(listener.getInetAddress(), listener.getLocalPort());
                 SSLSocket tls = LanTls.secure(raw, client, clientTrust, false)) {
                if (!LanTls.peerPin(tls).equals(LanTls.fingerprint(server.certificate())))
                    throw new AssertionError("Wrong server identity");
                LanState local = LanState.EMPTY.pair(LanTls.fingerprint(server.certificate()), EPOCH).queue("happy");
                LanState.writeFrame(new DataOutputStream(tls.getOutputStream()), local.frame());
                LanState acknowledged = local.receive(LanState.readFrame(new DataInputStream(tls.getInputStream())), 11);
                clientSuccess = acknowledged.pending() == 0;
            } catch (Exception rejected) {
                // A native TLS rejection is expected in the adversarial pin fixtures.
            }
            check(clientSuccess == expectSuccess);
            check(serverResult.get(20, TimeUnit.SECONDS) == expectSuccess);
        } finally {
            executor.shutdownNow();
        }
    }

    public static void main(String[] args) throws Exception {
        LanState a = LanState.EMPTY.pair(B, EPOCH);
        LanState b = LanState.EMPTY.pair(A, EPOCH);
        check(a.paired() && b.paired());
        check(a.pair(B, EPOCH).equals(a));
        rejects(() -> a.pair(A, EPOCH));
        rejects(() -> a.pair(B, OTHER));
        rejects(() -> LanState.EMPTY.queue("happy"));
        rejects(() -> a.queue("private answer"));
        LanState first = a.queue("happy");
        LanState latest = first.queue("love");
        check(first.pending() == 1 && latest.pending() == 2 && latest.issued() == 2);
        check(LanState.decode(latest.encode()).equals(latest)); // persistent outbox
        LanState received = b.receive(latest.frame(), 100);
        check(received.peerMood().equals("love") && received.receivedAt() == 100);
        check(received.receive(latest.frame(), 200).equals(received)); // replay, no new timestamp
        check(received.receive(first.frame(), 300).equals(received)); // no regression
        check(LanState.decode(received.encode()).equals(received)); // persistent inbox
        LanState ack = latest.receive(received.frame(), 101);
        check(ack.pending() == 0 && ack.issued() == 2);
        check(ack.queue("sad").pending() == 3);
        check(latest.receive(new LanState.Frame(EPOCH, 0, "", 1), 102).pending() == 2);
        rejects(() -> latest.receive(new LanState.Frame(EPOCH, 0, "", 3), 102));
        rejects(() -> received.receive(new LanState.Frame(EPOCH, 2, "sad", 0), 102));
        rejects(() -> received.receive(new LanState.Frame(OTHER, 3, "sad", 0), 102));
        rejects(() -> LanState.EMPTY.receive(latest.frame(), 103)); // revocation
        rejects(() -> LanState.EMPTY.pair(A, OTHER).receive(latest.frame(), 103));
        check(LanState.decode(LanState.EMPTY.encode()).equals(LanState.EMPTY));
        check(LanState.decode(null).equals(LanState.EMPTY));
        rejects(() -> LanState.decode("untrusted invalid state"));
        var bytes = new ByteArrayOutputStream();
        LanState.writeFrame(new DataOutputStream(bytes), latest.frame());
        check(LanState.readFrame(new DataInputStream(new ByteArrayInputStream(bytes.toByteArray()))).equals(latest.frame()));
        rejects(() -> LanState.readField(new DataInputStream(new ByteArrayInputStream(new byte[]{(byte) 255}))));
        rejects(() -> LanState.readField(new DataInputStream(new ByteArrayInputStream(new byte[]{1, 0}))));
        rejects(() -> LanState.readFrame(new DataInputStream(new ByteArrayInputStream(new byte[4]))));
        String n1 = "1".repeat(32), n2 = "2".repeat(32);
        String code = LanState.confirmationCode(A, B, EPOCH, n1, n2);
        check(code.matches("[0-9A-F]{5} [0-9A-F]{5}"));
        check(!code.equals(LanState.confirmationCode(B, A, EPOCH, n1, n2)));
        check(!code.equals(LanState.confirmationCode(A, B, OTHER, n1, n2)));
        check(!code.equals(LanState.confirmationCode(A, B, EPOCH, n2, n1)));
        rejects(() -> LanState.confirmationCode(A, A, EPOCH, n1, n2));
        LanTls.Identity server = identity(args[0]), client = identity(args[1]);
        String serverPin = LanTls.fingerprint(server.certificate());
        String clientPin = LanTls.fingerprint(client.certificate());
        check(!serverPin.equals(clientPin));
        LanTls.verifyCertificate(new X509Certificate[]{server.certificate()}, serverPin);
        checks++;
        rejects(() -> LanTls.verifyCertificate(new X509Certificate[]{server.certificate()}, clientPin));
        rejects(() -> LanTls.verifyCertificate(new X509Certificate[0], null));
        runTls(server, client, null, serverPin, true); // human-confirmed invitation is a higher-layer gate
        runTls(server, client, clientPin, serverPin, true); // pinned reconnect
        runTls(server, client, clientPin, clientPin, false); // wrong server
        runTls(server, client, serverPin, serverPin, false); // wrong client
        System.out.println("Synthetic LAN state / TLS 1.3 checks: " + checks + " passed.");
    }
}
