package br.com.miauapps.miau_couple;

import java.io.IOException;
import java.util.List;

/** Crash-boundary fixtures call the SAME persistence state machine as VaultStorage. */
final class SharedPairPersistenceTest {
    static final String OWN="a".repeat(64), PEER="b".repeat(64), OTHER="c".repeat(64);
    static final String EPOCH="52ca392b-93a5-4a92-bdb0-5313994fa050";
    static final String OTHER_EPOCH="6407cf9a-73fd-412a-9282-c27409258c33";
    static int checks;
    private static void check(boolean value,String reason) {
        if(!value) throw new AssertionError(reason);
        checks++;
    }
    private interface Throwing { void run() throws Exception; }
    private static void rejects(Throwing test,String name) {
        try { test.run(); }
        catch(Exception expected) { checks++; return; }
        throw new AssertionError("Expected failure: "+name);
    }

    /**
     * Atomic writes either preserve previous state or commit exact new bytes;
     * an injected crash before/after each boundary discards process memory.
     * The separate TLS fixture uses AES-GCM ciphertext. No data files/keys here.
     */
    static final class Disk implements SharedPairPersistence.Disk {
        String pairBytes;
        byte[] journalBytes;
        boolean incompleteArtifact, corrupt;
        int operations, crashAt;
        boolean crashAfter;
        Disk(LanState pair) { pairBytes=pair.encode(); }
        Disk restart() {
            Disk next=new Disk(readPair());
            next.journalBytes=journalBytes==null?null:journalBytes.clone();
            next.incompleteArtifact=incompleteArtifact; next.corrupt=corrupt;
            return next;
        }
        void crashAt(int op,boolean after) { operations=0; crashAt=op; crashAfter=after; }
        void change(Runnable mutation) throws IOException {
            operations++;
            if(operations==crashAt && !crashAfter) throw new IOException("Crash before atomic commit");
            mutation.run();
            if(operations==crashAt && crashAfter) throw new IOException("Crash after atomic commit");
        }
        @Override public LanState readPair() { return LanState.decode(pairBytes); }
        @Override public void writePair(LanState state) throws IOException {
            change(()->pairBytes=state.encode());
        }
        @Override public boolean hasJournalArtifact() { return journalBytes!=null || incompleteArtifact; }
        @Override public SharedJournal readJournal(String epoch,String own,String peer) throws IOException {
            if(corrupt || journalBytes==null || incompleteArtifact) throw new IOException("Journal not authenticated");
            return SharedJournal.decode(journalBytes,epoch,own,peer);
        }
        @Override public void writeJournal(SharedJournal journal) throws IOException {
            change(()->journalBytes=journal.encode());
        }
        @Override public void deleteJournal() throws IOException {
            change(()->{journalBytes=null; incompleteArtifact=false; corrupt=false;});
        }
    }

    private static LanState oldPair() {
        return LanState.EMPTY.pair(PEER,EPOCH).queue("love")
                .receive(new LanState.Frame(EPOCH,1,"happy",0),100);
    }
    private static void blockedLegacy(Disk disk,String why) {
        rejects(()->SharedPairPersistence.legacy(disk),why+" gate");
        rejects(()->SharedPairPersistence.confirmLegacy(disk,OWN,PEER,EPOCH),why+" confirm");
        LanState state=disk.readPair();
        if(state.sharedRequired()) {
            rejects(()->state.queue("happy"),why+" queue");
            rejects(state::frame,why+" frame");
            rejects(()->state.receive(new LanState.Frame(EPOCH,1,"happy",0),101),why+" receive");
        }
        SharedPairPersistence.LegacyMood view=SharedPairPersistence.legacyMood(state,disk.hasJournalArtifact(),false);
        check(!view.pending() && view.peerMood().isEmpty() && view.receivedAt()==0 && view.receivedSequence()==0,
                why+" no stale mood in UI");
    }

