package br.com.miauapps.miau_couple;

import java.util.*;

/** Synthetic local model reservation + daily state in the encrypted journal codec. */
final class SharedLocalModelTest {
    static final String EPOCH="141e388e-9ccf-43d6-8016-a9039c3c2787";
    static final String OWN="1".repeat(64),PEER="2".repeat(64);
    static final String DIGEST="3".repeat(64),OTHER="4".repeat(64);
    static int checks;
    interface Attempt { void run() throws Exception; }
    static void check(boolean ok,String why) { if(!ok) throw new AssertionError(why);checks++; }
    static void reject(Attempt a,String why) {
        try { a.run(); } catch(Exception expected) { checks++;return; }
        throw new AssertionError("Expected rejection: "+why);
    }
    static final class Pair {
        SharedJournal own=new SharedJournal(EPOCH,OWN,PEER),peer=new SharedJournal(EPOCH,PEER,OWN);
        void controls(){
            for(var c:own.consentFrames()) peer=peer.accept(c);
            for(var c:peer.consentFrames()) own=own.accept(c);
            for(var c:own.revealFrames()) peer=peer.accept(c);
            for(var c:peer.revealFrames()) own=own.accept(c);
        }
        void allow(SharedJournal.Category c) {
            own=own.allow(c,true);peer=peer.allow(c,true);controls();
        }
        void restart() throws Exception {
            own=SharedJournal.decode(own.encode(),EPOCH,OWN,PEER);
            peer=SharedJournal.decode(peer.encode(),EPOCH,PEER,OWN);
        }
        void send() {
            for(var f:own.pending()) {
                var applied=peer.accept(f);peer=applied.next();own=own.accept(applied.receipt());
            }
        }
    }

    static SharedJournal share(Pair p,String id,SharedJournal.Category c,String source,String subject,List<String> fields) {
        return p.own.shareSource(id,c,source,subject,fields,p.own.currentProof(c,subject));
    }
    static SharedJournal retire(Pair p,String id,SharedJournal.Category c,String source,String subject) {
        return p.own.retireSource(id,c,source,subject,p.own.currentProof(c,subject));
    }
    static void resources() throws Exception {
        Map<SharedJournal.Category,List<String>> rows=new LinkedHashMap<>();
        rows.put(SharedJournal.Category.MOOD,List.of("2026-12-30","happy"));
        rows.put(SharedJournal.Category.CALENDAR,List.of("2026-12-30","Planejar","Nota"));
        rows.put(SharedJournal.Category.INTIMACY,List.of("2026-12-30"));
        rows.put(SharedJournal.Category.MEMORY,List.of("Memória","Nota","2026-12-30","0","general"));
        rows.put(SharedJournal.Category.PLAN,List.of("Plano","","","0","general"));
        rows.put(SharedJournal.Category.LIST,List.of("Lista","","","1","films"));
        rows.put(SharedJournal.Category.GIFT,List.of("Presente","","","0","wishes"));
        rows.put(SharedJournal.Category.DATES,List.of("marriage","2020-01-01","2022-01-01"));
        rows.put(SharedJournal.Category.NAME,List.of("Pessoa"));
        Pair pair=new Pair();
        // Pre-model journal without extension still decodes byte-exact.
        byte[] old=pair.own.encode();pair.restart();
        check(Arrays.equals(old,pair.own.encode()),"old journal compatibility");
        Map<SharedJournal.Category,String> ids=new HashMap<>();
        for(var row:rows.entrySet()) {
            var c=row.getKey();
            var reserve=pair.own.reserveSource(c,"source-1","");
            pair.own=reserve.next();ids.put(c,reserve.binding().id());
            check(pair.own.pending().isEmpty(),"reserve sends no history "+c);
            reject(()->share(pair,reserve.binding().id(),c,"source-1","",row.getValue()),"before grant "+c);
            pair.restart();
            var again=pair.own.reserveSource(c,"source-1","");
            check(again.next()==pair.own&&again.binding().id().equals(reserve.binding().id()),"stable restart "+c);
        }
        check(new HashSet<>(ids.values()).size()==rows.size(),"same source different category distinct");
        for(var row:rows.entrySet()) {
            var c=row.getKey();pair.allow(c);
            check(pair.own.pending().isEmpty(),"grant does not import old history "+c);
            pair.own=share(pair,ids.get(c),c,"source-1","",row.getValue());
            check(pair.own.pending().size()==1,"one explicit queue "+c);
            var immutable=pair.own;
            pair.own=share(pair,ids.get(c),c,"source-1","",row.getValue());
            check(pair.own==immutable,"local retry idempotent "+c);
            String wire=new String(SharedJournal.encodeMessage(pair.own.pending().get(0)),java.nio.charset.StandardCharsets.UTF_8);
            check(!wire.contains("source-1"),"local key never in frame "+c);
            pair.restart();pair.send();
            check(pair.own.pending().isEmpty()&&pair.peer.peerProjection().stream().anyMatch(r->r.category()==c&&r.fields().equals(row.getValue())),
                    "durable one item + ack "+c);
            check(share(pair,ids.get(c),c,"source-1","",row.getValue())==pair.own,
                    "same saved item not requeued after ack "+c);
        }
        var c=SharedJournal.Category.MEMORY;String id=ids.get(c);
        pair.own=share(pair,id,c,"source-1","",List.of("Editada","","2026-12-30","0","general"));
        check(pair.own.pending().get(0).revision()==2,"edit same stable network id");
        pair.send();
        var staleProof=pair.own.currentProof(c,"");
        pair.own=pair.own.allow(c,false);pair.controls();pair.restart();
        check(pair.peer.peerProjection().stream().noneMatch(r->r.category()==c),"revoke hides old content");
        pair.allow(c);
        check(pair.own.pending().isEmpty(),"regrant no implicit history");
        reject(()->pair.own.shareSource(id,c,"source-1","",rows.get(c),staleProof),"stale category confirmation after revoke/regrant");
        pair.own=share(pair,id,c,"source-1","",rows.get(c));pair.send();
        reject(()->pair.own.retireSource(id,c,"source-1","",staleProof),"stale retirement proof cannot queue");
        pair.own=retire(pair,id,c,"source-1","");
        check(pair.own.pending().get(0).deleted()&&pair.own.pending().get(0).fields().isEmpty(),"delete sends tombstone only");
        pair.send();pair.restart();
        check(pair.peer.peerProjection().stream().noneMatch(r->r.category()==c),"delete projection");
        var fresh=pair.own.reserveSource(c,"source-1","");
        pair.own=fresh.next();
        check(!id.equals(fresh.binding().id()),"never reuse retired ID");
        check(retire(pair,id,c,"source-1","")==pair.own,"stale old remove cannot affect recreation");
        reject(()->share(pair,id,c,"source-1","",rows.get(c)),"stale old share cannot affect recreation");
        reject(()->retire(pair,fresh.binding().id(),c,"different",""),"wrong source rejected");
        reject(()->SharedJournal.decode(pair.own.encode(),EPOCH,PEER,OWN),"wrong restored owner");
        var answer=SharedJournal.Category.ANSWER;
        String q=SharedJournal.answerSubject("builtin","base-1","Pergunta?");
        var answerId=pair.own.reserveSource(answer,"answer-1",q);
        pair.own=answerId.next();pair.allow(answer);
        reject(()->share(pair,answerId.binding().id(),answer,"answer-1",q,List.of("Pergunta?","Resposta","2026-12-30T00:00:00Z")),"answer remains private until reveal");
        pair.own=pair.own.allowReveal(q,true);pair.peer=pair.peer.allowReveal(q,true);pair.controls();
        var oldReveal=pair.own.currentProof(answer,q);
        pair.own=pair.own.allowReveal(q,false);pair.controls();
        pair.own=pair.own.allowReveal(q,true);pair.controls();
        reject(()->pair.own.shareSource(answerId.binding().id(),answer,"answer-1",q,
                List.of("Pergunta?","Resposta","2026-12-30T00:00:00Z"),oldReveal),"stale exact reveal confirmation");
        pair.own=share(pair,answerId.binding().id(),answer,"answer-1",q,List.of("Pergunta?","Resposta","2026-12-30T00:00:00Z"));
        reject(()->share(pair,answerId.binding().id(),answer,"answer-1",SharedJournal.answerSubject("builtin","base-1","Editada?"),List.of("Editada?","Resposta","2026-12-30T00:00:00Z")),"prompt version bound");
        pair.send();pair.restart();
        check(pair.peer.peerProjection().stream().anyMatch(r->r.category()==answer&&r.subject().equals(q)),"answer exact reveal");
    }

