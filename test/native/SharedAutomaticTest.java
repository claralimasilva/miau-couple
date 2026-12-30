package br.com.miauapps.miau_couple;

import java.util.*;

final class SharedAutomaticTest {
    static final String EPOCH="141e388e-9ccf-43d6-8016-a9039c3c2787";
    static final String OWN="1".repeat(64),PEER="2".repeat(64);
    static int checks;
    static void check(boolean ok,String why){if(!ok)throw new AssertionError(why);checks++;}
    interface Try{void run()throws Exception;}
    static void reject(Try r,String why){try{r.run();}catch(Exception expected){checks++;return;}throw new AssertionError(why);}
    static SharedJournal allowed(SharedJournal.Category c){
        return new SharedJournal(EPOCH,OWN,PEER).allow(c,true)
          .accept(new SharedJournal.Consent(EPOCH,PEER,c,new SharedJournal.Version(1,true)));
    }
    static SharedJournal.AutoBatch batch(SharedJournal journal,SharedJournal.AutoKind kind,SharedJournal.Category c,
          String source,String subject,List<String> fields){
        return new SharedJournal.AutoBatch(UUID.randomUUID().toString(),EPOCH,OWN,PEER,List.of(
          new SharedJournal.AutoChange(kind,c,source,subject,fields,journal.currentProof(c,subject))));
    }
    static SharedJournal reopen(SharedJournal journal)throws Exception{
        return SharedJournal.decode(journal.encode(),EPOCH,OWN,PEER);
    }
    static void crashBoundaries()throws Exception{
        var c=SharedJournal.Category.MOOD;
        var base=allowed(c);
        var intent=batch(base,SharedJournal.AutoKind.CREATE,c,"mood:2026-12-30","",List.of("2026-12-30","happy"));
        String personal="{\"moods\":{\"2026-12-30\":\"happy\"},\"private\":\"synthetic\"}";
        var raw=AutoSnapshot.encode(new AutoSnapshot.State(personal,intent));
        var saved=AutoSnapshot.decode(raw);
        check(saved.personal().equals(personal)&&saved.pending().equals(intent),"personal and pending atomic codec");
        check(base.pending().isEmpty(),"save-before-journal crash no network");
        var first=base.applyAutomatic(saved.pending());
        check(first.queued()==1&&first.next().pending().size()==1,"recover one event");
        check(first.next().pending().get(0).fields().equals(List.of("2026-12-30","happy")),"typed content only");
        var recovered=reopen(first.next());
        var replay=recovered.applyAutomatic(saved.pending());
        check(replay.replay()&&replay.next()==recovered&&recovered.pending().get(0).revision()==1,"journal-before-clear crash safe");
        byte[] cleared=AutoSnapshot.encode(new AutoSnapshot.State(saved.personal(),null));
        check(AutoSnapshot.decode(cleared).pending()==null&&new String(cleared,java.nio.charset.StandardCharsets.UTF_8).equals(personal),"legacy personal codec after clearing; exported no intent");
        var oldId=recovered.pending().get(0).id();
        var update=batch(recovered,SharedJournal.AutoKind.UPDATE,c,"mood:2026-12-30","",List.of("2026-12-30","sad"));
        recovered=recovered.applyAutomatic(update).next();
        check(recovered.pending().get(0).id().equals(oldId)&&recovered.pending().get(0).revision()==2,"coalesced same owned item");
        var deletion=batch(recovered,SharedJournal.AutoKind.DELETE,c,"mood:2026-12-30","",List.of());
        recovered=recovered.applyAutomatic(deletion).next();
        check(recovered.pending().get(0).deleted(),"automatic tombstone");
        recovered=reopen(recovered);
        check(recovered.applyAutomatic(intent).replay()&&recovered.pending().get(0).deleted(),"old replay never resurrects");
        var newCreation=batch(recovered,SharedJournal.AutoKind.CREATE,c,"mood:2026-12-30","",List.of("2026-12-30","love"));
        var fresh=recovered.applyAutomatic(newCreation).next();
        check(fresh.pending().size()==2&&fresh.pending().stream().anyMatch(x->!x.deleted()&&!x.id().equals(oldId)),"recreated source gets new ID");
        byte[] corrupt=Arrays.copyOf(raw,raw.length+1);
        reject(()->AutoSnapshot.decode(corrupt),"trailing envelope");
        reject(()->AutoSnapshot.decode(new byte[]{1,2,3}),"unknown envelope");
    }
    static void privacy()throws Exception{
        var c=SharedJournal.Category.MEMORY;
        var journal=allowed(c);
        var historical=batch(journal,SharedJournal.AutoKind.UPDATE,c,"entry:local-1","",List.of("Private history","not exported","","0","general"));
        var res=journal.applyAutomatic(historical);
        check(res.privateCount()==1&&res.next().pending().isEmpty(),"unshared historical edit stays private");
        var created=batch(res.next(),SharedJournal.AutoKind.CREATE,c,"entry:local-2","",List.of("New","","","0","general"));
        var stale=res.next().allow(c,false).allow(c,true);
        reject(()->stale.applyAutomatic(created),"revoked then regranted proof must fail");
        check(stale.pending().isEmpty(),"no stale outbound");
        var other=new SharedJournal("341e388e-9ccf-43d6-8016-a9039c3c2787",OWN,PEER);
        reject(()->other.applyAutomatic(created),"other epoch");
        var applied=res.next().applyAutomatic(created);
        var conflicting=new SharedJournal.AutoBatch(created.id(),EPOCH,OWN,PEER,List.of(
          new SharedJournal.AutoChange(SharedJournal.AutoKind.CREATE,c,"entry:local-3","",List.of("Different","","","0","general"),res.next().currentProof(c,""))));
        reject(()->applied.next().applyAutomatic(conflicting),"conflicting replay ID");
        var unseen=allowed(SharedJournal.Category.ANSWER);
        String q=SharedJournal.answerSubject("builtin","base-1","Pergunta?");
        reject(()->batch(unseen,SharedJournal.AutoKind.CREATE,SharedJournal.Category.ANSWER,"answer:local-1",q,List.of("Pergunta?","private","2026-12-30T00:00:00Z")),"answer no mutual reveal");
        var both=unseen.allowReveal(q,true).accept(new SharedJournal.Reveal(EPOCH,PEER,q,1,1,new SharedJournal.Version(1,true)));
        var a=batch(both,SharedJournal.AutoKind.CREATE,SharedJournal.Category.ANSWER,"answer:local-1",q,List.of("Pergunta?","Resposta","2026-12-30T00:00:00Z"));
        check(both.applyAutomatic(a).queued()==1,"exact question reveal required");
        reject(()->both.allowReveal(q,false).allowReveal(q,true).applyAutomatic(a),"stale reveal fence");
    }
    public static void main(String[] args)throws Exception{
        crashBoundaries();privacy();System.out.println("Automatic encrypted snapshot/outbox synthetic checks: "+checks+" passed");
    }
}
