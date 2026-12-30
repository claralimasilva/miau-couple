package br.com.miauapps.miau_couple;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;
import javax.net.ssl.SSLSocket;
import java.io.*;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.util.List;
import java.util.Arrays;
import java.util.concurrent.*;

import static br.com.miauapps.miau_couple.SharedJournal.Category;

/** Actual TLS 1.3 loopback + real v2 pairing/exchange; synthetic encrypted store only. */
final class SharedExchangeTest {
    private static final String EPOCH = "7a2761b7-37d5-4427-a7f4-f9910fff3501";
    private static final String INVITE = "a33f49e1-4fd0-49f5-82f2-e228658437c5";
    private static final String ITEM = "9bc0bd58-8163-406f-9d23-9b5afe4bb526";
    private static final String ANSWER = "ef5fd373-4d78-422d-a954-b73e3369c881";
    private static final String PROMPT = "Uma pergunta real no fixture?";
    private static final String SECRET_TEXT = "Texto sintético único ✨";
    private static final String QUESTION = SharedJournal.answerSubject("builtin","fixture-1",PROMPT);
    private static int checks;
    private static void check(boolean value, String info) {
        if (!value) throw new AssertionError(info);
        checks++;
    }
    private interface Throwing { void run() throws Exception; }
    private static void rejects(Throwing action, String name) {
        try { action.run(); }
        catch (Exception expected) { checks++; return; }
        throw new AssertionError("Expected reject: " + name);
    }
    private static long now() { return System.nanoTime()/1_000_000L; }
    private static LanTls.Identity identity(String path) throws Exception {
        KeyStore store=KeyStore.getInstance("PKCS12");
        try(var in=new FileInputStream(path)) { store.load(in,"fixture-only".toCharArray()); }
        return new LanTls.Identity((PrivateKey)store.getKey("fixture","fixture-only".toCharArray()),
                (X509Certificate)store.getCertificate("fixture"));
    }

