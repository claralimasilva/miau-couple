package br.com.miauapps.miau_couple;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * One bounded application-data round on an already mutually confirmed
 * authenticated v2 connection. No sockets, key creation or v1 fallback.
 * The store must generation-fence every operation against the same active
 * TLS identity and pairing epoch. UI consent changes close the socket before
 * changing the durable grant, so an old in-flight write cannot continue.
 */
final class SharedExchange {
    private SharedExchange() {}

    record Transition<T>(SharedJournal next, T result) {}
    @FunctionalInterface interface Edit<T> {
        Transition<T> apply(SharedJournal current);
    }
    interface Store {
        void current() throws Exception;
        SharedJournal read() throws Exception;
        /** Atomic read/edit/commit; return result ONLY after durable write. */
        <T> T edit(Edit<T> transition) throws Exception;
    }

    /** Same authenticated consent and receipt rules as a local round.
     * Only profile and dates can travel on the short-lived invitation. */
    static void bootstrap(DataInputStream in,DataOutputStream out,Store store)throws Exception{
        var buffer=new java.io.ByteArrayOutputStream();
        var batch=new DataOutputStream(buffer);
        sendConsent(batch,store);
        store.current();out.write(buffer.toByteArray());out.flush();buffer.reset();
        receiveConsent(in,store);
        var journal=store.read();
        var rows=new java.util.ArrayList<SharedJournal.Change>();
        for(var c:journal.pending())if(profile(c.category()))rows.add(c);
        if(rows.size()>2)throw new IOException("Unexpected profile count");
        batch.writeInt(rows.size());
        for(var row:rows)write(batch,row,store);
        if(!store.read().pending().containsAll(rows))throw new IOException("Profile changed");
        out.write(buffer.toByteArray());out.flush();buffer.reset();
        int count=readInt(in,store);
        if(count<0||count>2)throw new IOException("Profile count");
        var seen=java.util.EnumSet.noneOf(SharedJournal.Category.class);
        for(int i=0;i<count;i++){
            if(!(read(in,store) instanceof SharedJournal.Change c)||!profile(c.category())||!seen.add(c.category()))
                throw new IOException("Unexpected profile category");
            SharedJournal.Receipt receipt=store.edit(current->{
                var applied=current.accept(c);
                return new Transition<>(applied.next(),applied.receipt());
            });
            write(batch,receipt,store);
        }
        if(count!=0){store.current();out.write(buffer.toByteArray());out.flush();}
        for(var row:rows){
            var receipt=new SharedJournal.Receipt(row.epoch(),journal.peer(),row.id(),row.category(),
                row.revision(),row.subject(),row.fence().reversed());
            if(!receipt.equals(read(in,store)))throw new IOException("Unexpected profile receipt");
            store.edit(current->new Transition<>(current.accept(receipt),null));
        }
    }
    private static boolean profile(SharedJournal.Category category){
        return category==SharedJournal.Category.NAME||category==SharedJournal.Category.DATES;
    }

    static void serverRound(DataInputStream in, DataOutputStream out, Store store) throws Exception {
        // Consent from both sides before any per-question reveal or data.
        receiveConsent(in, store);
        sendConsent(out, store);
        receiveReveals(in, store);
        sendReveals(out, store);
        boolean receivedQuestion = receiveChange(in, out, store, true);
        boolean sentQuestion = sendChange(in, out, store, true);
        // Catalog edits/tombstones retire old answers first, irrespective of
        // client/server order. If either side moved a catalog record, defer
        // all other payloads to a fresh round with fresh reveal controls.
        if (!receivedQuestion && !sentQuestion) {
            receiveChange(in, out, store, false);
            sendChange(in, out, store, false);
        }
    }

    static void clientRound(DataInputStream in, DataOutputStream out, Store store) throws Exception {
        sendConsent(out, store);
        receiveConsent(in, store);
        sendReveals(out, store);
        receiveReveals(in, store);
        boolean sentQuestion = sendChange(in, out, store, true);
        boolean receivedQuestion = receiveChange(in, out, store, true);
        if (!sentQuestion && !receivedQuestion) {
            sendChange(in, out, store, false);
            receiveChange(in, out, store, false);
        }
    }

    private static void writeInt(DataOutputStream out, int count, Store store) throws Exception {
        store.current();
        out.writeInt(count);
        out.flush();
    }
    private static int readInt(DataInputStream in, Store store) throws Exception {
        store.current();
        int count = in.readInt();
        store.current();
        return count;
    }
    private static void write(DataOutputStream out, SharedJournal.Message m,
                              Store store) throws Exception {
        store.current();
        SharedJournal.writeMessage(out, m);
    }
    private static SharedJournal.Message read(DataInputStream in, Store store) throws Exception {
        store.current();
        SharedJournal.Message m = SharedJournal.readMessage(in);
        store.current();
        return m;
    }

