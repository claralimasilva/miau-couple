package br.com.miauapps.miau_couple;

import java.time.LocalDate;
import java.util.*;

/** Regression for ordinary long-lived pairs, without any real vault or relay. */
final class SharedCapacityTest {
    static int checks;
    static void check(boolean condition,String why){
        if(!condition)throw new AssertionError(why);
        checks++;
    }
    static String id(){return UUID.randomUUID().toString();}
    static SharedJournal controls(SharedJournal target,SharedJournal source){
        for(var c:source.consentFrames())target=target.accept(c);
        return target;
    }
    static SharedJournal reopen(SharedJournal j)throws Exception{
        return SharedJournal.decode(j.encode(),j.epoch(),j.own(),j.peer());
    }
    static void records()throws Exception{
        var c=SharedJournal.Category.MOOD;
        var a=SharedAutomaticTest.allowed(c);
        var b=new SharedJournal(a.epoch(),a.peer(),a.own()).allow(c,true);
        b=controls(b,a);
        var start=LocalDate.of(2023,1,1);
        // Use real records on both journals and application receipts.
        for(int i=0;i<1025;i++){
            String record=id(),day=start.plusDays(i).toString();
            a=a.queue(record,c,"",false,List.of(day,"happy"));
            var frame=a.pending().get(0);
            var accepted=b.accept(frame);
            b=accepted.next();a=a.accept(accepted.receipt());
        }
        a=reopen(a);b=reopen(b);
        check(a.pending().isEmpty()&&b.peerProjection().size()==1025,"1025 authorized daily moods persist");
        var sample=b.peerProjection().get(0);
        a=a.allow(c,false).allow(c,true);
        b=controls(b,a);
        check(b.peerProjection().isEmpty(),"revoked history not displayed");
        try{b.accept(sample);throw new AssertionError("old consent replay accepted");}
        catch(IllegalArgumentException expected){checks++;}
        a=a.queue(id(),c,"",false,List.of("2027-01-01","happy"));
        var fresh=a.pending().get(0);
        var delivery=b.accept(fresh);b=reopen(delivery.next());a=reopen(a.accept(delivery.receipt()));
        check(b.peerProjection().size()==1&&a.pending().isEmpty(),"fresh record after 1025 retired watermarks");
    }
    static void reveals(String[] args)throws Exception{
        var ia=BackgroundTransportTest.identity(args[0]);
        var ib=BackgroundTransportTest.identity(args[1]);
        var scope=new BackgroundEnvelope.Scope(id(),LanTls.fingerprint(ia.certificate()),LanTls.fingerprint(ib.certificate()));
        var key=BackgroundEnvelope.encryptionKey();
        var mood=SharedJournal.Category.MOOD;var answer=SharedJournal.Category.ANSWER;
        var a=new SharedJournal(scope.epoch(),scope.sender(),scope.recipient()).allow(mood,true).allow(answer,true);
        var b=new SharedJournal(scope.epoch(),scope.recipient(),scope.sender()).allow(mood,true).allow(answer,true);
        a=controls(a,b);b=controls(b,a);
        final String prompt="Pergunta sintética larga?";
        final String target=SharedJournal.answerSubject("builtin","large-999",prompt);
        for(int i=0;i<1000;i++){
            String q=SharedJournal.answerSubject("builtin","large-"+i,prompt);
            a=a.allowReveal(q,true);
        }
        b=b.allowReveal(target,true);
        for(var reveal:b.revealFrames())a=a.accept(reveal);
        a=reopen(a);
        check(a.revealFrames().size()==1000,"1000 current reveals after restart");
        var info=a.revealFrames().get(0);
        check(SharedJournal.revealFrameBytes(info.question())==SharedJournal.encodeMessage(info).length+4,"exact wire accounting");
        a=a.queue(id(),mood,"",false,List.of("2027-01-01","happy"));
        a=a.queue(id(),answer,target,false,List.of(prompt,"Resposta sintética","2027-01-01T00:00:00Z"));
        var outbox=new BackgroundOutbox();
        var packets=outbox.prepare(a,ia,key.getPublic(),Set.of(),null,true);
        check(packets.size()>=4&&packets.size()<=32,"large reveal history split into controls plus data");
        var retry=BackgroundOutbox.decode(outbox.encode()).prepare(a,ia,key.getPublic(),Set.of(),null,true);
        check(packets.keySet().equals(retry.keySet()),"paged retry keeps exact packet IDs");
        for(var e:packets.entrySet())check(Arrays.equals(e.getValue(),retry.get(e.getKey())),"paged retry bytes");
        var shuffled=new ArrayList<>(packets.entrySet());Collections.reverse(shuffled);
        // Data can arrive first; the exact answer's reveal travels with it.
        int receipts=0;
        for(var entry:shuffled){
            byte[] body=BackgroundEnvelope.open(entry.getValue(),scope,ia.certificate(),key.getPrivate());
            check(body.length<=BackgroundEnvelope.MAX_PLAIN,"each body fits existing relay");
            var applied=BackgroundBatch.apply(b,body);b=applied.next();
            if(applied.receipt()!=null){receipts++;a=a.accept(applied.receipt());}
        }
        b=reopen(b);
        check(receipts==2&&a.pending().isEmpty()&&b.peerProjection().size()==2,"data and receipts processed across pages");
        check(b.remoteRevealVersions().size()==1000&&b.answerGrant(target).peerReveal().allowed(),"all independent controls received");
        // Newly revoked target makes earlier signed data ineligible, even if
        // an envelope arrives after other pages (no replay/no false receipt).
        b=b.allowReveal(target,false);
        for(var entry:shuffled){
            byte[] body=BackgroundEnvelope.open(entry.getValue(),scope,ia.certificate(),key.getPrivate());
            var applied=BackgroundBatch.apply(b,body);b=applied.next();
        }
        check(b.peerProjection().stream().noneMatch(c->c.category()==answer),"old answer cannot reappear after revocation");
        // A hydrated old client can read unchanged on-disk codec when under
        // its previous limits; large pairs require both updated clients.
    }
    public static void main(String[] args)throws Exception{
        records();reveals(args);
        System.out.println("Long-lived journal and paged reveal controls: "+checks+" checks passed");
    }
}