    /**
     * Synthetic durable ciphertext adapter. commit is the only visibility
     * boundary. Restart reuses encrypted bytes/key, not an in-memory journal.
     * This proves the Exchange contract, not Android AtomicFile/biometric IO.
     */
    private static final class FixtureStore implements SharedExchange.Store, SharedPairPersistence.Disk {
        final String own, peer;
        final SecretKey key;
        byte[] sealed;
        String pairing=LanState.EMPTY.encode();
        boolean active, failDataCommit, disconnectAfterDataCommit, rejectLocalCommit, failPairJournal;
        int readCount, commitCount, dataCommits;
        FixtureStore(String own,String peer) throws Exception {
            this.own=own; this.peer=peer;
            KeyGenerator kg=KeyGenerator.getInstance("AES"); kg.init(256); key=kg.generateKey();
            // No shared journal is created before the real pairing persistence hook.
        }
        private byte[] seal(SharedJournal journal) throws Exception {
            Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE,key);
            cipher.updateAAD("synthetic-shared-journal".getBytes(StandardCharsets.US_ASCII));
            byte[] plain=journal.encode();
            try {
                byte[] encrypted=cipher.doFinal(plain);
                return ByteBuffer.allocate(cipher.getIV().length+encrypted.length)
                        .put(cipher.getIV()).put(encrypted).array();
            } finally { Arrays.fill(plain,(byte)0); }
        }
        synchronized SharedJournal disk() throws Exception {
            if (sealed==null) throw new FileNotFoundException("Synthetic journal absent");
            Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE,key,new GCMParameterSpec(128,sealed,0,12));
            cipher.updateAAD("synthetic-shared-journal".getBytes(StandardCharsets.US_ASCII));
            byte[] plain=cipher.doFinal(sealed,12,sealed.length-12);
            try { return SharedJournal.decode(plain,EPOCH,own,peer); }
            finally { Arrays.fill(plain,(byte)0); }
        }
        @Override public synchronized LanState readPair() { return LanState.decode(pairing); }
        @Override public synchronized void writePair(LanState state) { pairing=state.encode(); }
        @Override public synchronized boolean hasJournalArtifact() { return sealed!=null; }
        @Override public synchronized SharedJournal readJournal(String epoch,String own,String peer) throws Exception {
            SharedJournal result=disk();
            if (!result.epoch().equals(epoch) || !result.own().equals(own) || !result.peer().equals(peer))
                throw new IOException("Wrong synthetic journal binding");
            return result;
        }
        @Override public synchronized void writeJournal(SharedJournal journal) throws Exception {
            if(failPairJournal) { failPairJournal=false; throw new IOException("Synthetic initial journal write failure"); }
            sealed=seal(journal);
        }
        @Override public synchronized void deleteJournal() { sealed=null; }
        synchronized void user(java.util.function.UnaryOperator<SharedJournal> update) throws Exception {
            // Explicit local mutation while connected or offline. Real consent
            // edits stop the socket before writing; modeled by deactivate here.
            active=false;
            SharedPairPersistence.saveReady(this,update.apply(disk()),own);
        }
        synchronized byte[] checkpointCiphertext() { return sealed.clone(); }
        synchronized void restoreSynthetic(byte[] checkpoint) { active=false; sealed=checkpoint.clone(); }
        synchronized void activate() throws Exception {
            SharedPairPersistence.openReady(this,EPOCH,own,peer);
            active=true;
        }
        synchronized void deactivate() { active=false; }
        @Override public synchronized void current() throws Exception {
            if(!active || !readPair().sharedReady()) throw new IOException("Locked/stale synthetic session");
        }
        @Override public synchronized SharedJournal read() throws Exception {
            current(); readCount++; return SharedPairPersistence.openReady(this,EPOCH,own,peer);
        }
        @Override public synchronized <T> T edit(SharedExchange.Edit<T> transition) throws Exception {
            current();
            SharedJournal old=disk();
            var candidate=transition.apply(old);
            if(candidate.next()!=old) {
                boolean data=candidate.result() instanceof SharedJournal.Receipt;
                if(data && failDataCommit) {
                    failDataCommit=false;
                    throw new IOException("Synthetic disk write refusal");
                }
                if(rejectLocalCommit) throw new IOException("Synthetic journal write refusal");
                current();
                SharedPairPersistence.saveReady(this,candidate.next(),own);
                commitCount++;
                if(data) {
                    dataCommits++;
                    if(disconnectAfterDataCommit) {
                        disconnectAfterDataCommit=false;
                        active=false; // ACK not allowed after the durable commit.
                    }
                }
            }
            return candidate.result();
        }
    }

    private static final class HumanGate implements LanPairing.Hooks {
        final CyclicBarrier compare;
        final String[] displayed;
        final int side;
        final boolean refuse;
        final FixtureStore disk;
        final LanPairing.Protocol protocol;
        LanState state;
        int commits;
        HumanGate(CyclicBarrier compare,String[] displayed,int side, boolean refuse,LanState initial,
                  FixtureStore disk,LanPairing.Protocol protocol) {
            this.compare=compare; this.displayed=displayed; this.side=side;
            this.refuse=refuse; this.state=initial; this.disk=disk; this.protocol=protocol;
        }
        public long now() { return SharedExchangeTest.now(); }
        public void current() {}
        public void confirmHuman(String code,long deadline) throws Exception {
            displayed[side]=code;
            compare.await(6,TimeUnit.SECONDS);
            if(!displayed[0].equals(displayed[1]) || refuse)
                throw new IOException("Synthetic human rejects");
            var gate=new LanPairing.Confirmation(code,deadline);
            gate.confirm(gate.display().proof(),now());
            gate.await(this::now);
        }
        public void persist(String peer,String epoch) throws Exception {
            state=protocol==LanPairing.Protocol.SHARED
                ? SharedPairPersistence.confirmShared(disk,disk.own,peer,epoch)
                : SharedPairPersistence.confirmLegacy(disk,disk.own,peer,epoch);
            commits++;
        }
    }

    private record Outcome(boolean server, boolean client, HumanGate a, HumanGate b) {}
    private static Outcome exchange(LanTls.Identity serverIdentity,LanTls.Identity clientIdentity,
                                    FixtureStore serverStore,FixtureStore clientStore,
                                    LanPairing.Protocol serverProtocol,LanPairing.Protocol clientProtocol,
                                    boolean refuseClient,boolean pairNew,int rounds) throws Exception {
        String serverPin=LanTls.fingerprint(serverIdentity.certificate());
        String clientPin=LanTls.fingerprint(clientIdentity.certificate());
        serverStore.deactivate(); clientStore.deactivate();
        var compare=new CyclicBarrier(2);
        String[] displayed={"",""};
        LanState serverPair=serverStore.readPair();
        LanState clientPair=clientStore.readPair();
        HumanGate a=new HumanGate(compare,displayed,0,false,serverPair,serverStore,serverProtocol);
        HumanGate b=new HumanGate(compare,displayed,1,refuseClient,clientPair,clientStore,clientProtocol);
        String i=pairNew?EPOCH:INVITE;
        var invite=new LanPairing.Invitation(i,now()+12_000);
        var worker=Executors.newSingleThreadExecutor();
        try(ServerSocket listener=new ServerSocket(0,1,InetAddress.getLoopbackAddress())) {
            listener.setSoTimeout(6000);
            Future<Boolean> rs=worker.submit(()->{
                try(Socket raw=listener.accept()) {
                    invite.claim(now());
                    try(SSLSocket tls=LanTls.secure(raw,serverIdentity,pairNew?null:clientPin,true)) {
                        tls.setSoTimeout(6000);
                        DataInputStream in=new DataInputStream(tls.getInputStream());
                        DataOutputStream out=new DataOutputStream(tls.getOutputStream());
                        LanPairing.server(in,out,invite,a.state,serverPin,LanTls.peerPin(tls),serverProtocol,a);
                        if(serverProtocol!=LanPairing.Protocol.SHARED) throw new IOException("Fixture only v2 exchange");
                        if(!a.state.epoch().equals(EPOCH) || !a.state.sharedReady()) throw new IOException("Pair not committed");
                        serverStore.activate();
                        for(int round=0;round<rounds;round++) SharedExchange.serverRound(in,out,serverStore);
                        return true;
                    }
                } catch(Exception failure) { return false; }
                finally { serverStore.deactivate(); }
            });
            boolean rc=false;
            try(Socket raw=new Socket(listener.getInetAddress(),listener.getLocalPort());
                SSLSocket tls=LanTls.secure(raw,clientIdentity,serverPin,false)) {
                tls.setSoTimeout(6000);
                DataInputStream in=new DataInputStream(tls.getInputStream());
                DataOutputStream out=new DataOutputStream(tls.getOutputStream());
                LanPairing.client(in,out,i,invite.deadline(),b.state,clientPin,LanTls.peerPin(tls),clientProtocol,b);
                if(clientProtocol!=LanPairing.Protocol.SHARED) throw new IOException("Fixture only v2 exchange");
                if(!b.state.epoch().equals(EPOCH) || !b.state.sharedReady()) throw new IOException("Pair not committed");
                clientStore.activate();
                for(int round=0;round<rounds;round++) SharedExchange.clientRound(in,out,clientStore);
                rc=true;
            } catch(Exception failure) {
                // Checked below; no secrets/logs or payload printed.
            } finally { clientStore.deactivate(); }
            return new Outcome(rs.get(8,TimeUnit.SECONDS),rc,a,b);
        } finally {
            invite.cancel(); worker.shutdownNow();
        }
    }
    private static Outcome run(LanTls.Identity ai,LanTls.Identity bi,FixtureStore a,FixtureStore b,
                               boolean pairNew) throws Exception {
        return exchange(ai,bi,a,b,LanPairing.Protocol.SHARED,LanPairing.Protocol.SHARED,false,pairNew,1);
    }
    private static void success(Outcome o) {
        check(o.server && o.client && o.a.commits==1 && o.b.commits==1
                && o.a.state.sharedReady() && o.b.state.sharedReady(),"two confirmed peers completed durable READY");
    }
    private static List<String> memory(String note) {
        return List.of("Memória de teste",note,"2026-12-30","0","general");
    }

    /** Reuse the actual reconnect handshake and both persisted encrypted
     * stores. No second QR, manual queue call, or fixture-only receipt. */
    private static boolean reconnectRounds(LanTls.Identity ai,LanTls.Identity bi,
            FixtureStore a,FixtureStore b,int rounds)throws Exception {
        boolean aServer=SharedReconnect.serverRole(a.own,b.own);
        LanTls.Identity si=aServer?ai:bi,ci=aServer?bi:ai;
        FixtureStore server=aServer?a:b,client=aServer?b:a;
        server.deactivate();client.deactivate();
        var worker=Executors.newSingleThreadExecutor();
        try(ServerSocket listener=new ServerSocket(0,1,InetAddress.getLoopbackAddress())) {
            listener.setSoTimeout(6000);
            Future<Boolean> rs=worker.submit(()->{
                try(Socket raw=listener.accept();
                    SSLSocket tls=LanTls.secure(raw,si,server.peer,true)) {
                    tls.setSoTimeout(6000);
                    var in=new DataInputStream(tls.getInputStream());
                    var out=new DataOutputStream(tls.getOutputStream());
                    server.activate();
                    SharedReconnect.server(in,out,EPOCH,server.own,server.peer,LanTls.peerPin(tls),server::current);
                    for(int round=0;round<rounds;round++)SharedExchange.serverRound(in,out,server);
                    return true;
                } catch(Exception failure){return false;}
                finally{server.deactivate();}
            });
            boolean ok=false;
            try(Socket raw=new Socket(listener.getInetAddress(),listener.getLocalPort());
                SSLSocket tls=LanTls.secure(raw,ci,client.peer,false)) {
                tls.setSoTimeout(6000);
                var in=new DataInputStream(tls.getInputStream());
                var out=new DataOutputStream(tls.getOutputStream());
                client.activate();
                SharedReconnect.client(in,out,EPOCH,client.own,client.peer,LanTls.peerPin(tls),client::current);
                for(int round=0;round<rounds;round++)SharedExchange.clientRound(in,out,client);
                ok=true;
            }catch(Exception failure){/* assert both outcomes */}
            finally{client.deactivate();}
            boolean serverOk=rs.get(8,TimeUnit.SECONDS);
            return serverOk&&ok;
        }finally{worker.shutdownNow();}
    }

    private static SharedJournal.AutoBatch savedMemory(SharedJournal j,String source,String note) {
        return new SharedJournal.AutoBatch(java.util.UUID.randomUUID().toString(),j.epoch(),j.own(),j.peer(),List.of(
            new SharedJournal.AutoChange(SharedJournal.AutoKind.CREATE,Category.MEMORY,source,"",memory(note),
                j.currentProof(Category.MEMORY,""))));
    }
    private static SharedJournal.AutoBatch savedAnswer(SharedJournal j,String source,String subject,String prompt,String answer) {
        var proof=j.newAnswerProof(source,subject);
        if(proof==null)throw new AssertionError("Missing eligible auto-answer proof");
        return new SharedJournal.AutoBatch(java.util.UUID.randomUUID().toString(),j.epoch(),j.own(),j.peer(),List.of(
            new SharedJournal.AutoChange(SharedJournal.AutoKind.WAIT_CREATE,Category.ANSWER,source,subject,
                List.of(prompt,answer,"2026-12-30T14:20:00Z"),
                new SharedJournal.Fence(j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),0,0),
                j.autoAnswerPolicy().number(),proof.id(),proof.localReveal(),proof.peerReveal())));
    }
    private static void recoverSaved(FixtureStore store,SharedJournal.AutoBatch batch,String personal)throws Exception {
        // Same production pending-snapshot codec and replay/recovery helper;
        // the FixtureStore persists the recovered journal encrypted.
        var saved=AutoSnapshot.decode(AutoSnapshot.encode(new AutoSnapshot.State(personal,batch)));
        check(saved.personal().equals(personal)&&saved.pending().equals(batch),"actual typed snapshot intent survives reopen");
        store.user(j->{
            var r=AutoSnapshot.recover(j,saved.pending());
            if(r.discarded())throw new AssertionError("Expected current synthetic grant");
            return r.next();
        });
        store.user(j->{
            var replay=AutoSnapshot.recover(j,saved.pending());
            if(replay.discarded()||replay.next()!=j)throw new AssertionError("Snapshot receipt not idempotent");
            return j;
        });
    }
    private static void savedRecordsAfterReconnect(LanTls.Identity ai,LanTls.Identity bi,String aPin,String bPin)throws Exception {
        var a=new FixtureStore(aPin,bPin);var b=new FixtureStore(bPin,aPin);
        success(run(ai,bi,a,b,true));
        a.user(j->j.allow(Category.MEMORY,true).allow(Category.ANSWER,true));
        b.user(j->j.allow(Category.MEMORY,true).allow(Category.ANSWER,true));
        check(reconnectRounds(ai,bi,a,b,1),"new category grants reconcile on existing pair");
        check(a.disk().mutuallyAllowed(Category.MEMORY)&&b.disk().mutuallyAllowed(Category.MEMORY),"exact bilateral memory grant");
        String memorySource="entry:local-1";
        a.user(j->j.reserveSource(Category.MEMORY,memorySource,"").next());
        var memoryIntent=savedMemory(a.disk(),memorySource,"Lembrança nova salva");
        recoverSaved(a,memoryIntent,"{\"entries\":[{\"id\":\"local-1\"}],\"private\":\"fixture-only\"}");
        check(a.disk().pending().size()==1&&b.disk().peerProjection().isEmpty(),"saved memory queued before link available");
        b.disconnectAfterDataCommit=true;
        check(!reconnectRounds(ai,bi,a,b,1),"receiver interruption before durable ACK");
        check(a.disk().pending().size()==1&&b.disk().peerProjection().size()==1,"memory queued until receipt");
        check(reconnectRounds(ai,bi,a,b,2),"same paired devices reconnect and acknowledge");
        check(a.disk().pending().isEmpty()&&b.disk().peerProjection().size()==1&&
                b.disk().peerProjection().get(0).fields().equals(memory("Lembrança nova salva")),
                "actual automatic memory exactly once, no private snapshot");
        check(!a.disk().autoAnswerPolicy().allowed()&&!b.disk().autoAnswerPolicy().allowed(),"category grant alone is not reveal");
        String prompt="Pergunta do dia exata?",id="daily-fixture";
        String subject=SharedJournal.answerSubject("builtin",id,prompt);
        check(a.disk().newAnswerProof("answer:local-2",subject)==null,"no automatic reveal before explicit preference");
        a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),true));
        b.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),true));
        a.user(j->j.reserveSource(Category.ANSWER,"answer:local-2",subject).next());
        var aIntent=savedAnswer(a.disk(),"answer:local-2",subject,prompt,"Resposta A");
        AutoSnapshot.verifyAnswerChanges(aIntent,List.of(),List.of(new AutoSnapshot.AnswerRow("local-2",id,prompt,
                "Resposta A","2026-12-30T14:20:00Z",false,"","")));
        recoverSaved(a,aIntent,"{\"answers\":[{\"id\":\"local-2\"}]}");
        check(reconnectRounds(ai,bi,a,b,2)&&a.disk().waitingAnswerCount()==1&&
                b.disk().peerProjection().stream().noneMatch(c->c.category()==Category.ANSWER),"one answer waits across reopened TLS, no text sent");
        b.user(j->j.reserveSource(Category.ANSWER,"answer:local-7",subject).next());
        var bIntent=savedAnswer(b.disk(),"answer:local-7",subject,prompt,"Resposta B");
        AutoSnapshot.verifyAnswerChanges(bIntent,List.of(),List.of(new AutoSnapshot.AnswerRow("local-7",id,prompt,
                "Resposta B","2026-12-30T14:20:00Z",false,"","")));
        recoverSaved(b,bIntent,"{\"answers\":[{\"id\":\"local-7\"}]}");
        check(reconnectRounds(ai,bi,a,b,3),"both saved exact new answers reconcile on known pair");
        check(a.disk().waitingAnswerCount()==0&&b.disk().waitingAnswerCount()==0&&
                a.disk().pending().isEmpty()&&b.disk().pending().isEmpty(),"both receipts durable");
        check(a.disk().peerProjection().stream().anyMatch(c->c.subject().equals(subject)&&c.fields().get(1).equals("Resposta B"))&&
                b.disk().peerProjection().stream().anyMatch(c->c.subject().equals(subject)&&c.fields().get(1).equals("Resposta A")),
                "both exact answers visible only after mutual save/reveal");

        // Simulate an explicit per-question grant carried over from the old
        // isolated APK. Removing manual UI is not a silent revoke. A person
        // may already have authorized reveal without writing their own answer.
        String oldPrompt="Pergunta com autorização individual anterior?",oldId="old-grant";
        String oldSubject=SharedJournal.answerSubject("builtin",oldId,oldPrompt);
        a.user(j->j.allowReveal(oldSubject,true));b.user(j->j.allowReveal(oldSubject,true));
        check(reconnectRounds(ai,bi,a,b,1),"previous explicit per-question grant reconciled");
        a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),false));
        b.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),false));
        check(reconnectRounds(ai,bi,a,b,1)&&!a.disk().autoAnswerPolicy().allowed()&&
                a.disk().answerGrant(oldSubject).peerReveal().allowed(),
                "disabling automatic preference preserves separate prior explicit grant");
        a.user(j->j.reserveSource(Category.ANSWER,"answer:local-8",oldSubject).next());
        var prior=a.disk();
        var oldGrantIntent=new SharedJournal.AutoBatch(java.util.UUID.randomUUID().toString(),prior.epoch(),prior.own(),prior.peer(),List.of(
            new SharedJournal.AutoChange(SharedJournal.AutoKind.CREATE,Category.ANSWER,"answer:local-8",oldSubject,
                List.of(oldPrompt,"Resposta autorizada antes","2026-12-30T14:21:00Z"),prior.currentProof(Category.ANSWER,oldSubject))));
        AutoSnapshot.verifyAnswerChanges(oldGrantIntent,List.of(),List.of(new AutoSnapshot.AnswerRow("local-8",oldId,oldPrompt,
                "Resposta autorizada antes","2026-12-30T14:21:00Z",false,"","")));
        recoverSaved(a,oldGrantIntent,"{\"answers\":[{\"id\":\"local-8\"}]}");
        check(reconnectRounds(ai,bi,a,b,2)&&b.disk().peerProjection().stream().anyMatch(c->
                c.subject().equals(oldSubject)&&c.fields().get(1).equals("Resposta autorizada antes")),
                "old explicit mutual reveal remains valid without a newly written partner response");
        b.user(j->j.allow(Category.ANSWER,false));
        check(reconnectRounds(ai,bi,a,b,1)&&b.disk().peerProjection().stream().noneMatch(c->c.category()==Category.ANSWER),
                "category revocation removes previously authorized peer answer projection");
    }

    public static void main(String[] args) throws Exception {
        LanTls.Identity ai=identity(args[0]),bi=identity(args[1]);
        String aPin=LanTls.fingerprint(ai.certificate()),bPin=LanTls.fingerprint(bi.certificate());
        savedRecordsAfterReconnect(ai,bi,aPin,bPin);
        FixtureStore a=new FixtureStore(aPin,bPin),b=new FixtureStore(bPin,aPin);
        // Old format preserved exactly unless v2 marker was durably installed.
        LanState old=LanState.EMPTY.pair(bPin,EPOCH).queue("love");
        check(old.encode().startsWith("miau-lan-state-v1\n"),"legacy state");
        LanState pending=old.markSharedPending(aPin);
        LanState marked=pending.markSharedReady();
        check(marked.encode().startsWith("miau-lan-state-v2\n")
                && LanState.decode(marked.encode()).equals(marked),"marker persisted");
        rejects(()->marked.queue("sad"),"legacy mood queue denied after marker");
        rejects(()->marked.receive(new LanState.Frame(EPOCH,1,"happy",1),10),"legacy receive denied after marker");
        rejects(()->marked.frame(),"legacy frame denied after marker");
        rejects(()->LanState.EMPTY.markSharedPending(aPin),"empty cannot mark");
        var output=new ByteArrayOutputStream();
        var noNetworkGate=new HumanGate(new CyclicBarrier(2),new String[]{"",""},0,false,marked,a,LanPairing.Protocol.LEGACY);
        rejects(()->LanPairing.client(new DataInputStream(new ByteArrayInputStream(new byte[0])),
                new DataOutputStream(output),INVITE,now()+5000,marked,aPin,bPin,noNetworkGate),
                "v2-marked pair cannot silently downgrade");
        check(output.size()==0 && noNetworkGate.commits==0,"no legacy fallback bytes");
        String n1="1".repeat(32),n2="2".repeat(32);
        String code=LanState.sharedConfirmationCode(aPin,bPin,INVITE,EPOCH,n1,n2);
        check(!code.equals(LanState.confirmationCode(aPin,bPin,INVITE,n1,n2)),"version transcript bound");
        check(!code.equals(LanState.sharedConfirmationCode(aPin,bPin,INVITE,INVITE,n1,n2)),"epoch transcript bound");

        Outcome reject=exchange(ai,bi,a,b,LanPairing.Protocol.SHARED,LanPairing.Protocol.SHARED,true,true,1);
        check(!reject.server && !reject.client,"one person rejects pair");
        check(a.readCount==0 && b.readCount==0 && a.commitCount==0 && b.commitCount==0
                && !a.hasJournalArtifact() && !b.hasJournalArtifact()
                && a.readPair().equals(LanState.EMPTY) && b.readPair().equals(LanState.EMPTY),
                "zero journal writes/marker/control before mutual human confirmation");
        Outcome mismatch=exchange(ai,bi,a,b,LanPairing.Protocol.SHARED,LanPairing.Protocol.LEGACY,false,true,1);
        check(!mismatch.server && !mismatch.client,"version mismatch closes without downgrade");
        check(mismatch.a.commits==0 && mismatch.b.commits==0 && a.readCount==0 && b.readCount==0
                && !a.hasJournalArtifact() && !b.hasJournalArtifact(),
                "no pair or journal before exact capability");
        FixtureStore partialA=new FixtureStore(aPin,bPin),partialB=new FixtureStore(bPin,aPin);
        partialB.failPairJournal=true;
        Outcome partial=run(ai,bi,partialA,partialB,true);
        check(!partial.server && !partial.client && partialA.readPair().equals(LanState.EMPTY)
                && partialB.readPair().sharedPending() && !partialB.hasJournalArtifact(),
                "actual TLS confirmation cannot ACK failed durable v2 journal");
        check(partial.a.commits==0 && partial.b.commits==0 && partialA.readCount==0 && partialB.readCount==0,
                "no data phase after partial pairing");
        rejects(()->SharedPairPersistence.legacy(partialB),"partial pairing blocks v1 after restart");
        SharedPairPersistence.forget(partialB,bPin);
        check(partialB.readPair().equals(LanState.EMPTY),"explicit forget resolves unfinished exact pair");
        success(run(ai,bi,a,b,true));
        check(a.disk().peerProjection().isEmpty() && b.disk().peerProjection().isEmpty(),"all default OFF");

        a.user(j->j.allow(Category.MEMORY,true));
        success(run(ai,bi,a,b,false));
        check(!a.disk().mutuallyAllowed(Category.MEMORY),"one-sided grant insufficient");
        rejects(()->a.user(j->j.queue(ITEM,Category.MEMORY,"",false,memory(SECRET_TEXT))),"cannot enqueue");
        byte[] beforePeerGrant=b.checkpointCiphertext();
        b.user(j->j.allow(Category.MEMORY,true));
        success(run(ai,bi,a,b,false));
        check(a.disk().mutuallyAllowed(Category.MEMORY) && b.disk().mutuallyAllowed(Category.MEMORY),
                "bilateral control committed");
        a.user(j->j.queue(ITEM,Category.MEMORY,"",false,memory(SECRET_TEXT)));
        check(a.disk().pending().size()==1,"offline durable queue");
        check(!new String(a.sealed,StandardCharsets.UTF_8).contains(SECRET_TEXT),"ciphertext not plaintext");
        byte[] currentPeerGrant=b.checkpointCiphertext();
        b.restoreSynthetic(beforePeerGrant);
        Outcome oldControl=run(ai,bi,a,b,false);
        check(!oldControl.server && !oldControl.client,"old complete category grant fails closed");
        check(a.disk().pending().size()==1 && b.disk().peerProjection().isEmpty() && b.dataCommits==0,
                "no data or ACK after restored stale consent");
        b.restoreSynthetic(currentPeerGrant);

        b.failDataCommit=true;
        Outcome fail=run(ai,bi,a,b,false);
        check(!fail.server && !fail.client,"storage failure aborts exact round");
        check(a.disk().pending().size()==1 && b.disk().peerProjection().isEmpty(),
                "no receipt or visible state after failed durable commit");
        b.disconnectAfterDataCommit=true;
        Outcome lost=run(ai,bi,a,b,false);
        check(!lost.server && !lost.client,"disconnect after commit before receipt");
        check(a.disk().pending().size()==1 && b.disk().peerProjection().size()==1,
                "receiver committed, sender still queued");
        check(b.dataCommits==1,"one durable receive");
        success(run(ai,bi,a,b,false));
        check(a.disk().pending().isEmpty() && b.disk().peerProjection().size()==1 && b.dataCommits==1,
                "restart + replay yields one record and exact ack");

        a.user(j->j.queue(ITEM,Category.MEMORY,"",false,memory("Offline novo")));
        SharedJournal.Change stale=a.disk().pending().get(0);
        b.user(j->j.allow(Category.MEMORY,false));
        success(run(ai,bi,a,b,false));
        check(a.disk().pending().isEmpty() && b.disk().peerProjection().isEmpty(),
                "control-before-data revocation dropped stale queue");
        check(b.dataCommits==1,"no data delivered after revocation");
        rejects(()->b.disk().accept(stale),"old consent no replay");

        a.user(j->j.allow(Category.ANSWER,true)); b.user(j->j.allow(Category.ANSWER,true));
        success(run(ai,bi,a,b,false));
        a.user(j->j.allowReveal(QUESTION,true));
        success(run(ai,bi,a,b,false));
        rejects(()->a.user(j->j.queue(ANSWER,Category.ANSWER,QUESTION,false,
                List.of(PROMPT,SECRET_TEXT,"2026-12-30T12:00:00Z"))),"one-sided reveal cannot queue");
        byte[] beforeReveal=b.checkpointCiphertext();
        b.user(j->j.allowReveal(QUESTION,true));
        success(run(ai,bi,a,b,false));
        a.user(j->j.queue(ANSWER,Category.ANSWER,QUESTION,false,
                List.of(PROMPT,SECRET_TEXT,"2026-12-30T12:00:00Z")));
        byte[] grantedReveal=b.checkpointCiphertext();
        b.restoreSynthetic(beforeReveal);
        Outcome omitted=run(ai,bi,a,b,false);
        check(!omitted.server && !omitted.client,"omitted previously observed reveal fails closed");
        check(a.disk().pending().size()==1 && b.disk().peerProjection().isEmpty()
                && b.dataCommits==1,"omitted reveal cannot convey answer/receipt");
        b.restoreSynthetic(grantedReveal);
        success(run(ai,bi,a,b,false));
        check(b.disk().peerProjection().size()==1
                && b.disk().peerProjection().get(0).fields().get(1).equals(SECRET_TEXT),
                "exact response received after both reveal grants");
        check(a.disk().pending().isEmpty(),"answer ACK");
        check(!new String(b.sealed,StandardCharsets.UTF_8).contains(SECRET_TEXT),"encrypted receiver");
        byte[] earlierReveal=b.checkpointCiphertext();
        b.user(j->j.allowReveal(QUESTION,false).allowReveal(QUESTION,true));
        success(run(ai,bi,a,b,false));
        a.user(j->j.queue(ANSWER,Category.ANSWER,QUESTION,false,
                List.of(PROMPT,"Nova resposta sintética","2026-12-30T13:00:00Z")));
        byte[] newestReveal=b.checkpointCiphertext();
        b.restoreSynthetic(earlierReveal);
        Outcome oldReveal=run(ai,bi,a,b,false);
        check(!oldReveal.server && !oldReveal.client,"lower complete reveal revision fails closed");
        check(a.disk().pending().size()==1 && b.dataCommits==2
                && b.disk().peerProjection().get(0).fields().get(1).equals(SECRET_TEXT),
                "no newer answer delivered or receipt on stale reveal");
        b.restoreSynthetic(newestReveal);
        success(run(ai,bi,a,b,false));
        check(a.disk().pending().isEmpty() && b.disk().peerProjection().size()==1
                && b.disk().peerProjection().get(0).fields().get(1).equals("Nova resposta sintética"),
                "coherent complete current grants resume delivery");

        // Real exchange rounds: both peers have revealed the old custom
        // prompt, then the owner edits while the client's answer is offline.
        // The server sees the peer's obsolete true before sending the edit.
        a.user(j->j.allow(Category.QUESTION,true));
        b.user(j->j.allow(Category.QUESTION,true));
        success(run(ai,bi,a,b,false));
        String customId=java.util.UUID.randomUUID().toString();
        String customPrompt="Pergunta própria de A?";
        String customSubject=SharedJournal.answerSubject(aPin,"custom-a",customPrompt);
        String customAnswer=java.util.UUID.randomUUID().toString();
        a.user(j->j.queue(customId,Category.QUESTION,"",false,List.of("custom-a",customPrompt)));
        success(run(ai,bi,a,b,false));
        a.user(j->j.allowReveal(customSubject,true));
        b.user(j->j.allowReveal(customSubject,true));
        success(run(ai,bi,a,b,false));
        b.user(j->j.queue(customAnswer,Category.ANSWER,customSubject,false,
                List.of(customPrompt,"Resposta antiga","2026-12-30T13:00:00Z")));
        success(run(ai,bi,a,b,false));
        check(a.disk().peerProjection().stream().anyMatch(c->c.id().equals(customAnswer)),
                "old exact edition initially received only after mutual reveal");
        b.user(j->j.queue(customAnswer,Category.ANSWER,customSubject,false,
                List.of(customPrompt,"Resposta offline","2026-12-30T13:10:00Z")));
        SharedJournal.Change obsoleteAnswer=b.disk().pending().stream()
                .filter(c->c.id().equals(customAnswer)).findFirst().orElseThrow();
        a.user(j->j.queue(customId,Category.QUESTION,"",false,List.of("custom-a","Nova edição?")));
        success(run(ai,bi,a,b,false));
        check(a.disk().remoteRevealVersions().get(customSubject).allowed(),
                "obsolete authenticated true retained as raw rollback watermark");
        rejects(()->a.disk().currentProof(Category.ANSWER,customSubject),
                "raw true cannot authorize the retired edition");
        rejects(()->a.disk().accept(obsoleteAnswer),"old offline answer rejected");
        check(b.disk().pending().stream().noneMatch(c->c.category()==Category.ANSWER
                &&c.subject().equals(customSubject))
                &&a.disk().peerProjection().stream().noneMatch(c->c.id().equals(customAnswer)),
                "catalog-first phase retires receiver pending answer and prior projection");
        var observed=a.disk().remoteRevealVersions().get(customSubject);
        var grant=a.disk().answerGrant(customSubject);
        rejects(()->a.disk().accept(new SharedJournal.Reveal(EPOCH,bPin,customSubject,
                grant.peerConsent(),grant.localConsent(),new SharedJournal.Version(observed.number(),false))),
                "conflicting actual same-version control still rejected");
        success(run(ai,bi,a,b,false));
        check(!a.disk().remoteRevealVersions().get(customSubject).allowed(),
                "peer authentic false converges after catalog update");
        String edited=SharedJournal.answerSubject(aPin,"custom-a","Nova edição?");
        a.user(j->j.allowReveal(edited,true)); b.user(j->j.allowReveal(edited,true));
        success(run(ai,bi,a,b,false));
        check(a.disk().currentProof(Category.ANSWER,edited)!=null,"new distinct edition may reveal");
        a.user(j->j.queue(customId,Category.QUESTION,"",false,List.of("custom-a",customPrompt)));
        success(run(ai,bi,a,b,false));
        success(run(ai,bi,a,b,false));
        rejects(()->a.disk().allowReveal(customSubject,true),"restored exact edition stays retired");
        rejects(()->b.disk().allowReveal(customSubject,true),"retirement survives peer restart");
        check(!a.disk().knownCustomQuestion(aPin,"custom-a",customPrompt)
                &&!b.disk().knownCustomQuestion(aPin,"custom-a",customPrompt),
                "restored exact edition is not a shared daily candidate");

        // Reverse ownership/transport order. B (client) deletes while A
        // (server) has a pending response to the still-revealed old question.
        String deletedId=java.util.UUID.randomUUID().toString();
        String deletedPrompt="Pergunta própria de B?";
        String deletedSubject=SharedJournal.answerSubject(bPin,"custom-b",deletedPrompt);
        String deletedAnswer=java.util.UUID.randomUUID().toString();
        b.user(j->j.queue(deletedId,Category.QUESTION,"",false,List.of("custom-b",deletedPrompt)));
        success(run(ai,bi,a,b,false));
        a.user(j->j.allowReveal(deletedSubject,true)); b.user(j->j.allowReveal(deletedSubject,true));
        success(run(ai,bi,a,b,false));
        a.user(j->j.queue(deletedAnswer,Category.ANSWER,deletedSubject,false,
                List.of(deletedPrompt,"Resposta offline","2026-12-30T13:20:00Z")));
        b.user(j->j.queue(deletedId,Category.QUESTION,"",true,List.of()));
        success(run(ai,bi,a,b,false)); success(run(ai,bi,a,b,false));
        check(a.disk().pending().stream().noneMatch(c->c.id().equals(deletedAnswer))
                &&b.disk().peerProjection().stream().noneMatch(c->c.id().equals(deletedAnswer)),
                "reverse-order delete retires old pending answer");
        rejects(()->b.disk().currentProof(Category.ANSWER,deletedSubject),
                "deleted edition remains blocked");

        // Category revoke exchanges both consents before controls. Old true
        // controls can converge without blocking either peer and no old data.
        String revokeId=java.util.UUID.randomUUID().toString();
        String revokePrompt="Outra pergunta?";
        String revokeSubject=SharedJournal.answerSubject(aPin,"custom-revoke",revokePrompt);
        String revokeAnswer=java.util.UUID.randomUUID().toString();
        a.user(j->j.queue(revokeId,Category.QUESTION,"",false,List.of("custom-revoke",revokePrompt)));
        success(run(ai,bi,a,b,false));
        a.user(j->j.allowReveal(revokeSubject,true)); b.user(j->j.allowReveal(revokeSubject,true));
        success(run(ai,bi,a,b,false));
        b.user(j->j.queue(revokeAnswer,Category.ANSWER,revokeSubject,false,
                List.of(revokePrompt,"Resposta offline","2026-12-30T13:30:00Z")));
        a.user(j->j.allow(Category.QUESTION,false));
        success(run(ai,bi,a,b,false)); success(run(ai,bi,a,b,false));
        check(b.disk().pending().stream().noneMatch(c->c.id().equals(revokeAnswer))
                &&a.disk().peerProjection().stream().noneMatch(c->c.id().equals(revokeAnswer)),
                "catalog revocation retires old answer and still reconnects");
        a.user(j->j.allow(Category.QUESTION,true));
        success(run(ai,bi,a,b,false));
        rejects(()->a.disk().allowReveal(revokeSubject,true),"catalog regrant never resurrects old reveal");
        String unknown=SharedJournal.answerSubject(bPin,"unseen","Pergunta não recebida?");
        var unknownGrant=a.disk().answerGrant(unknown);
        rejects(()->a.disk().accept(new SharedJournal.Reveal(EPOCH,bPin,unknown,
                unknownGrant.peerConsent(),unknownGrant.localConsent(),new SharedJournal.Version(1,true))),
                "unknown custom control is not treated as obsolete history");

        // Automatic answer policy is a distinct local opt-in. Neither
        // answer payload goes over TLS until the exact peer reveal arrives.
        String autoPrompt="Uma pergunta com resposta dos dois?";
        String autoSubject=SharedJournal.answerSubject("builtin","auto-answer-fixture",autoPrompt);
        String aSource="answer:auto-a",bSource="answer:auto-b";
        a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),true));
        b.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),true));
        a.user(j->j.stageNewAnswer(aSource,autoSubject,
                List.of(autoPrompt,"Resposta privada A","2026-12-30T14:00:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        check(a.disk().waitingAnswerCount()==1&&a.disk().pending().stream().noneMatch(c->c.subject().equals(autoSubject)),
                "one answer durably waiting, not in the wire outbox");
        success(run(ai,bi,a,b,false));
        check(a.disk().waitingAnswerCount()==1&&b.disk().peerProjection().stream().noneMatch(c->c.subject().equals(autoSubject)),
                "one-sided automatic answer never transferred on real TLS");
        check(!new String(a.sealed,StandardCharsets.UTF_8).contains("Resposta privada A"),"waiting payload encrypted");
        a.user(j->j.editWaitingAnswer(aSource,autoSubject,
                List.of(autoPrompt,"Resposta mais recente A","2026-12-30T14:01:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        b.user(j->j.stageNewAnswer(bSource,autoSubject,
                List.of(autoPrompt,"Resposta B","2026-12-30T14:01:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        success(run(ai,bi,a,b,false));
        check(a.disk().waitingAnswerCount()==0&&b.disk().waitingAnswerCount()==0,
                "both exact reveals promote waiting intents atomically");
        check(a.disk().peerProjection().stream().anyMatch(c->c.subject().equals(autoSubject)&&
                c.fields().get(1).equals("Resposta B"))
                &&b.disk().peerProjection().stream().anyMatch(c->c.subject().equals(autoSubject)&&
                c.fields().get(1).equals("Resposta mais recente A")),
                "both actual replies, latest waiting revision only");
        success(run(ai,bi,a,b,false));
        check(a.disk().peerProjection().stream().filter(c->c.subject().equals(autoSubject)).count()==1
                &&b.disk().peerProjection().stream().filter(c->c.subject().equals(autoSubject)).count()==1,
                "persistent outbox ACK and repeated exchange do not duplicate");

        String deleteAutoPrompt="Pergunta com resposta removida?";
        String deleteAutoSubject=SharedJournal.answerSubject("builtin","auto-delete-fixture",deleteAutoPrompt);
        String deleteAutoSource="answer:auto-delete";
        a.user(j->j.stageNewAnswer(deleteAutoSource,deleteAutoSubject,
                List.of(deleteAutoPrompt,"Não deve sair","2026-12-30T14:02:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        success(run(ai,bi,a,b,false));
        a.user(j->{var binding=j.lookupSource(Category.ANSWER,deleteAutoSource,deleteAutoSubject);
            return j.retireSource(binding.id(),Category.ANSWER,deleteAutoSource,deleteAutoSubject,null);});
        // B answers offline, based on the previously received offer. Consent
        // exchange must retire this pending payload before any transfer.
        b.user(j->j.stageNewAnswer("answer:auto-delete-peer",deleteAutoSubject,
                List.of(deleteAutoPrompt,"Resposta offline B","2026-12-30T14:03:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        success(run(ai,bi,a,b,false));
        check(a.disk().waitingAnswerCount()==0
                &&a.disk().peerProjection().stream().noneMatch(c->c.subject().equals(deleteAutoSubject))
                &&b.disk().pending().stream().noneMatch(c->c.subject().equals(deleteAutoSubject)),
                "pending deletion and new peer answer cannot leak after consent exchange");

        // Explicit manual exact reveal is allowed even if the other user did
        // not take the auto-on-answer route. A distinct policy disable later
        // must not revoke that explicit grant.
        String explicitPrompt="Uma pergunta já autorizada?";
        String explicitSubject=SharedJournal.answerSubject("builtin","auto-manual-fixture",explicitPrompt);
        a.user(j->j.allowReveal(explicitSubject,true)); b.user(j->j.allowReveal(explicitSubject,true));
        success(run(ai,bi,a,b,false));
        a.user(j->j.stageNewAnswer("answer:auto-manual",explicitSubject,
                List.of(explicitPrompt,"Permitida manualmente","2026-12-30T14:04:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        check(a.disk().pending().stream().anyMatch(c->c.subject().equals(explicitSubject)),
                "pre-existing explicit exact mutual grant may promote immediately");
        success(run(ai,bi,a,b,false));
        String pausePrompt="Pergunta ainda privada?";
        String pauseSubject=SharedJournal.answerSubject("builtin","auto-pause-fixture",pausePrompt);
        String pauseSource="answer:auto-pause";
        a.user(j->j.stageNewAnswer(pauseSource,pauseSubject,
                List.of(pausePrompt,"Não compartilhar","2026-12-30T14:05:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),false));
        check(a.disk().waitingAnswerCount()==0&&!a.disk().autoAnswerPolicy().allowed(),
                "pause discards waiting but retains personal source outside journal");
        check(a.disk().currentProof(Category.ANSWER,explicitSubject)!=null,
                "pause automatic policy preserves explicit manual grant");
        a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),true));
        rejects(()->a.user(j->j.stageNewAnswer(pauseSource,pauseSubject,
                List.of(pausePrompt,"Não compartilhar","2026-12-30T14:05:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number())),
                "paused old source never auto-created after re-enable");
        success(run(ai,bi,a,b,false));
        check(b.disk().peerProjection().stream().noneMatch(c->c.subject().equals(pauseSubject)),
                "paused response never transferred");
        String revokeAutoSubject=SharedJournal.answerSubject("builtin","auto-revoke-fixture",pausePrompt);
        String revokeAutoSource="answer:auto-revoke";
        a.user(j->j.stageNewAnswer(revokeAutoSource,revokeAutoSubject,
                List.of(pausePrompt,"Privado","2026-12-30T14:06:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        b.user(j->j.allow(Category.ANSWER,false));
        success(run(ai,bi,a,b,false));
        check(a.disk().waitingAnswerCount()==0&&!a.disk().autoAnswerPolicy().allowed(),
                "peer category revoke retires all waiting and automatic option");
        b.user(j->j.allow(Category.ANSWER,true));
        success(run(ai,bi,a,b,false));
        a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number(),true));
        rejects(()->a.user(j->j.stageNewAnswer(revokeAutoSource,revokeAutoSubject,
                List.of(pausePrompt,"Privado","2026-12-30T14:06:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number())),
                "revoked history cannot reappear after both grants");
        rejects(()->a.user(j->j.stageNewAnswer("answer:invalid-prompt",revokeAutoSubject,
                List.of("Outro conteúdo","Privado","2026-12-30T14:06:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number())),
                "answer waiting exact q2 prompt is enforced");

        var oldPolicy=a.disk().autoAnswerPolicy();
        a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),
                j.remoteConsent(Category.ANSWER).number(),false));
        a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),
                j.remoteConsent(Category.ANSWER).number(),true));
        rejects(()->a.user(j->j.selectAutoAnswers(oldPolicy,j.localConsent(Category.ANSWER).number(),
                j.remoteConsent(Category.ANSWER).number(),false)),"stale displayed auto selection refused");
        rejects(()->a.user(j->j.selectAutoAnswers(j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number()-1,
                j.remoteConsent(Category.ANSWER).number(),false)),"stale category grant cannot toggle automatic preference");
        rejects(()->a.user(j->j.editWaitingAnswer("answer:old-history",revokeAutoSubject,
                List.of(pausePrompt,"Histórico","2026-12-30T14:08:00Z"),j.autoAnswerPolicy(),
                j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number())),
                "historical update never creates waiting intent");
        String waitingCustomId=java.util.UUID.randomUUID().toString();
        String waitingCustomPrompt="Uma pergunta nova personalizada?";
        String waitingCustomSubject=SharedJournal.answerSubject(aPin,"auto-custom-new",waitingCustomPrompt);
        a.user(j->j.queue(waitingCustomId,Category.QUESTION,"",false,List.of("auto-custom-new",waitingCustomPrompt)));
        success(run(ai,bi,a,b,false));
        a.user(j->j.stageNewAnswer("answer:auto-custom-wait",waitingCustomSubject,
                List.of(waitingCustomPrompt,"Privado até o outro responder","2026-12-30T14:09:00Z"),
                j.autoAnswerPolicy(),j.localConsent(Category.ANSWER).number(),j.remoteConsent(Category.ANSWER).number()));
        check(a.disk().waitingAnswerCount()==1,"confirmed custom exact question can wait");
        rejects(()->SharedJournal.decode(a.disk().encode(),"141e388e-9ccf-43d6-8016-a9039c3c2787",aPin,bPin),
                "waiting encrypted journal cannot restore under another epoch");
        a.user(j->j.queue(waitingCustomId,Category.QUESTION,"",false,List.of("auto-custom-new","Edição nova?")));
        success(run(ai,bi,a,b,false)); success(run(ai,bi,a,b,false));
        check(a.disk().waitingAnswerCount()==0&&b.disk().peerProjection().stream().noneMatch(c->c.subject().equals(waitingCustomSubject)),
                "custom edition change retires waiting exact answer before any transfer");

        a.activate();
        ByteArrayOutputStream bad=new ByteArrayOutputStream();
        new DataOutputStream(bad).writeInt(Integer.MAX_VALUE);
        rejects(()->SharedExchange.serverRound(new DataInputStream(new ByteArrayInputStream(bad.toByteArray())),
                new DataOutputStream(new ByteArrayOutputStream()),a),"malformed batch bounded");
        a.deactivate();
        rejects(()->a.read(),"locked/generation gate");
        System.out.println("SharedExchange TLS v2 synthetic checks: "+checks+" passed");
    }
}