    private static void sendConsent(DataOutputStream out, Store store) throws Exception {
        List<SharedJournal.Consent> frames = store.read().consentFrames();
        writeInt(out, frames.size(), store);
        for (SharedJournal.Consent f : frames) write(out, f, store);
    }
    private static void receiveConsent(DataInputStream in, Store store) throws Exception {
        int count = readInt(in, store);
        if (count != SharedJournal.Category.values().length)
            throw new IOException("Wrong consent count");
        Set<SharedJournal.Category> seen = new HashSet<>();
        List<SharedJournal.Consent> frames = new ArrayList<>();
        for (int i=0; i<count; i++) {
            if (!(read(in, store) instanceof SharedJournal.Consent f) || !seen.add(f.category()))
                throw new IOException("Duplicate/missing category");
            frames.add(f);
        }
        store.edit(current -> {
            SharedJournal next = current;
            for (var f : frames) {
                // In a new TLS round this is the complete CURRENT peer state.
                // Ignoring an older grant here could keep a prior true consent
                // after the peer restored/revoked it. Fail closed before data.
                if (f.value().number() < next.remoteConsent(f.category()).number())
                    throw new IllegalArgumentException("Peer consent rollback");
                next = next.accept(f);
            }
            return new Transition<>(next, null);
        });
    }

    private static void sendReveals(DataOutputStream out, Store store) throws Exception {
        List<SharedJournal.Reveal> frames = store.read().revealFrames();
        writeInt(out, frames.size(), store);
        for (SharedJournal.Reveal f : frames) write(out, f, store);
    }
    private static void receiveReveals(DataInputStream in, Store store) throws Exception {
        int count = readInt(in, store);
        if (count < 0 || count > SharedJournal.MAX_REVEALS)
            throw new IOException("Wrong reveal count");
        Set<String> seen = new HashSet<>();
        List<SharedJournal.Reveal> frames = new ArrayList<>();
        long bytes=0;
        for (int i=0; i<count; i++) {
            if (!(read(in, store) instanceof SharedJournal.Reveal f) || !seen.add(f.question()))
                throw new IOException("Duplicate or invalid reveal");
            bytes+=SharedJournal.revealFrameBytes(f.question());
            if(bytes>SharedJournal.MAX_REVEAL_CONTROL_BYTES)throw new IOException("Reveal control byte limit");
            frames.add(f);
        }
        store.edit(current -> {
            SharedJournal next = current;
            var known = current.remoteRevealVersions();
            if (!seen.containsAll(known.keySet()))
                throw new IllegalArgumentException("Omitted peer reveal state");
            for (var f : frames) {
                SharedJournal.Version previous = known.get(f.question());
                if (previous != null && f.value().number() < previous.number())
                    throw new IllegalArgumentException("Peer reveal rollback");
                next = next.accept(f);
            }
            return new Transition<>(next, null);
        });
    }

    private static boolean sendChange(DataInputStream in, DataOutputStream out,
                                   Store store, boolean questionPhase) throws Exception {
        var journal = store.read();
        List<SharedJournal.Change> pending = journal.pending().stream()
                .filter(c -> (c.category() == SharedJournal.Category.QUESTION) == questionPhase).toList();
        if (pending.isEmpty()) {
            writeInt(out, 0, store);
            return false;
        }
        SharedJournal.Change change = pending.get(0);
        // Recheck exact pending record + grant before sending. A newly queued
        // revision can supersede it; later rounds deliver the latest revision.
        if (!store.read().pending().contains(change)) {
            writeInt(out, 0, store);
            return false;
        }
        writeInt(out, 1, store);
        if (!store.read().pending().contains(change))
            throw new IOException("Outbound state changed");
        write(out, change, store);
        SharedJournal.Receipt expected = new SharedJournal.Receipt(change.epoch(),
                journal.peer(), change.id(), change.category(), change.revision(),
                change.subject(), change.fence().reversed());
        SharedJournal.Message message = read(in, store);
        if (!expected.equals(message)) throw new IOException("Wrong or stale receipt");
        store.edit(current -> new Transition<>(current.accept(expected), null));
        return true;
    }

    private static boolean receiveChange(DataInputStream in, DataOutputStream out,
                                      Store store, boolean questionPhase) throws Exception {
        int count = readInt(in, store);
        if (count == 0) return false;
        if (count != 1 || !(read(in, store) instanceof SharedJournal.Change change)
                || (change.category() == SharedJournal.Category.QUESTION) != questionPhase)
            throw new IOException("Wrong change count/type/phase");
        // The method returns a receipt only AFTER the adapter commits.
        SharedJournal.Receipt receipt = store.edit(current -> {
            SharedJournal.Applied applied = current.accept(change);
            return new Transition<>(applied.next(), applied.receipt());
        });
        write(out, receipt, store);
        return true;
    }
}
