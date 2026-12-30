package br.com.miauapps.miau_couple;

import java.io.IOException;
import java.util.*;

/** Typed channel gate/schema test, pure JVM; no Android or real profiles. */
final class SharedBridgeTest {
    static final String EPOCH="141e388e-9ccf-43d6-8016-a9039c3c2787";
    static final String OWN="1".repeat(64),PEER="2".repeat(64);
    static final String ID="a5deec40-8131-4c7e-9fb8-747eb406bd14";
    static final String ID2="9f6b8679-10ce-44fd-9dd8-e603b965e4db";
    static final String ID3="05968b54-b594-4f21-a67a-47762cc33b05";
    static int checks;
    static void check(boolean v,String why) { if(!v) throw new AssertionError(why); checks++; }
    interface Throwing { void run() throws Exception; }
    static void reject(Throwing r,String why) {
        try { r.run(); }
        catch(Exception expected) { checks++; return; }
        throw new AssertionError("Expected rejection: "+why);
    }
    private static Map<String,Object> args(Object... pairs) {
        Map<String,Object> m=new HashMap<>();m.put("epoch",EPOCH);m.put("peer",PEER);
        for(int i=0;i<pairs.length;i+=2) m.put((String)pairs[i],pairs[i+1]);
        return m;
    }
    static final class Fixture implements SharedBridge.Session {
        SharedJournal own=new SharedJournal(EPOCH,OWN,PEER), peer=new SharedJournal(EPOCH,PEER,OWN);
        int calls,mutations;
        public SharedBridge.Connection sharedConnection() {
            calls++;return new SharedBridge.Connection("offline","","","","","",false,
                    "READY",EPOCH,PEER,true);
        }
        public SharedJournal sharedProjection() { calls++;return own; }
        public void inviteShared(){calls++;}
        public void connectShared(String qr){calls++;}
        public void confirmShared(String proof){calls++;}
        public void cancelShared(){calls++;}
        private void bound(String epoch,String peer) throws IOException {
            if(!EPOCH.equals(epoch)||!PEER.equals(peer)) throw new IOException("Wrong scope");
        }
        public void forgetShared(String epoch,String peer) throws Exception { bound(epoch,peer);mutations++; }
        public void allowSharedCategories(String epoch,String remote,Map<SharedJournal.Category,SharedJournal.GrantSelection> values) throws Exception {
            bound(epoch,remote);own=own.allowSelection(values);mutations++;
        }
        public void seedCurrentProfile(String epoch,String remote,List<SharedJournal.ProfileSeed> seeds)throws Exception {
            bound(epoch,remote);
            AutoSnapshot.verifyProfileSeed(seeds,new AutoSnapshot.CurrentProfile("Pessoa","marriage","2020-01-01","2022-03-04"));
            own=own.seedCurrentProfile(seeds);mutations++;
        }
        public void selectAutoAnswers(String epoch,String remote,SharedJournal.Version expected,long ownConsent,long peerConsent,boolean enabled)throws Exception {
            bound(epoch,remote);own=own.selectAutoAnswers(expected,ownConsent,peerConsent,enabled);mutations++;
        }
        public Map<String,Object> saveAutomatic(String expected,String personal,SharedJournal.AutoBatch batch)throws Exception {
            bound(batch.epoch(),batch.peer());
            own=own.applyAutomatic(batch).next();mutations++;
            return Map.of("saved",true,"pendingIntent",false);
        }
        public void allowSharedAnswer(String epoch,String remote,String author,String id,String prompt,boolean enabled,long localConsent,long peerConsent,long localRevision,long peerRevision) throws Exception {
            bound(epoch,remote);own=own.allowRevealSelection(SharedJournal.answerSubject(author,id,prompt),enabled,localConsent,peerConsent,localRevision,peerRevision);mutations++;
        }
        public SharedJournal.SourceBinding reserveSharedSource(String epoch,String remote,SharedJournal.Category c,String source,String subject) throws Exception {
            bound(epoch,remote);
            var r=own.reserveSource(c,source,subject,()->source.equals("local-2")?ID2:ID);
            own=r.next();mutations++;return r.binding();
        }
        public void shareSharedSource(String epoch,String remote,String id,SharedJournal.Category c,String source,String subject,boolean deleted,List<String> fields,SharedJournal.Fence expected) throws Exception {
            bound(epoch,remote);
            own=deleted?own.retireSource(id,c,source,subject,expected):own.shareSource(id,c,source,subject,fields,expected);
            mutations++;
        }
        public SharedJournal.DailyAssignment assignSharedDaily(String epoch,String remote,String day,List<String> eligible,String digest) throws Exception {
            bound(epoch,remote);
            var r=own.assignDaily(day,eligible,digest,n->n-1);
            own=r.next();mutations++;return r.assignment();
        }
        void syncControls() {
            for(var c:own.consentFrames()) peer=peer.accept(c);
            for(var c:peer.consentFrames()) own=own.accept(c);
            for(var c:own.revealFrames()) peer=peer.accept(c);
            for(var c:peer.revealFrames()) own=own.accept(c);
        }
        Map<String,Object> choice(SharedJournal.Category c,boolean allowed) {
            return Map.of("allowed",allowed,"localRevision",own.localConsent(c).number(),"peerRevision",own.remoteConsent(c).number());
        }
        void mutually(SharedJournal.Category c) throws Exception {
            call(this,"allow",args("selection",Map.of(c.name(),choice(c,true))));
            peer=peer.allow(c,true);syncControls();
        }
        void provide(String id,SharedJournal.Category c,List<String> fields) {
            peer=peer.queue(id,c,"",false,fields);
            var frame=peer.pending().stream().filter(r->r.id().equals(id)).findFirst().orElseThrow();
            var applied=own.accept(frame);own=applied.next();peer=peer.accept(applied.receipt());
        }
    }
    private static Object call(Fixture f,String method,Object args) throws Exception {
        return SharedBridge.dispatch(true,method,args,f);
    }
    @SuppressWarnings("unchecked") private static Map<String,Object> map(Object value) { return (Map<String,Object>)value; }
    @SuppressWarnings("unchecked") private static List<Map<String,Object>> records(Map<String,Object> page) {
        return (List<Map<String,Object>>)page.get("records");
    }
    static void gate() throws Exception {
        Fixture f=new Fixture();
        check(!SharedBridge.ENABLED,"production gate OFF");
        check(map(SharedBridge.dispatch(false,"capabilities",null,f)).equals(Map.of("version",2,"enabled",false,"resources",List.of())),
                "disabled capability exact and no private state");
        for(String operation:List.of("connection","invite","connect","confirm","cancel","forget","allow","answerGrant","allowAnswer",
                "questionCatalog","lookupRecord","lookupAnswer","reserveRecord","reserveAnswer","recordProof","answerProof","queueRecord","queueAnswer","dailyPool","assignDaily","records"))
            reject(()->SharedBridge.dispatch(false,operation,null,f),"disabled "+operation);
        check(f.calls==0&&f.mutations==0,"disabled gate untouched session");
    }
    static void recordsAndScope() throws Exception {
        Fixture f=new Fixture(); f.mutually(SharedJournal.Category.MEMORY);
        check(map(call(f,"lookupRecord",args("source","local-1","category","MEMORY"))).equals(Map.of("found",false)),"lookup missing creates nothing");
        var binding=map(call(f,"reserveRecord",args("source","local-1","category","MEMORY")));
        check(map(call(f,"lookupRecord",args("source","local-1","category","MEMORY"))).get("id").equals(binding.get("id")),"lookup exact reservation");
        check(binding.get("id").equals(ID)&&f.own.pending().isEmpty(),"reservation does not send");
        Object memoryProof=call(f,"recordProof",args("category","MEMORY"));
        call(f,"queueRecord",args("source","local-1","id",ID,"category","MEMORY","proof",memoryProof,"deleted",false,"payload",
                Map.of("title","Meu item","note","Texto sintético","day","2026-12-30","done",false,"listCategory","general")));
        check(f.own.pending().size()==1,"single explicit owned item");
        int previous=f.mutations;
        reject(()->call(f,"queueRecord",args("source","local-1","id",ID,"category","MEMORY","proof",memoryProof,"deleted",false,"payload",
                Map.of("title","x","note","y","day","","done",false,"listCategory","general","vault","snapshot"))),
                "extra private payload field");
        var stale=args("source","local-1","id",ID,"category","MEMORY","proof",memoryProof,"deleted",true,"payload",Map.of());
        stale.put("peer","f".repeat(64));
        reject(()->call(f,"queueRecord",stale),"wrong scope");
        reject(()->call(f,"queueRecord",args("source","local-1","id",ID,"category","MEMORY","proof",memoryProof,"deleted",true,"payload",Map.of("note","private"))),
                "deletion never sends original text");
        check(f.mutations==previous,"failed schema/scope untouched");
        f.provide(ID2,SharedJournal.Category.MEMORY,List.of("Par A","one","2026-12-30","0","general"));
        f.provide(ID3,SharedJournal.Category.MEMORY,List.of("Par B","two","2026-12-30","0","general"));
        Map<String,Object> page=map(call(f,"records",args("category","MEMORY","offset",0,"limit",1,"token","")));
        check(records(page).size()==1&&page.get("nextOffset").equals(1),"bounded first page");
        var record=records(page).get(0);
        check(record.get("author").equals(PEER)&&!record.toString().contains("Meu item"),"only peer projection");
        String token=(String)page.get("token");
        var second=map(call(f,"records",args("category","MEMORY","offset",1,"limit",1,"token",token)));
        check(records(second).size()==1&&second.get("nextOffset").equals(-1),"exact next page");
        f.provide(ID2,SharedJournal.Category.MEMORY,List.of("Par A","edit","2026-12-30","0","general"));
        reject(()->call(f,"records",args("category","MEMORY","offset",1,"limit",1,"token",token)),"stale cursor");
        var staleSelection=f.choice(SharedJournal.Category.MEMORY,false);
        call(f,"allow",args("selection",Map.of("MEMORY",staleSelection)));
        var empty=map(call(f,"records",args("category","MEMORY","offset",0,"limit",32,"token","")));
        check(records(empty).isEmpty(),"revoked projection immediately hidden");
        f.mutually(SharedJournal.Category.MEMORY);
        reject(()->call(f,"allow",args("selection",Map.of("MEMORY",staleSelection))),"stale category toggle rejected");
        check(f.own.mutuallyAllowed(SharedJournal.Category.MEMORY),"stale selection did not revoke");
        reject(()->call(f,"queueRecord",args("source","local-1","id",ID,"category","MEMORY","proof",memoryProof,"deleted",false,
                "payload",Map.of("title","x","note","","day","","done",false,"listCategory","general"))),"stale displayed consent proof");
        check(f.own.pending().isEmpty(),"stale proof no enqueue");
        reject(()->call(f,"records",args("category","MEMORY","offset",0,"limit",100,"token","")),"page bound");
        var status=map(call(f,"connection",null));
        check(!status.toString().contains("Texto sintético")&&!status.toString().contains("Par A"),"status no payload");
        var forget=args();forget.put("epoch","341e388e-9ccf-43d6-8016-a9039c3c2787");
        reject(()->call(f,"forget",forget),"stale forget");
        f.mutually(SharedJournal.Category.NAME);
        call(f,"reserveRecord",args("source","local-2","category","NAME"));
        Object nameProof=call(f,"recordProof",args("category","NAME"));
        reject(()->call(f,"queueRecord",args("source","local-2","id",ID2,"category","NAME","proof",nameProof,"deleted",false,
                "payload",Map.of("displayName","Clara","orientation","private"))),"private profile not accepted");
        call(f,"queueRecord",args("source","local-2","id",ID2,"category","NAME","proof",nameProof,"deleted",false,"payload",Map.of("displayName","Pessoa")));
        check(f.own.pending().stream().anyMatch(r->r.category()==SharedJournal.Category.NAME&&r.fields().equals(List.of("Pessoa"))),
                "only display name");
    }
    static void answersAndDaily() throws Exception {
        Fixture f=new Fixture(); f.mutually(SharedJournal.Category.ANSWER);
        String prompt="Pergunta sintética?";
        call(f,"reserveAnswer",args("source","answer-1","authorScope","builtin","questionId","q1","prompt",prompt));
        var revealGrant=map(call(f,"answerGrant",args("authorScope","builtin","questionId","q1","prompt",prompt)));
        var expected=Map.of("localConsent",revealGrant.get("localConsent"),"peerConsent",revealGrant.get("peerConsent"),"localRevision",revealGrant.get("localRevision"),"peerRevision",revealGrant.get("peerRevision"));
        call(f,"allowAnswer",args("authorScope","builtin","questionId","q1","prompt",prompt,"enabled",true,"expected",expected));
        reject(()->call(f,"allowAnswer",args("authorScope","builtin","questionId","q1","prompt",prompt,"enabled",false,"expected",expected)),"stale reveal toggle rejected");
        reject(()->call(f,"answerProof",args("authorScope","builtin","questionId","q1","prompt",prompt)),"proof requires mutual reveal");
        reject(()->call(f,"queueAnswer",args("source","answer-1","id",ID,"proof",Map.of("localConsent",1,"peerConsent",1,"localReveal",1,"peerReveal",1),"authorScope","builtin","questionId","q1","prompt",prompt,
                "response","um texto","when","2026-12-30T01:01:00Z","deleted",false)),"no mutual reveal");
        f.peer=f.peer.allowReveal(SharedJournal.answerSubject("builtin","q1",prompt),true); f.syncControls();
        Object answerProof=call(f,"answerProof",args("authorScope","builtin","questionId","q1","prompt",prompt));
        reject(()->call(f,"queueAnswer",args("source","answer-1","id",ID,"proof",answerProof,"authorScope","builtin","questionId","q1","prompt","Pergunta editada?",
                "response","um texto","when","2026-12-30T01:01:00Z","deleted",false)),"exact displayed revision");
        call(f,"queueAnswer",args("source","answer-1","id",ID,"proof",answerProof,"authorScope","builtin","questionId","q1","prompt",prompt,
                "response","um texto","when","2026-12-30T01:01:00Z","deleted",false));
        check(f.own.pending().get(0).subject().equals(SharedJournal.answerSubject("builtin","q1",prompt)),
                "native independently derives reveal digest");
        call(f,"queueAnswer",args("source","answer-1","id",ID,"proof",answerProof,"authorScope","builtin","questionId","q1","prompt",prompt,
                "response","","when","","deleted",true));
        check(f.own.pending().get(0).deleted(),"explicit answer tombstone");

        f.mutually(SharedJournal.Category.DAILY);
        var q1=Map.of("authorScope","builtin","questionId","q1","prompt",prompt);
        var q2=Map.of("authorScope",OWN,"questionId","custom1","prompt","Outra pergunta?");
        reject(()->call(f,"dailyPool",args("pool",List.of(q1,q2))),"unpublished custom not eligible");
        f.mutually(SharedJournal.Category.QUESTION);
        f.own=f.own.queue(ID2,SharedJournal.Category.QUESTION,"",false,List.of("custom1","Outra pergunta?"));
        check(((List<?>)call(f,"questionCatalog",args())).isEmpty(),"own pending custom not projected");
        var customFrame=f.own.pending().stream().filter(r->r.id().equals(ID2)).findFirst().orElseThrow();
        var customAccepted=f.peer.accept(customFrame);f.peer=customAccepted.next();f.own=f.own.accept(customAccepted.receipt());
        check(((List<?>)call(f,"questionCatalog",args())).equals(List.of(q2)),"acknowledged custom catalog");
        var p=map(call(f,"dailyPool",args("pool",List.of(q1,q2))));
        var reversed=map(call(f,"dailyPool",args("pool",List.of(q2,q1))));
        check(p.equals(reversed),"canonical stable digest independent of order");
        var edited=map(call(f,"dailyPool",args("pool",List.of(Map.of("authorScope","builtin","questionId","q1",
                "prompt","Pergunta editada?"),q2))));
        check(!p.get("digest").equals(edited.get("digest")),"exact prompt pool digest");
        reject(()->call(f,"dailyPool",args("pool",List.of(q1,q1))),"duplicate ID");
        reject(()->call(f,"dailyPool",args("pool",List.of(Map.of("authorScope","f".repeat(64),"questionId","id",
                "prompt","unpaired custom")))),"unpaired custom author");
        reject(()->call(f,"assignDaily",args("day","2026-12-30","poolDigest",edited.get("digest"),
                "pool",List.of(q1,q2))),"wrong catalog digest");
        reject(()->call(f,"assignDaily",args("day","2026-12-30","questionId","builtin:missing","poolDigest",p.get("digest"),
                "pool",List.of(q1,q2))),"caller cannot pick an arbitrary ID");
        var daily=map(call(f,"assignDaily",args("day","2026-12-30","poolDigest",p.get("digest"),
                "pool",List.of(q2,q1))));
        check(f.own.pending().stream().anyMatch(r->r.category()==SharedJournal.Category.DAILY
                &&r.fields().get(0).equals("builtin:q1")&&r.fields().get(1).equals(p.get("digest"))),"one authoritative daily assignment");
        var again=map(call(f,"assignDaily",args("day","2026-12-30","poolDigest",p.get("digest"),
                "pool",List.of(q2,q1))));
        check(again.equals(daily),"no reroll");
    }
    static void waitingPolicyRoute()throws Exception {
        var f=new Fixture();
        var c=SharedJournal.Category.ANSWER;
        var off=map(call(f,"autoAnswerState",args()));
        check(off.equals(Map.of("allowed",false,"revision",0L,"localConsent",0L,"peerConsent",0L,"waiting",0)),
                "automatic answer preference defaults private");
        reject(()->call(f,"selectAutoAnswers",args("expectedAllowed",false,"expectedRevision",0,
                "localConsent",0,"peerConsent",0,"enabled",true)),"mutual category required");
        f.mutually(c);
        var grant=map(call(f,"autoAnswerState",args()));
        call(f,"selectAutoAnswers",args("expectedAllowed",false,"expectedRevision",grant.get("revision"),
                "localConsent",grant.get("localConsent"),"peerConsent",grant.get("peerConsent"),"enabled",true));
        var enabled=map(call(f,"autoAnswerState",args()));
        check(Boolean.TRUE.equals(enabled.get("allowed")),"explicit policy route enabled");
        reject(()->call(f,"selectAutoAnswers",args("expectedAllowed",false,"expectedRevision",grant.get("revision"),
                "localConsent",grant.get("localConsent"),"peerConsent",grant.get("peerConsent"),"enabled",false)),"stale policy route CAS");
        String prompt="Pergunta nova do fixture?",source="answer:local-1";
        var q=Map.of("authorScope","builtin","questionId","waiting-route","prompt",prompt);
        var qArgs=args("source",source,"authorScope","builtin","questionId","waiting-route","prompt",prompt);
        var eligible=map(call(f,"newAnswerEligible",qArgs));
        check(Boolean.TRUE.equals(eligible.get("eligible"))&&eligible.get("binding").equals(""),
                "typed eligibility with exact initial reveal proof");
        var item=Map.ofEntries(Map.entry("kind","WAIT_CREATE"),Map.entry("category","ANSWER"),Map.entry("source",source),Map.entry("question",q),
                Map.entry("payload",Map.of("prompt",prompt,"response","Resposta local","when","2026-12-30T00:00:00Z")),
                Map.entry("proof",Map.of("localConsent",enabled.get("localConsent"),"peerConsent",enabled.get("peerConsent"),
                        "localReveal",0,"peerReveal",0)),Map.entry("waitingPolicy",enabled.get("revision")),
                Map.entry("waitingBinding",eligible.get("binding")),Map.entry("waitingLocalReveal",eligible.get("localReveal")),
                Map.entry("waitingPeerReveal",eligible.get("peerReveal")));
        call(f,"saveAutomatic",args("own",OWN,"batchId",UUID.randomUUID().toString(),"expected","{}","personal","{}","changes",List.of(item)));
        check(f.own.waitingAnswerCount()==1&&f.own.pending().isEmpty(),"typed automatic waiting payload not queued");
        var waiting=map(call(f,"waitingAnswerSource",qArgs));
        check(Boolean.TRUE.equals(waiting.get("waiting"))&&LanState.validId((String)waiting.get("binding"))&&
                waiting.get("localReveal").equals(1L)&&waiting.get("peerReveal").equals(0L),
                "source-specific waiting query captures reservation and reveal watermark");
        Map<String,Object> missing=new HashMap<>(item);missing.remove("waitingPolicy");
        reject(()->call(f,"saveAutomatic",args("own",OWN,"batchId",UUID.randomUUID().toString(),"expected","{}","personal","{}","changes",List.of(missing))),"exact waiting policy field required");
        reject(()->SharedBridge.dispatch(false,"selectAutoAnswers",args("expectedAllowed",true,"expectedRevision",enabled.get("revision"),
                "localConsent",enabled.get("localConsent"),"peerConsent",enabled.get("peerConsent"),"enabled",false),f),"gate denies policy route");
        call(f,"selectAutoAnswers",args("expectedAllowed",true,"expectedRevision",enabled.get("revision"),
                "localConsent",enabled.get("localConsent"),"peerConsent",enabled.get("peerConsent"),"enabled",false));
        check(f.own.waitingAnswerCount()==0&&!f.own.autoAnswerPolicy().allowed(),"typed pause retires wait");
        check(Boolean.FALSE.equals(map(call(f,"waitingAnswerSource",qArgs)).get("waiting")),"paused query contains no waiting payload");
    }
    static void profileSeedRoute()throws Exception {
        var f=new Fixture();
        var name=SharedJournal.Category.NAME;var dates=SharedJournal.Category.DATES;
        f.mutually(name);f.mutually(dates);
        var status=map(call(f,"profileSeedStatus",args()));
        check(Boolean.FALSE.equals(map(status.get("NAME")).get("seeded"))&&
                Boolean.FALSE.equals(map(status.get("DATES")).get("seeded")),"initial grant has no singleton seed");
        var proof=Map.of("localConsent",1,"peerConsent",1,"localReveal",0,"peerReveal",0);
        var nameItem=Map.of("payload",Map.of("displayName","Pessoa"),"proof",proof);
        var datesItem=Map.of("payload",Map.of("mode","marriage","start","2020-01-01","wedding","2022-03-04"),"proof",proof);
        var both=Map.of("NAME",nameItem,"DATES",datesItem);
        reject(()->call(f,"seedCurrentProfile",args("selection",Map.of("NAME",Map.of("payload",Map.of("displayName","Pessoa","pronouns","privado"),"proof",proof)))),"extra private profile field denied");
        reject(()->call(f,"seedCurrentProfile",args("selection",Map.of("CALENDAR",Map.of("payload",Map.of("day","2026-12-30","title","Histórico","note","privado"),"proof",proof)))),"history category denied");
        reject(()->call(f,"seedCurrentProfile",args("selection",Map.of("NAME",Map.of("payload",Map.of("displayName","Nome alterado"),"proof",proof)))),"snapshot mismatch refused");
        var wrong=args("selection",both);wrong.put("peer","f".repeat(64));
        reject(()->call(f,"seedCurrentProfile",wrong),"wrong peer scope");
        reject(()->SharedBridge.dispatch(false,"seedCurrentProfile",args("selection",both),f),"native gate");
        check(f.own.pending().isEmpty(),"refused seed leaves no profile records");
        call(f,"seedCurrentProfile",args("selection",both));
        var done=map(call(f,"profileSeedStatus",args()));
        check(Boolean.TRUE.equals(map(done.get("NAME")).get("seeded"))&&
                Boolean.TRUE.equals(map(done.get("DATES")).get("seeded"))&&f.own.pending().size()==2,
                "exact typed whole seed and status");
        call(f,"seedCurrentProfile",args("selection",both));
        check(f.own.pending().size()==2,"typed retry idempotent");
        f.own=f.own.allow(name,false).allow(name,true);
        reject(()->call(f,"seedCurrentProfile",args("selection",both)),"old category proof refused");
        var after=map(call(f,"profileSeedStatus",args()));
        check(Boolean.FALSE.equals(map(after.get("NAME")).get("seeded"))&&
                Boolean.TRUE.equals(map(after.get("DATES")).get("seeded")),"revoked singleton status isolated");
    }
    static void isolatedBuildProtocolGate() {
        check(!SharedBridge.ENABLED,"pure/default capability gate stays off");
        check(SharedBridge.protocolAllowed(false,LanPairing.Protocol.LEGACY),"ordinary build legacy protocol preserved");
        check(!SharedBridge.protocolAllowed(false,LanPairing.Protocol.SHARED),"ordinary build cannot pair shared");
        check(SharedBridge.protocolAllowed(true,LanPairing.Protocol.SHARED),"isolated build shared protocol only");
        check(!SharedBridge.protocolAllowed(true,LanPairing.Protocol.LEGACY),"isolated build cannot downgrade");
        for(String method:List.of("status","invite","connect","confirm","cancel","shareMood","forget")) {
            check(SharedBridge.legacyMethodAllowed(false,method),"ordinary build legacy channel preserved");
            check(!SharedBridge.legacyMethodAllowed(true,method),"isolated build legacy writer/read denied");
        }
        for(String method:List.of("requestCamera","takeScan"))
            check(SharedBridge.legacyMethodAllowed(true,method),"isolated build camera-only legacy bridge");
    }
    public static void main(String[] args) throws Exception {
        gate();recordsAndScope();answersAndDaily();waitingPolicyRoute();profileSeedRoute();isolatedBuildProtocolGate();
        System.out.println("Typed shared bridge synthetic checks: "+checks+" passed");
    }
}
