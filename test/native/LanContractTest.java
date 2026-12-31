package br.com.miauapps.miau_couple;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.FileInputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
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
                    // Only a public TLS probe, never an application mood before pairing.
                    tls.getOutputStream().write(42);
                    tls.getOutputStream().flush();
                    return true;
                } catch (Exception rejected) { return false; }
            });
            boolean clientSuccess = false;
            try (Socket raw = new Socket(listener.getInetAddress(), listener.getLocalPort());
                 SSLSocket tls = LanTls.secure(raw, client, clientTrust, false)) {
                if (!LanTls.peerPin(tls).equals(LanTls.fingerprint(server.certificate())))
                    throw new AssertionError("Wrong server identity");
                clientSuccess = tls.getInputStream().read() == 42;
            } catch (Exception rejected) {
                // A native TLS rejection is expected in the adversarial pin fixtures.
            }
            check(clientSuccess == expectSuccess);
            check(serverResult.get(20, TimeUnit.SECONDS) == expectSuccess);
        } finally {
            executor.shutdownNow();
        }
    }

    private static long monotonic() { return System.nanoTime() / 1_000_000L; }

    private static final class TestHooks implements LanPairing.Hooks {
        volatile LanState state;
        volatile int commits;
        volatile boolean cancelled;
        final AtomicBoolean ready = new AtomicBoolean();
        final AtomicBoolean moodSent = new AtomicBoolean();
        final CompletableFuture<LanPairing.Confirmation> shown = new CompletableFuture<>();

        TestHooks(LanState initial) { state = initial; }
        @Override public long now() { return monotonic(); }
        @Override public void current() throws IOException {
            if (cancelled) throw new IOException("Fixture lifecycle closed");
        }
        @Override public void confirmHuman(String code, long deadline) throws Exception {
            current();
            LanPairing.Confirmation gate = new LanPairing.Confirmation(code, deadline);
            shown.complete(gate);
            if (cancelled) gate.cancel();
            gate.await(this::now);
            current();
        }
        @Override public void persist(String peer, String epoch) throws Exception {
            current();
            // Roundtrip the exact durable state contract, before pretending ACK.
            state = LanState.decode(state.pair(peer, epoch).encode());
            commits++;
        }
        void stop(boolean revoke) {
            cancelled = true;
            shown.thenAccept(LanPairing.Confirmation::cancel);
            if (revoke) state = LanState.EMPTY;
        }
    }

    private static void stillWaiting(Future<Boolean> task) throws Exception {
        try {
            task.get(100, TimeUnit.MILLISECONDS);
            throw new AssertionError("Handshake returned before both confirmations");
        } catch (TimeoutException expected) { checks++; }
    }

    private static void close(Socket socket) {
        if (socket != null) try { socket.close(); } catch (IOException ignored) {}
    }

    /**
     * Both sides call the exact LanPairing methods used by LanSession. Human
     * actions are simulated via the real Confirmation gate, and TLS uses the
     * same production LanTls. Mood frames start only after handshake return.
     */
    private static void runPairing(LanTls.Identity serverIdentity, LanTls.Identity clientIdentity,
                                   String outcome) throws Exception {
        String serverPin = LanTls.fingerprint(serverIdentity.certificate());
        String clientPin = LanTls.fingerprint(clientIdentity.certificate());
        boolean reconnect = outcome.equals("reconnect") || outcome.equals("revocation");
        boolean succeeds = outcome.equals("new") || outcome.equals("reconnect");
        LanState initialServer = reconnect ? LanState.EMPTY.pair(clientPin, EPOCH) : LanState.EMPTY;
        LanState initialClient = reconnect ? LanState.EMPTY.pair(serverPin, EPOCH) : LanState.EMPTY;
        TestHooks server = new TestHooks(initialServer), client = new TestHooks(initialClient);
        long end = monotonic() + 15000;
        LanPairing.Invitation invite = new LanPairing.Invitation(OTHER, end);
        var threads = Executors.newFixedThreadPool(2);
        AtomicReference<Socket> serverSocket = new AtomicReference<>(), clientSocket = new AtomicReference<>();
        try (ServerSocket listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
            listener.setSoTimeout(5000);
            var serverTask = threads.submit(() -> {
                try (Socket raw = listener.accept()) {
                    serverSocket.set(raw);
                    invite.claim(monotonic());
                    try (SSLSocket tls = LanTls.secure(raw, serverIdentity,
                            initialServer.paired() ? initialServer.pin() : null, true)) {
                        DataInputStream in = new DataInputStream(tls.getInputStream());
                        DataOutputStream out = new DataOutputStream(tls.getOutputStream());
                        LanPairing.server(in, out, invite, initialServer, serverPin,
                            LanTls.peerPin(tls), server);
                        server.ready.set(true);
                        server.state = server.state.receive(LanState.readFrame(in), 500);
                        LanState.writeFrame(out, server.state.frame());
                        return true;
                    }
                } catch (Exception rejected) { return false; }
            });
            var clientTask = threads.submit(() -> {
                try (Socket raw = new Socket(listener.getInetAddress(), listener.getLocalPort())) {
                    clientSocket.set(raw);
                    try (SSLSocket tls = LanTls.secure(raw, clientIdentity, serverPin, false)) {
                        DataInputStream in = new DataInputStream(tls.getInputStream());
                        DataOutputStream out = new DataOutputStream(tls.getOutputStream());
                        LanPairing.client(in, out, invite.id(), end, initialClient, clientPin,
                            LanTls.peerPin(tls), client);
                        client.ready.set(true);
                        client.state = client.state.queue("happy");
                        client.moodSent.set(true);
                        LanState.writeFrame(out, client.state.frame());
                        client.state = client.state.receive(LanState.readFrame(in), 501);
                        return true;
                    }
                } catch (Exception rejected) { return false; }
            });
            LanPairing.Confirmation sg = server.shown.get(8, TimeUnit.SECONDS);
            LanPairing.Confirmation cg = client.shown.get(8, TimeUnit.SECONDS);
            check(sg.display().code().equals(cg.display().code()));
            check(!sg.display().token().equals(cg.display().token()));
            rejects(() -> sg.confirm(cg.display().proof(), monotonic())); // same code, wrong attempt
            String wrongCode = (sg.display().code().charAt(0) == '0' ? "1" : "0") +
                sg.display().code().substring(1);
            rejects(() -> sg.confirm(sg.display().token() + ":" + wrongCode, monotonic()));
            check(server.commits == 0 && client.commits == 0 && !client.moodSent.get());
            sg.confirm(sg.display().proof(), monotonic());
            stillWaiting(serverTask);
            stillWaiting(clientTask);
            check(server.commits == 0 && client.commits == 0 &&
                !server.ready.get() && !client.ready.get() && !client.moodSent.get());

            if (succeeds) {
                cg.confirm(cg.display().proof(), monotonic());
                check(serverTask.get(8, TimeUnit.SECONDS));
                check(clientTask.get(8, TimeUnit.SECONDS));
                check(server.commits == 1 && client.commits == 1);
                check(server.ready.get() && client.ready.get() && client.moodSent.get());
                String expectedEpoch = reconnect ? EPOCH : OTHER;
                check(server.state.pin().equals(clientPin) && client.state.pin().equals(serverPin));
                check(server.state.epoch().equals(expectedEpoch) && client.state.epoch().equals(expectedEpoch));
                check(server.state.peerMood().equals("happy") && client.state.pending() == 0);
                check(LanState.decode(server.state.encode()).equals(server.state));
                check(LanState.decode(client.state.encode()).equals(client.state));
            } else {
                // These are the same native gate cancellation and lifecycle
                // fences used when the user cancels, backgrounds or revokes.
                server.stop(outcome.equals("revocation"));
                invite.cancel();
                client.stop(false);
                close(serverSocket.get());
                close(clientSocket.get());
                rejects(() -> cg.confirm(cg.display().proof(), monotonic()));
                check(!serverTask.get(8, TimeUnit.SECONDS) && !clientTask.get(8, TimeUnit.SECONDS));
                check(server.commits == 0 && client.commits == 0 &&
                    !server.ready.get() && !client.ready.get() && !client.moodSent.get());
                check(server.state.equals(outcome.equals("revocation") ? LanState.EMPTY : initialServer));
                check(client.state.equals(initialClient));
                if (outcome.equals("revocation"))
                    rejects(() -> server.state.receive(new LanState.Frame(EPOCH, 1, "happy", 0), 503));
            }
        } finally {
            server.stop(false);
            client.stop(false);
            invite.cancel();
            close(serverSocket.get());
            close(clientSocket.get());
            threads.shutdownNow();
        }
    }

    /** A deliberately misbehaving peer sends an early mood instead of confirming. */
    private static void rejectEarlyMood(LanTls.Identity serverIdentity, LanTls.Identity clientIdentity)
            throws Exception {
        String serverPin = LanTls.fingerprint(serverIdentity.certificate());
        String clientPin = LanTls.fingerprint(clientIdentity.certificate());
        TestHooks server = new TestHooks(LanState.EMPTY);
        long end = monotonic() + 10000;
        LanPairing.Invitation invitation = new LanPairing.Invitation(OTHER, end);
        var worker = Executors.newSingleThreadExecutor();
        AtomicReference<Socket> serverSocket = new AtomicReference<>();
        try (ServerSocket listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
            listener.setSoTimeout(5000);
            var task = worker.submit(() -> {
                try (Socket raw = listener.accept()) {
                    serverSocket.set(raw);
                    invitation.claim(monotonic());
                    try (SSLSocket tls = LanTls.secure(raw, serverIdentity, null, true)) {
                        LanPairing.server(new DataInputStream(tls.getInputStream()),
                            new DataOutputStream(tls.getOutputStream()), invitation, LanState.EMPTY,
                            serverPin, LanTls.peerPin(tls), server);
                        server.ready.set(true);
                        return true;
                    }
                } catch (Exception rejected) { return false; }
            });
            try (Socket raw = new Socket(listener.getInetAddress(), listener.getLocalPort());
                 SSLSocket tls = LanTls.secure(raw, clientIdentity, serverPin, false)) {
                DataOutputStream out = new DataOutputStream(tls.getOutputStream());
                DataInputStream in = new DataInputStream(tls.getInputStream());
                LanState.writeField(out, LanPairing.VERSION);
                LanState.writeField(out, invitation.id());
                LanState.writeField(out, "");
                LanState.writeField(out, LanState.nonce());
                out.flush();
                check(LanState.readField(in).equals(LanPairing.VERSION));
                check(LanState.readField(in).equals(OTHER));
                check(LanState.validNonce(LanState.readField(in)));
                LanPairing.Confirmation gate = server.shown.get(5, TimeUnit.SECONDS);
                gate.confirm(gate.display().proof(), monotonic());
                // This frame begins with a different byte than human confirmation.
                LanState.writeFrame(out, new LanState.Frame(OTHER, 1, "happy", 0));
                check(!task.get(5, TimeUnit.SECONDS));
                check(server.commits == 0 && !server.ready.get() && server.state.equals(LanState.EMPTY));
            }
        } finally {
            server.stop(false);
            invitation.cancel();
            close(serverSocket.get());
            worker.shutdownNow();
        }
    }

    private static void rejectRetiredEpoch(LanTls.Identity serverIdentity, LanTls.Identity clientIdentity)
            throws Exception {
        String serverPin = LanTls.fingerprint(serverIdentity.certificate());
        String clientPin = LanTls.fingerprint(clientIdentity.certificate());
        // Server revoked its old pair. Old client still has that epoch.
        TestHooks server = new TestHooks(LanState.EMPTY);
        TestHooks client = new TestHooks(LanState.EMPTY.pair(serverPin, EPOCH));
        LanPairing.Invitation invite = new LanPairing.Invitation(OTHER, monotonic() + 10000);
        var worker = Executors.newSingleThreadExecutor();
        try (ServerSocket listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
            listener.setSoTimeout(5000);
            var task = worker.submit(() -> {
                try (Socket raw = listener.accept()) {
                    invite.claim(monotonic());
                    try (SSLSocket tls = LanTls.secure(raw, serverIdentity, null, true)) {
                        LanPairing.server(new DataInputStream(tls.getInputStream()),
                            new DataOutputStream(tls.getOutputStream()), invite, server.state,
                            serverPin, LanTls.peerPin(tls), server);
                        return true;
                    }
                } catch (Exception rejected) { return false; }
            });
            try (Socket raw = new Socket(listener.getInetAddress(), listener.getLocalPort());
                 SSLSocket tls = LanTls.secure(raw, clientIdentity, serverPin, false)) {
                rejects(() -> LanPairing.client(new DataInputStream(tls.getInputStream()),
                    new DataOutputStream(tls.getOutputStream()), invite.id(), invite.deadline(),
                    client.state, clientPin, LanTls.peerPin(tls), client));
            }
            check(!task.get(5, TimeUnit.SECONDS));
            check(!server.shown.isDone() && !client.shown.isDone());
            check(server.commits == 0 && client.commits == 0);
            check(server.state.equals(LanState.EMPTY) && client.state.epoch().equals(EPOCH));
        } finally {
            server.stop(false);
            client.stop(false);
            invite.cancel();
            worker.shutdownNow();
        }
    }

    private static void invitationAndConfirmationGates() throws Exception {
        var invite = new LanPairing.Invitation(EPOCH, 100);
        rejects(() -> invite.verify(EPOCH, 1)); // no claim
        invite.claim(2);
        rejects(() -> invite.claim(3)); // one use
        invite.verify(EPOCH, 4);
        rejects(() -> invite.verify(EPOCH, 5));
        var wrong = new LanPairing.Invitation(EPOCH, 100);
        wrong.claim(1);
        rejects(() -> wrong.verify(OTHER, 2));
        rejects(() -> wrong.verify(EPOCH, 3)); // wrong token consumed
        var expired = new LanPairing.Invitation(EPOCH, 100);
        rejects(() -> expired.claim(100));
        var cancelled = new LanPairing.Invitation(EPOCH, 100);
        cancelled.claim(1);
        cancelled.cancel();
        rejects(() -> cancelled.verify(EPOCH, 2));
        var stale = new LanPairing.Confirmation("12345 ABCDE", 100);
        var fresh = new LanPairing.Confirmation("12345 ABCDE", 100);
        rejects(() -> fresh.confirm(stale.display().proof(), 1)); // same visible code, old token
        rejects(() -> fresh.confirm(fresh.display().token() + ":11111 22222", 1));
        fresh.confirm(fresh.display().proof(), 2);
        fresh.await(() -> 3);
        checks++;
        rejects(() -> fresh.confirm(fresh.display().proof(), 4)); // one tap
        fresh.cancel();
        rejects(() -> fresh.await(() -> 5));
        rejects(() -> fresh.confirm(fresh.display().proof(), 6));
        rejects(() -> stale.confirm(stale.display().proof(), 100));
        rejects(() -> stale.await(() -> 101));
    }

    private static class ProfileStore implements SharedExchange.Store{
        SharedJournal journal;
        final boolean owner;
        ProfileStore(String own,String peer,boolean owner){
            this.owner=owner;journal=new SharedJournal(EPOCH,own,peer).pairingDefaults();
        }
        public void current(){}
        public SharedJournal read(){return journal;}
        public <T> T edit(SharedExchange.Edit<T> edit)throws Exception{
            var change=edit.apply(journal);
            var dates=SharedJournal.Category.DATES;
            var seed=owner&&!journal.mutuallyAllowed(dates)&&change.next().mutuallyAllowed(dates);
            journal=change.next();
            if(seed)journal=journal.seedCurrentProfile(java.util.List.of(new SharedJournal.ProfileSeed(
                dates,java.util.List.of("marriage","2021-01-01","2024-02-29"),journal.currentProof(dates,""))));
            return change.result();
        }
    }

    private static void internetPair(LanTls.Identity a,LanTls.Identity b)throws Exception{
        String pin=LanTls.fingerprint(a.certificate()),other=LanTls.fingerprint(b.certificate());
        var invite=new PairTunnel.Invite(pin,EPOCH,PairTunnel.token());
        check(invite.equals(PairTunnel.Invite.parse(invite.qr())));
        check(invite.equals(PairTunnel.Invite.parse(invite.link())));
        check(invite.equals(PairTunnel.Invite.parse(invite.link()+"/")));
        check(invite.link().startsWith("miau-duo://conectar/"));
        rejects(()->PairTunnel.Invite.parse("miau-couple-lan-v2:127.0.0.1"));
        rejects(()->PairTunnel.Invite.parse("miau-duo://conectar/bad/id/room"));
        var packets=new java.util.concurrent.ConcurrentHashMap<String,String>();
        AtomicReference<String> server=new AtomicReference<>(),guest=new AtomicReference<>();
        InternetRelay.Rpc rpc=(op,box,actor,body)->{
            if(!box.equals(invite.room()))throw new IOException();
            if(op.equals("open"))return server.compareAndSet(null,actor)?"ok":"used";
            if(op.equals("join"))return guest.compareAndSet(null,actor)?"ok":"used";
            boolean host=actor.equals(server.get());
            if(op.startsWith("w")){
                packets.put(host+op.substring(1),body);
                return "ok";
            }
            return packets.getOrDefault(!host+op.substring(1),"empty");
        };
        var left=new TestHooks(LanState.EMPTY);var right=new TestHooks(LanState.EMPTY);
        var first=new ProfileStore(pin,other,true);var second=new ProfileStore(other,pin,false);
        long deadline=monotonic()+10000;
        PairTunnel.Check guard=()->{if(monotonic()>deadline)throw new IOException("Expired");};
        var s=new PairTunnel(true,invite,a,null,rpc,guard,5);
        var c=new PairTunnel(false,invite,b,pin,rpc,guard,5);
        s.open();c.open();
        rejects(()->new PairTunnel(false,invite,b,pin,rpc,guard,5).open());
        var pool=Executors.newFixedThreadPool(2);
        try{
            var st=pool.submit(()->{
                var cert=s.handshake();
                var invitation=new LanPairing.Invitation(EPOCH,deadline);
                invitation.claim(monotonic());
                LanPairing.server(s.input(),s.output(),invitation,LanState.EMPTY,pin,LanTls.fingerprint(cert),LanPairing.Protocol.SHARED,left);
                SharedExchange.bootstrap(s.input(),s.output(),first);
                return true;
            });
            var ct=pool.submit(()->{
                var cert=c.handshake();
                LanPairing.client(c.input(),c.output(),EPOCH,deadline,LanState.EMPTY,other,LanTls.fingerprint(cert),LanPairing.Protocol.SHARED,right);
                SharedExchange.bootstrap(c.input(),c.output(),second);
                return true;
            });
            var x=left.shown.get(8,TimeUnit.SECONDS);var y=right.shown.get(8,TimeUnit.SECONDS);
            check(x.display().code().equals(y.display().code()));
            check(left.commits==0&&right.commits==0);
            x.confirm(x.display().proof(),monotonic());y.confirm(y.display().proof(),monotonic());
            check(st.get(5,TimeUnit.SECONDS)&&ct.get(5,TimeUnit.SECONDS));
            check(left.commits==1&&right.commits==1);
            check(first.read().pending().isEmpty());
            check(second.read().peerProjection().size()==1);
            check(second.read().peerProjection().get(0).fields().equals(java.util.List.of("marriage","2021-01-01","2024-02-29")));
        }finally{pool.shutdownNow();}
    }

    public static void main(String[] args) throws Exception {
        check(LanPairing.failureMessage(new java.net.SocketTimeoutException(),"offering").contains("expirou"));
        check(LanPairing.failureMessage(new java.net.ConnectException(),"starting").contains("não respondeu"));
        check(LanPairing.failureMessage(new java.io.IOException("Wrong Wi-Fi subnet"),"starting").contains("mesmo Wi-Fi"));
        check(!LanPairing.failureMessage(new java.io.IOException("private-details"),"starting").contains("private-details"));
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
        internetPair(server,client);
        String serverPin = LanTls.fingerprint(server.certificate());
        String clientPin = LanTls.fingerprint(client.certificate());
        check(!serverPin.equals(clientPin));
        LanTls.verifyCertificate(new X509Certificate[]{server.certificate()}, serverPin);
        checks++;
        rejects(() -> LanTls.verifyCertificate(new X509Certificate[]{server.certificate()}, clientPin));
        rejects(() -> LanTls.verifyCertificate(new X509Certificate[0], null));
        runTls(server, client, null, serverPin, true); // TLS only; no mood.
        runTls(server, client, clientPin, serverPin, true);
        runTls(server, client, clientPin, clientPin, false);
        runTls(server, client, serverPin, serverPin, false);
        invitationAndConfirmationGates();
        runPairing(server, client, "new");
        runPairing(server, client, "reconnect");
        runPairing(server, client, "cancel");
        runPairing(server, client, "background");
        runPairing(server, client, "revocation");
        rejectEarlyMood(server, client);
        rejectRetiredEpoch(server, client);
        System.out.println("Synthetic LAN state / TLS 1.3 / mutual confirmation checks: " + checks + " passed.");
    }
}