    private static void confirmBoundaries(boolean legacyPair) throws Exception {
        for(int boundary=1;boundary<=3;boundary++) {
            for(boolean after:new boolean[]{false,true}) {
                Disk disk=new Disk(legacyPair?oldPair():LanState.EMPTY);
                disk.crashAt(boundary,after);
                rejects(()->SharedPairPersistence.confirmShared(disk,OWN,PEER,EPOCH),
                        "confirm boundary "+boundary+"/"+after);
                Disk restarted=disk.restart();
                if(boundary==1 && !after) {
                    // No durable change and no ACK. Old legacy state remains
                    // exactly as before; there is no partial v2 marker/journal.
                    check(!restarted.readPair().sharedRequired() && !restarted.hasJournalArtifact(),
                            "zero committed v2 state");
                    check(SharedPairPersistence.legacy(restarted).equals(legacyPair?oldPair():LanState.EMPTY),
                            "old untouched state");
                } else {
                    blockedLegacy(restarted,"partial confirmed v2 boundary");
                    check(restarted.readPair().sharedOwn().equals(OWN) &&
                            restarted.readPair().pin().equals(PEER) &&
                            restarted.readPair().epoch().equals(EPOCH),"durable exact identity");
                    if(!restarted.readPair().sharedReady()) {
                        rejects(()->SharedPairPersistence.openReady(restarted,EPOCH,OWN,PEER),
                                "no projection from PENDING");
                        rejects(()->SharedPairPersistence.saveReady(restarted,
                                new SharedJournal(EPOCH,OWN,PEER),OWN),"no write from PENDING");
                    }
                    rejects(()->SharedPairPersistence.confirmShared(restarted,OTHER,PEER,EPOCH),"wrong local key");
                    rejects(()->SharedPairPersistence.confirmShared(restarted,OWN,OTHER,EPOCH),"wrong peer");
                    rejects(()->SharedPairPersistence.confirmShared(restarted,OWN,PEER,OTHER_EPOCH),"wrong epoch");
                }
                LanState ready=SharedPairPersistence.confirmShared(restarted,OWN,PEER,EPOCH);
                check(ready.sharedReady() && ready.paired() && restarted.hasJournalArtifact(),
                        "exact authenticated recovery READY");
                blockedLegacy(restarted,"READY after recovery");
                check(SharedPairPersistence.openReady(restarted,EPOCH,OWN,PEER).pending().isEmpty(),
                        "fresh journal only on confirmed pending pair");
                if(legacyPair) {
                    check(ready.pending()==1 && ready.peerMood().equals("happy"),
                            "legacy history retained locally, not exposed");
                }
            }
        }
    }
    private static Disk ready() throws Exception {
        Disk d=new Disk(oldPair());
        SharedPairPersistence.confirmShared(d,OWN,PEER,EPOCH);
        return d;
    }