    static void daily() throws Exception {
        Pair p=new Pair();p.allow(SharedJournal.Category.DAILY);
        var first=p.own.assignDaily("2026-12-28",List.of("builtin:a","builtin:b","builtin:c"),DIGEST,n->n-1);
        p.own=first.next();check(first.assignment().questionId().equals("builtin:c"),"chosen once");
        p.restart();p.send();
        check(p.peer.peerProjection().size()==1&&p.peer.peerProjection().get(0).fields().get(0).equals("builtin:c"),"same peer assignment");
        var again=p.own.assignDaily("2026-12-28",List.of("builtin:a"),OTHER,n->{throw new AssertionError("reroll");});
        check(again.next()==p.own&&again.assignment().equals(first.assignment()),"immutable date across pool change/restart");
        var second=p.own.assignDaily("2026-12-29",List.of("builtin:a","builtin:b"),DIGEST,n->0);
        p.own=second.next();check(second.assignment().questionId().equals("builtin:a"),"removed ID not forgotten");
        var third=p.own.assignDaily("2026-12-30",List.of("builtin:a","builtin:b","builtin:c"),DIGEST,n->0);
        p.own=third.next();check(third.assignment().questionId().equals("builtin:b"),"readded ID not repeated");
        p.restart();
        var fourth=p.own.assignDaily("2026-12-31",List.of("builtin:a","builtin:b","builtin:c"),DIGEST,n->0);
        p.own=fourth.next();check(fourth.assignment().questionId().equals("builtin:a"),"only reset exhausted pool");
        reject(()->p.peer.assignDaily("2027-01-01",List.of("builtin:a"),DIGEST,n->0),"noncoordinator");
        reject(()->p.own.assignDaily("2026-12-27",List.of("builtin:a"),DIGEST,n->0),"backdate");
        p.own=p.own.allow(SharedJournal.Category.DAILY,false);p.controls();
        reject(()->p.own.assignDaily("2027-01-01",List.of("builtin:a"),DIGEST,n->0),"revoked");
        p.allow(SharedJournal.Category.DAILY);p.restart();
        check(p.own.pending().isEmpty(),"regrant never resurrects prior daily");
        check(p.own.assignDaily("2026-12-31",List.of("builtin:c"),OTHER,n->{throw new AssertionError("reroll");}).next()==p.own,
                "regrant no reroll or enqueue");
        byte[] raw=p.own.encode();
        byte[] bad=Arrays.copyOf(raw,raw.length+1);
        reject(()->SharedJournal.decode(bad,EPOCH,OWN,PEER),"reject trailing extension");
    }
    public static void main(String[] args) throws Exception {
        resources();daily();System.out.println("Shared local model synthetic checks: "+checks+" passed");
    }
}
