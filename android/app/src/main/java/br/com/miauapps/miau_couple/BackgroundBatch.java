package br.com.miauapps.miau_couple;

import java.io.*;
import java.util.*;

/** Exact existing shared-journal controls and a single message inside an
 * encrypted envelope. The importer applies this to the unlocked journal,
 * never to a copy writable by the locked transport. It returns a candidate;
 * the vault must commit it before an application-level receipt is produced. */
final class BackgroundBatch {
    private static final int MAGIC=0x4d434232;
    private BackgroundBatch(){}
    record Candidate(SharedJournal next,SharedJournal.Receipt receipt){}
    static byte[] encode(SharedJournal journal,SharedJournal.Message message)throws IOException{
        return encode(journal,message,journal.revealFrames());
    }
    static byte[] encode(SharedJournal journal,SharedJournal.Message message,
                         List<SharedJournal.Reveal> reveals)throws IOException{
        var allowedReveals=new HashSet<>(journal.revealFrames());
        if(reveals==null||reveals.size()>SharedJournal.MAX_REVEALS||
            !allowedReveals.containsAll(reveals)||new HashSet<>(reveals).size()!=reveals.size())
            throw new IOException("Background reveal subset");
        if(!(message instanceof SharedJournal.Change)&&!(message instanceof SharedJournal.Receipt)
            &&!journal.consentFrames().get(0).equals(message))
            throw new IOException("Background message type");
        if(!message.epoch().equals(journal.epoch())||!message.sender().equals(journal.own()))
            throw new IOException("Background message owner");
        if(message instanceof SharedJournal.Change change&&!journal.pending().contains(change))
            throw new IOException("Background change no longer pending");
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();
        try(DataOutputStream out=new DataOutputStream(bytes)){
            out.writeInt(MAGIC);
            var consents=journal.consentFrames();out.writeInt(consents.size());
            for(var consent:consents)SharedJournal.writeMessage(out,consent);
            out.writeInt(reveals.size());
            for(var reveal:reveals)SharedJournal.writeMessage(out,reveal);
            SharedJournal.writeMessage(out,message);
        }
        if(bytes.size()>BackgroundEnvelope.MAX_PLAIN)throw new IOException("Background batch bound");
        return bytes.toByteArray();
    }
    // Background snapshots are asynchronous. A lower version is an obsolete
    // observation, not an instruction to revoke current consent. Unlike the
    // strict interactive handshake, absent unrelated reveals are not rollback.
    private static void peer(SharedJournal journal,SharedJournal.Message message)throws IOException{
        if(!journal.epoch().equals(message.epoch())||!journal.peer().equals(message.sender()))
            throw new IOException("Background message owner");
    }
    private static void answerScope(SharedJournal journal,String question)throws IOException{
        String scope=question.split("/",-1)[1]; // codec validated the reference
        if(!scope.equals("builtin")&&!scope.equals(journal.own())&&!scope.equals(journal.peer()))
            throw new IOException("Unknown custom question author");
    }
    private static boolean obsolete(long sender,long receiver,long remote,long local)throws IOException{
        // Never discard an envelope awaiting a newer dependency.
        if(sender>remote||receiver>local)throw new IOException("Background dependency missing");
        return sender<remote||receiver<local;
    }
    private static boolean obsoleteTarget(SharedJournal journal,SharedJournal.Category category,
                                          String subject,SharedJournal.Fence fence)throws IOException{
        if(category==SharedJournal.Category.ANSWER)answerScope(journal,subject);
        if(obsolete(fence.senderConsent(),fence.receiverConsent(),
            journal.remoteConsent(category).number(),journal.localConsent(category).number()))return true;
        if(!journal.mutuallyAllowed(category))throw new IOException("Current consent conflict");
        if(category==SharedJournal.Category.ANSWER){
            var grant=journal.answerGrant(subject);
            if(obsolete(fence.senderReveal(),fence.receiverReveal(),
                grant.peerReveal().number(),grant.localReveal().number()))return true;
            if(journal.retiredAnswerEdition(subject))return true;
            if(!grant.peerReveal().allowed()||!grant.localReveal().allowed())
                throw new IOException("Current reveal conflict");
        }
        return false;
    }
    static Candidate apply(SharedJournal current,byte[] plain)throws IOException{
        if(plain==null||plain.length>BackgroundEnvelope.MAX_PLAIN)throw new IOException("Background batch bound");
        try(DataInputStream in=new DataInputStream(new ByteArrayInputStream(plain))){
            if(in.readInt()!=MAGIC)throw new IOException("Background batch protocol");
            int count=in.readInt();
            if(count!=SharedJournal.Category.values().length)throw new IOException("Consent count");
            var controls=new EnumMap<SharedJournal.Category,SharedJournal.Consent>(SharedJournal.Category.class);
            SharedJournal next=current;
            for(int i=0;i<count;i++){
                if(!(SharedJournal.readMessage(in) instanceof SharedJournal.Consent f)||
                   controls.putIfAbsent(f.category(),f)!=null)
                    throw new IOException("Consent duplicate");
                peer(next,f);
                next=next.accept(f); // monotone; same-version conflict still fails
            }
            count=in.readInt();
            if(count<0||count>SharedJournal.MAX_REVEALS)throw new IOException("Reveal count");
            var known=next.remoteRevealVersions();
            var reveals=new HashMap<String,SharedJournal.Reveal>();
            for(int i=0;i<count;i++){
                if(!(SharedJournal.readMessage(in) instanceof SharedJournal.Reveal f)||reveals.putIfAbsent(f.question(),f)!=null)
                    throw new IOException("Reveal duplicate");
                peer(next,f);
                answerScope(next,f.question());
                if(f.senderConsent()!=controls.get(SharedJournal.Category.ANSWER).value().number())
                    throw new IOException("Reveal snapshot conflict");
                var answer=SharedJournal.Category.ANSWER;
                if(obsolete(f.senderConsent(),f.receiverConsent(),next.remoteConsent(answer).number(),
                    next.localConsent(answer).number()))continue;
                var prior=known.get(f.question());
                if(prior!=null&&f.value().number()<prior.number())continue;
                next=next.accept(f);
            }
            var message=SharedJournal.readMessage(in);
            peer(next,message);
            if(in.read()!=-1)throw new IOException("Trailing background batch");
            if(message instanceof SharedJournal.Change change){
                if(change.fence().senderConsent()!=controls.get(change.category()).value().number()||
                    !controls.get(change.category()).value().allowed())
                    throw new IOException("Change snapshot conflict");
                var reveal=reveals.get(change.subject());
                if(change.category()==SharedJournal.Category.ANSWER&&reveal!=null&&
                    (reveal.value().number()!=change.fence().senderReveal()||!reveal.value().allowed()))
                    throw new IOException("Change reveal snapshot conflict");
                // Proven obsolete grant is consumed without projecting data or
                // manufacturing an application receipt.
                if(obsoleteTarget(next,change.category(),change.subject(),change.fence()))
                    return new Candidate(next,null);
                var applied=next.accept(change);
                return new Candidate(applied.next(),applied.receipt());
            }
            if(message instanceof SharedJournal.Receipt receipt){
                if(receipt.fence().senderConsent()!=controls.get(receipt.category()).value().number()||
                    !controls.get(receipt.category()).value().allowed())
                    throw new IOException("Receipt snapshot conflict");
                var reveal=reveals.get(receipt.subject());
                if(receipt.category()==SharedJournal.Category.ANSWER&&reveal!=null&&
                    (reveal.value().number()!=receipt.fence().senderReveal()||!reveal.value().allowed()))
                    throw new IOException("Receipt reveal snapshot conflict");
                if(obsoleteTarget(next,receipt.category(),receipt.subject(),receipt.fence()))
                    return new Candidate(next,null);
                return new Candidate(next.accept(receipt),null);
            }
            // Control-only update must match its authenticated snapshot, even
            // if this particular category has since advanced at the recipient.
            if(message instanceof SharedJournal.Consent c &&
                c.category()==SharedJournal.Category.values()[0] &&
                c.equals(controls.get(c.category()))) return new Candidate(next,null);
            throw new IOException("Background message type");
        }catch(IllegalArgumentException invalid){throw new IOException("Background consent or identity rejected",invalid);}
    }
}