    private static void orphansAndCorruption() throws Exception {
        Disk d=new Disk(oldPair());
        d.journalBytes=new SharedJournal(EPOCH,OWN,PEER).encode();
        blockedLegacy(d,"orphan journal on v1 marker");
        check(SharedPairPersistence.confirmShared(d,OWN,PEER,EPOCH).sharedReady(),
                "same exact authenticated peer may recover coherent orphan");
        Disk wrong=new Disk(oldPair());
        wrong.journalBytes=new SharedJournal(OTHER_EPOCH,OWN,PEER).encode();
        blockedLegacy(wrong,"wrong orphan");
        rejects(()->SharedPairPersistence.confirmShared(wrong,OWN,PEER,EPOCH),"wrong orphan never adopted");
        rejects(()->SharedPairPersistence.forget(wrong,OWN),"wrong orphan never deleted");
        check(wrong.hasJournalArtifact(),"wrong orphan preserved");
        Disk unknown=new Disk(LanState.EMPTY);
        unknown.journalBytes=new SharedJournal(EPOCH,OWN,PEER).encode();
        blockedLegacy(unknown,"unidentified unpaired orphan");
        rejects(()->SharedPairPersistence.confirmShared(unknown,OWN,PEER,EPOCH),"unidentified orphan blocks v2");
        rejects(()->SharedPairPersistence.forget(unknown,OWN),"no retired marker to authorize removal");
        check(unknown.hasJournalArtifact(),"unidentified file preserved");
        Disk incomplete=new Disk(oldPair().markSharedPending(OWN));
        incomplete.incompleteArtifact=true;
        blockedLegacy(incomplete,"partial atomic file");
        rejects(()->SharedPairPersistence.confirmShared(incomplete,OWN,PEER,EPOCH),"incomplete cannot authenticate");
        check(incomplete.incompleteArtifact,"partial preserved");
        Disk missing=ready();
        missing.journalBytes=null;
        blockedLegacy(missing,"READY missing journal");
        rejects(()->SharedPairPersistence.confirmShared(missing,OWN,PEER,EPOCH),"READY never recreates");
        rejects(()->SharedPairPersistence.openReady(missing,EPOCH,OWN,PEER),"READY projection denied");
        rejects(()->SharedPairPersistence.saveReady(missing,new SharedJournal(EPOCH,OWN,PEER),OWN),
                "READY missing journal cannot overwrite");
        check(!missing.hasJournalArtifact(),"no recreated file");
        SharedPairPersistence.forget(missing,OWN);
        check(missing.readPair().equals(LanState.EMPTY),"explicit forget lost file retires known marker");
        Disk corrupt=ready();
        corrupt.corrupt=true;
        rejects(()->SharedPairPersistence.forget(corrupt,OWN),"cannot authenticate retired data for deletion");
        check(corrupt.readPair().retiring() && corrupt.hasJournalArtifact(),"durable retired, corrupt file preserved");
        blockedLegacy(corrupt,"corrupt retiring");
        rejects(()->SharedPairPersistence.confirmShared(corrupt,OWN,PEER,EPOCH),"retired never pair");
    }
    private static void forgetBoundaries() throws Exception {
        for(int boundary=1;boundary<=3;boundary++) {
            for(boolean after:new boolean[]{false,true}) {
                Disk disk=ready();
                disk.crashAt(boundary,after);
                rejects(()->SharedPairPersistence.forget(disk,OWN),"forget boundary "+boundary+"/"+after);
                Disk restarted=disk.restart();
                if(boundary==3 && after) {
                    check(restarted.readPair().equals(LanState.EMPTY) && !restarted.hasJournalArtifact(),
                            "all retirement writes completed before crash");
                } else {
                    blockedLegacy(restarted,"interrupted explicit forget");
                    if(boundary!=1 || after) {
                        check(restarted.readPair().retiring() && !restarted.readPair().paired(),"revocation durable first");
                        rejects(()->SharedPairPersistence.confirmShared(restarted,OWN,PEER,EPOCH),"retiring blocks old link");
                        rejects(()->SharedPairPersistence.confirmShared(restarted,OWN,PEER,OTHER_EPOCH),"retiring blocks new link");
                        rejects(()->SharedPairPersistence.forget(restarted,OTHER),"wrong own cannot clean retired journal");
                    } else check(restarted.readPair().sharedReady(),"retirement not committed yet");
                }
                SharedPairPersistence.forget(restarted,OWN);
                check(restarted.readPair().equals(LanState.EMPTY) && !restarted.hasJournalArtifact(),
                        "explicit forget exact recovery leaves clean unpaired state");
            }
        }
    }
    public static void main(String[] args) throws Exception {
        var v1=SharedPairPersistence.legacyMood(oldPair(),false,false);
        check(v1.pending() && v1.peerMood().equals("happy") && v1.receivedAt()==100,"v1 status unchanged");
        check(SharedPairPersistence.legacyMood(oldPair(),false,true).peerMood().isEmpty(),"during v2 invitation mask legacy");
        confirmBoundaries(false); confirmBoundaries(true); orphansAndCorruption(); forgetBoundaries();
        System.out.println("Shared pair marker / crash-boundary checks: "+checks+" passed");
    }
}
