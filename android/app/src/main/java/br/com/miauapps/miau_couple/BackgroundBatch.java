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
            var reveals=journal.revealFrames();out.writeInt(reveals.size());
            for(var reveal:reveals)SharedJournal.writeMessage(out,reveal);
            SharedJournal.writeMessage(out,message);
        }
        if(bytes.size()>BackgroundEnvelope.MAX_PLAIN)throw new IOException("Background batch bound");
        return bytes.toByteArray();
    }
    static Candidate apply(SharedJournal current,byte[] plain)throws IOException{
        if(plain==null||plain.length>BackgroundEnvelope.MAX_PLAIN)throw new IOException("Background batch bound");
        try(DataInputStream in=new DataInputStream(new ByteArrayInputStream(plain))){
            if(in.readInt()!=MAGIC)throw new IOException("Background batch protocol");
            int count=in.readInt();
            if(count!=SharedJournal.Category.values().length)throw new IOException("Consent count");
            var seen=EnumSet.noneOf(SharedJournal.Category.class);
            SharedJournal next=current;
            for(int i=0;i<count;i++){
                if(!(SharedJournal.readMessage(in) instanceof SharedJournal.Consent f)||
                   !seen.add(f.category())||f.value().number()<next.remoteConsent(f.category()).number())
                    throw new IOException("Consent rollback or duplicate");
                next=next.accept(f);
            }
            count=in.readInt();
            if(count<0||count>SharedJournal.MAX_REVEALS)throw new IOException("Reveal count");
            var known=next.remoteRevealVersions();
            Set<String> questions=new HashSet<>();
            for(int i=0;i<count;i++){
                if(!(SharedJournal.readMessage(in) instanceof SharedJournal.Reveal f)||!questions.add(f.question()))
                    throw new IOException("Reveal duplicate");
                var prior=known.get(f.question());
                if(prior!=null&&f.value().number()<prior.number())throw new IOException("Reveal rollback");
                next=next.accept(f);
            }
            if(!questions.containsAll(known.keySet()))throw new IOException("Omitted reveal control");
            var message=SharedJournal.readMessage(in);
            if(in.read()!=-1)throw new IOException("Trailing background batch");
            if(message instanceof SharedJournal.Change change){
                var applied=next.accept(change);
                return new Candidate(applied.next(),applied.receipt());
            }
            if(message instanceof SharedJournal.Receipt receipt)
                return new Candidate(next.accept(receipt),null);
            // A control-only update has no record and cannot acknowledge a change.
            if(message instanceof SharedJournal.Consent c && c.epoch().equals(next.epoch()) &&
                c.sender().equals(next.peer()) && c.category()==SharedJournal.Category.values()[0] &&
                c.value().equals(next.remoteConsent(c.category()))) return new Candidate(next,null);
            throw new IOException("Background message type");
        }catch(IllegalArgumentException invalid){throw new IOException("Background consent or identity rejected",invalid);}
    }
}
