package br.com.miauapps.miau_couple;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import static br.com.miauapps.miau_couple.SharedJournal.Category;

final class SharedJournalTest {
    static final String EPOCH = "24b85e5d-52bb-420a-9d1d-f7fdec3d53ad";
    static final String OTHER_EPOCH = "fc64bde4-22ff-45bb-b86c-383ffc0d94d6";
    static final String A = "1".repeat(64), B = "2".repeat(64), OTHER = "3".repeat(64);
    static final String PROMPT = "Pergunta 🎀";
    static final String QUESTION = SharedJournal.answerSubject("builtin", "daily-001", PROMPT);
    static int checks;
    private static void check(boolean value, String name) {
        if (!value) throw new AssertionError(name);
        checks++;
    }
    private interface Throwing { void run() throws Exception; }
    private static void reject(Throwing test, String name) {
        try { test.run(); }
        catch (IllegalArgumentException | IOException expected) { checks++; return; }
        catch (Exception unexpected) { throw new AssertionError(name, unexpected); }
        throw new AssertionError("Accepted invalid: " + name);
    }
    private static String id(int n) {
        return String.format(Locale.ROOT, "00000000-0000-4000-8000-%012x", n);
    }
    private record Pair(SharedJournal a, SharedJournal b) {}
    private static Pair fresh() {
        return new Pair(new SharedJournal(EPOCH, A, B),new SharedJournal(EPOCH,B,A));
    }
    private static Pair controls(Pair p) throws Exception {
        SharedJournal a=p.a(),b=p.b();
        for(var c : p.a().consentFrames())
            b=b.accept((SharedJournal.Consent) SharedJournal.decodeMessage(SharedJournal.encodeMessage(c)));
        for(var c : p.b().consentFrames())
            a=a.accept((SharedJournal.Consent) SharedJournal.decodeMessage(SharedJournal.encodeMessage(c)));
        return new Pair(a,b);
    }
    private static Pair grant(Pair p, Category category) throws Exception {
        return controls(new Pair(p.a().allow(category,true),p.b().allow(category,true)));
    }
    private static Pair reveal(Pair p, String q) throws Exception {
        SharedJournal a=p.a().allowReveal(q,true),b=p.b().allowReveal(q,true);
        for(var c : a.revealFrames())
            b=b.accept((SharedJournal.Reveal) SharedJournal.decodeMessage(SharedJournal.encodeMessage(c)));
        for(var c : b.revealFrames())
            a=a.accept((SharedJournal.Reveal) SharedJournal.decodeMessage(SharedJournal.encodeMessage(c)));
        return new Pair(a,b);
    }
    private static SharedJournal persisted(SharedJournal j) throws Exception {
        return SharedJournal.decode(j.encode(),j.epoch(),j.own(),j.peer());
    }
    private static Pair deliver(Pair p, int i) throws Exception {
        SharedJournal.Change c=p.a().pending().get(i);
        var b=p.b().accept((SharedJournal.Change) SharedJournal.decodeMessage(SharedJournal.encodeMessage(c)));
        // Simulated commit BEFORE transmitting receipt; repeated old state tests lost ACK below.
        SharedJournal durable=persisted(b.next());
        var receipt=(SharedJournal.Receipt) SharedJournal.decodeMessage(
                SharedJournal.encodeMessage(b.receipt()));
        return new Pair(persisted(p.a().accept(receipt)),durable);
    }
    private static List<String> sample(Category c) {
        return switch(c) {
            case MOOD -> List.of("2026-12-30","love");
            case CALENDAR -> List.of("2026-12-30","Encontro","Local sintético");
            case INTIMACY -> List.of("2026-12-30");
            case ANSWER -> List.of(PROMPT,"Resposta\nexata ç","2026-12-30T01:03:00Z");
            case MEMORY,PLAN,LIST,GIFT -> List.of("Lembrança","Nota\n🐈","2026-12-30","0","general");
            case DATES -> List.of("marriage","2020-01-01","2024-02-29");
            case NAME -> List.of("Pessoa A");
            case DAILY -> List.of("builtin:daily-001","f".repeat(64));
            case QUESTION -> List.of("custom-1","Pergunta personalizada");
        };
    }
    private static String subject(Category c) {
        return c==Category.ANSWER?QUESTION:c==Category.DAILY?"2026-12-30":"";
    }
    private static void resources() throws Exception {
        Pair p=fresh();
        for(Category c:Category.values()) {
            final int k=c.ordinal()+1;
            String recordId=c==Category.DAILY?SharedJournal.dailyId(EPOCH,subject(c)):id(k);
            Pair denied=p;
            reject(()->denied.a().queue(recordId,c,subject(c),false,sample(c)),"default denied "+c);
            p=grant(p,c);
            if(c==Category.ANSWER) {
                Pair noReveal=p;
                reject(()->noReveal.a().queue(recordId,c,QUESTION,false,sample(c)),"category not reveal");
                p=reveal(p,QUESTION);
            }
            p=new Pair(p.a().queue(recordId,c,subject(c),false,sample(c)),p.b());
            check(p.a().pending().size()==1,"pending "+c);
            check(p.b().peerProjection().size()==k-1,"no pre-delivery projection "+c);
            p=deliver(p,0);
            check(p.a().pending().isEmpty(),"acked "+c);
            final Category category=c;
            check(p.b().peerProjection().stream().anyMatch(x->x.category()==category
                    && x.fields().equals(sample(category))),"exact payload "+c);
        }
        check(p.b().peerProjection().size()==Category.values().length,"all categories");
        check(p.a().peerProjection().isEmpty(),"no own projection");
        Pair all=p;
        reject(()->all.b().queue(SharedJournal.dailyId(EPOCH,"2026-12-31"),Category.DAILY,
                "2026-12-31", false,sample(Category.DAILY)),"daily only coordinator");
        reject(()->all.a().queue(SharedJournal.dailyId(EPOCH,"2026-12-30"),Category.DAILY,
                "2026-12-30", false,List.of("other","f".repeat(64))),"no daily reroll");
        // Same local identifier on both devices is not a collision. Author maps are separate.
        p=new Pair(p.a(),p.b().queue(id(2),Category.CALENDAR,"",false,List.of("2026-12-30","Pessoa B","")));
        Pair inbound=deliver(new Pair(p.b(),p.a()),0);
        check(inbound.b().peerProjection().get(0).sender().equals(B),"owner scope");
        check(inbound.a().peerProjection().size()==Category.values().length,"previous other author retained");
    }
    private static void replayAndLoss() throws Exception {
        Pair p=grant(fresh(),Category.MEMORY);
        SharedJournal a=p.a().queue(id(101),Category.MEMORY,"",false,sample(Category.MEMORY));
        SharedJournal.Change first=a.pending().get(0);
        // Failed durable write: no receipt emitted; both last committed states unchanged.
        var attempted=p.b().accept(first);
        check(p.b().peerProjection().isEmpty(),"old state unchanged before commit");
        check(attempted.next().peerProjection().size()==1,"candidate only");
        SharedJournal b=persisted(attempted.next()); // committed, receipt lost
        a=persisted(a);
        var duplicate=b.accept(first); // replay after reconnect
        check(duplicate.next()==b,"exact replay no duplicate");
        a=a.accept(duplicate.receipt());
        check(a.pending().isEmpty(),"replayed acknowledged");
        a=a.queue(id(101),Category.MEMORY,"",false,List.of("Editado","", "2026-12-31","0","general"));
        SharedJournal.Change changed=a.pending().get(0);
        var newApplied=b.accept(changed);
        b=persisted(newApplied.next());
        check(b.peerProjection().get(0).revision()==2,"newer revision");
        check(b.accept(first).next()==b,"old event cannot regress");
        SharedJournal.Change bad=new SharedJournal.Change(EPOCH,A,changed.id(),changed.category(),
                changed.revision(),changed.subject(),false,sample(Category.MEMORY),changed.fence());
        SharedJournal checked=b;
        reject(()->checked.accept(bad),"conflicting duplicate");
        a=a.accept(newApplied.receipt());
        a=a.queue(id(101),Category.MEMORY,"",true,List.of());
        var removed=b.accept(a.pending().get(0));
        b=persisted(removed.next());
        check(b.peerProjection().isEmpty(),"tombstone hides deleted");
        check(b.accept(first).next()==b,"tombstone blocks old replay");
        SharedJournal again=b;
        reject(()->again.accept(new SharedJournal.Change(OTHER_EPOCH,A,id(101),Category.MEMORY,
                9,"",false,sample(Category.MEMORY),changed.fence())),"wrong epoch");
        reject(()->again.accept(new SharedJournal.Change(EPOCH,OTHER,id(101),Category.MEMORY,
                9,"",false,sample(Category.MEMORY),changed.fence())),"wrong partner");
        SharedJournal beforeAck=a;
        reject(()->beforeAck.accept(new SharedJournal.Receipt(EPOCH,B,id(101),Category.MEMORY,
                9,"",changed.fence().reversed())),"future ACK");
    }
    private static void revocation() throws Exception {
        Pair p=grant(fresh(),Category.ANSWER);
        p=reveal(p,QUESTION);
        SharedJournal a=p.a().queue(id(203),Category.ANSWER,QUESTION,false,sample(Category.ANSWER));
        SharedJournal.Change first=a.pending().get(0);
        SharedJournal b=persisted(p.b().accept(first).next());
        check(b.peerProjection().size()==1,"answer after explicit reveal");
        SharedJournal restricted=b.allowReveal(QUESTION,false);
        check(restricted.peerProjection().isEmpty(),"reveal revoke hides peer text");
        check(!new String(restricted.encode(),StandardCharsets.UTF_8).contains("Resposta"),
                "reveal revoke clears peer bytes");
        reject(()->restricted.accept(first),"revoked reveal rejects cached frame");
        for(var c:restricted.revealFrames()) a=a.accept(c);
        check(a.pending().isEmpty(),"remote revoke clears outgoing queue");
        SharedJournal noReveal=a;
        reject(()->noReveal.queue(id(203),Category.ANSWER,QUESTION,false,sample(Category.ANSWER)),
                "sender cannot requeue while remote revoked");
        Pair enabled=reveal(new Pair(a,restricted),QUESTION);
        reject(()->enabled.b().accept(first),"regrant does not resurrect old frame");
        check(enabled.a().pending().isEmpty(),"regrant needs explicit share");
        a=enabled.a().queue(id(203),Category.ANSWER,QUESTION,false,sample(Category.ANSWER));
        check(a.pending().get(0).revision()==2,"watermark persists");
        b=enabled.b();
        SharedJournal veto=b.allow(Category.ANSWER,false);
        check(veto.peerProjection().isEmpty(),"category revocation");
        SharedJournal.Change newFrame=a.pending().get(0);
        reject(()->veto.accept(newFrame),"category revoked rejects delayed");
        Pair regranted=grant(new Pair(a,veto),Category.ANSWER);
        reject(()->regranted.b().accept(newFrame),"old consent generation rejected");
        check(regranted.a().pending().isEmpty(),"no automatic replay after missed revoke");
        var stale=new SharedJournal.Consent(EPOCH,A,Category.ANSWER,new SharedJournal.Version(0,false));
        check(regranted.b().accept(stale)==regranted.b(),"stale consent no change");
        var conflict=new SharedJournal.Consent(EPOCH,A,Category.ANSWER,
                new SharedJournal.Version(regranted.b().remoteConsent(Category.ANSWER).number(),false));
        reject(()->regranted.b().accept(conflict),"conflicting consent same revision");
    }
    private static void limits() throws Exception {
        Pair p=grant(fresh(),Category.NAME);
        reject(()->p.a().queue(id(301),Category.NAME,"",false,List.of("nome","orientation")),"only display name");
        reject(()->p.a().queue(id(301),Category.NAME,"",false,List.of("x".repeat(321))),"text limit");
        reject(()->p.a().queue(id(301),Category.NAME,"",false,List.of("bad\nname")),"control in name");
        reject(()->p.a().queue(id(301),Category.NAME,"",false,List.of("\ud800")),"unpaired surrogate");
        reject(()->p.a().queue(id(301),Category.NAME,"",false,List.of()),"field count");
        var a=p.a().queue(id(301),Category.NAME,"",false,List.of("Nome reservado"));
        byte[] frame=SharedJournal.encodeMessage(a.pending().get(0));
        byte[] extra=Arrays.copyOf(frame,frame.length+1);
        reject(()->SharedJournal.decodeMessage(extra),"trailing message bytes");
        reject(()->SharedJournal.decodeMessage(Arrays.copyOf(frame,frame.length-1)),"truncation");
        reject(()->SharedJournal.decodeMessage(new byte[SharedJournal.MAX_FRAME_BYTES+1]),"oversize frame");
        var out=new ByteArrayOutputStream();
        new DataOutputStream(out).writeInt(Integer.MAX_VALUE);
        reject(()->SharedJournal.readMessage(new DataInputStream(new ByteArrayInputStream(out.toByteArray()))),"claimed length");
        out.reset();
        SharedJournal.writeMessage(new DataOutputStream(out),a.pending().get(0));
        check(SharedJournal.readMessage(new DataInputStream(new ByteArrayInputStream(out.toByteArray())))
                .equals(a.pending().get(0)),"framing");
        byte[] state=a.encode();
        reject(()->SharedJournal.decode(state,OTHER_EPOCH,A,B),"stale persisted epoch");
        reject(()->SharedJournal.decode(state,EPOCH,A,OTHER),"different persisted partner");
        reject(()->SharedJournal.decode(Arrays.copyOf(state,state.length-1),EPOCH,A,B),"truncated persistence");
        reject(()->SharedJournal.decode(new byte[SharedJournal.MAX_STATE_BYTES+1],EPOCH,A,B),"oversize state");
        check(Arrays.equals(state,persisted(a).encode()),"durable exact codec");
        var dates=grant(fresh(),Category.DATES);
        reject(()->dates.a().queue(id(303),Category.DATES,"",false,List.of("marriage","2026-01-01","2024-01-01")),"chronological dates");
        reject(()->dates.a().queue(id(303),Category.DATES,"",false,List.of("marriage","2026-02-30","")),"calendar validation");
        // No generic whole-vault fields. UTF-8 and category-specific schema are enforced.
        Pair memories=grant(fresh(),Category.MEMORY);
        reject(()->memories.a().queue(id(304),Category.MEMORY,"",false,
                List.of("title","note","","0","general","private profile")),"extra fields");
    }
    private static Pair answerGrants(Pair p, String localQuestion, String remoteQuestion) throws Exception {
        SharedJournal a=p.a().allowReveal(localQuestion,true), b=p.b().allowReveal(remoteQuestion,true);
        for(var c:a.revealFrames()) b=b.accept(c);
        for(var c:b.revealFrames()) a=a.accept(c);
        return new Pair(a,b);
    }
    private static void immutableAnswerConsent() throws Exception {
        Pair both=grant(fresh(),Category.ANSWER);
        String modified=SharedJournal.answerSubject("builtin","daily-001","Outra pergunta");
        check(!QUESTION.equals(modified),"edited exact prompt distinct consent");
        Pair divergent=answerGrants(both,QUESTION,modified);
        reject(()->divergent.a().queue(id(401),Category.ANSWER,QUESTION,false,sample(Category.ANSWER)),
                "other prompt version not granted");
        reject(()->divergent.b().queue(id(402),Category.ANSWER,modified,false,
                List.of("Outra pergunta","resposta","2026-12-30T01:00:00Z")),
                "other direction cannot reveal divergent same ID");
        Pair agreed=reveal(both,QUESTION);
        reject(()->agreed.a().queue(id(403),Category.ANSWER,QUESTION,false,
                List.of("Outra pergunta","resposta","2026-12-30T01:00:00Z")),
                "queue rejects prompt mismatch even with consent");
        var a=agreed.a().queue(id(404),Category.ANSWER,QUESTION,false,sample(Category.ANSWER));
        SharedJournal.Change good=a.pending().get(0);
        reject(()->new SharedJournal.Change(EPOCH,A,good.id(),Category.ANSWER,
                good.revision(),QUESTION,false,List.of("Outra pergunta","resposta","2026-12-30T01:00:00Z"),
                good.fence()),"wire constructor rejects mismatched prompt");
        // Tampering one byte of the exact prompt still invalidates the decoded message.
        byte[] bytes=SharedJournal.encodeMessage(good);
        byte[] tampered=replaceAscii(bytes,"Pergunta","Perguntx");
        reject(()->SharedJournal.decodeMessage(tampered),"codec rejects modified prompt bytes");
        var applied=agreed.b().accept(good);
        var wrongReceipt=new SharedJournal.Receipt(EPOCH,B,good.id(),Category.ANSWER,
                good.revision(),modified,good.fence().reversed());
        reject(()->a.accept(wrongReceipt),"ack bound to exact question digest");
        check(applied.next().peerProjection().get(0).subject().equals(QUESTION),"received version exact");
        String custom=SharedJournal.answerSubject(A,"custom-1","Versão original");
        String edited=SharedJournal.answerSubject(A,"custom-1","Versão editada");
        String otherAuthor=SharedJournal.answerSubject(B,"custom-1","Versão original");
        check(!custom.equals(edited) && !custom.equals(otherAuthor),"author and version scoped");
        Pair catalog=grant(both,Category.QUESTION);
        catalog=deliver(new Pair(catalog.a().queue(id(404),Category.QUESTION,"",false,List.of("custom-1","Versão original")),catalog.b()),0);
        Pair customBoth=reveal(catalog,custom);
        reject(()->customBoth.a().queue(id(405),Category.ANSWER,edited,false,
                List.of("Versão editada","resposta","2026-12-30T01:00:00Z")),"edited custom not auto-granted");
        reject(()->customBoth.b().queue(id(406),Category.ANSWER,otherAuthor,false,
                List.of("Versão original","resposta","2026-12-30T01:00:00Z")),"same local ID other owner not granted");
        String outsider=SharedJournal.answerSubject(OTHER,"custom-1","Versão original");
        reject(()->both.a().allowReveal(outsider,true),"unpaired author not allowed");
        Pair updated=deliver(new Pair(customBoth.a().queue(id(404),Category.QUESTION,"",false,List.of("custom-1","Versão editada")),customBoth.b()),0);
        Pair explicitNew=reveal(updated,edited);
        var editedEntry=explicitNew.a().queue(id(407),Category.ANSWER,edited,false,
                List.of("Versão editada","resposta","2026-12-30T01:00:00Z"));
        check(explicitNew.b().accept(editedEntry.pending().get(0)).next().peerProjection().stream().anyMatch(r->r.category()==Category.ANSWER&&r.subject().equals(edited)),
                "new explicit bilateral grant permitted");
    }
    private static byte[] replaceAscii(byte[] original, String from, String to) {
        byte[] f=from.getBytes(StandardCharsets.US_ASCII), t=to.getBytes(StandardCharsets.US_ASCII);
        if(f.length!=t.length) throw new AssertionError("fixture replacement length");
        byte[] b=original.clone();
        int count=0;
        for(int i=0;i<=b.length-f.length;i++) {
            if(Arrays.equals(b,i,i+f.length,f,0,f.length)) {
                System.arraycopy(t,0,b,i,t.length); i+=f.length-1; count++;
            }
        }
        if(count==0) throw new AssertionError("fixture field not found");
        return b;
    }
    private static byte[] swapFingerprints(byte[] state) {
        // Synthetic serialized corruption; there is no real user vault or secret.
        String temporary="4".repeat(64);
        return replaceAscii(replaceAscii(replaceAscii(state,A,temporary),B,A),temporary,B);
    }
    private static void persistedDailyAuthority() throws Exception {
        Pair p=grant(fresh(),Category.DAILY);
        String day="2026-12-30", rid=SharedJournal.dailyId(EPOCH,day);
        SharedJournal a=p.a().queue(rid,Category.DAILY,day,false,sample(Category.DAILY));
        var b=p.b().accept(a.pending().get(0)).next();
        check(persisted(a).pending().size()==1 && persisted(b).peerProjection().size()==1,
                "valid live daily state round trips");
        reject(()->SharedJournal.decode(swapFingerprints(a.encode()),EPOCH,B,A),
                "live outbound wrong coordinator fails readSlots");
        reject(()->SharedJournal.decode(swapFingerprints(b.encode()),EPOCH,A,B),
                "live inbound wrong coordinator fails readSlots");
        SharedJournal retiredA=a.allow(Category.DAILY,false);
        SharedJournal retiredB=b.allow(Category.DAILY,false);
        check(persisted(retiredA).pending().isEmpty() && persisted(retiredB).peerProjection().isEmpty(),
                "valid retired watermark round trips");
        reject(()->SharedJournal.decode(swapFingerprints(retiredA.encode()),EPOCH,B,A),
                "retired outbound wrong coordinator rejected");
        reject(()->SharedJournal.decode(swapFingerprints(retiredB.encode()),EPOCH,A,B),
                "retired inbound wrong coordinator rejected");
        String wrongId=id(999);
        reject(()->SharedJournal.decode(replaceAscii(retiredA.encode(),rid,wrongId),EPOCH,A,B),
                "retired daily wrong canonical ID rejected");
        // Retired state contains the record revision immediately after encoded date
        // subject; corrupt its long value from 1 to 2 with valid remaining lengths.
        byte[] malformed=retiredA.encode().clone();
        byte[] marker=day.getBytes(StandardCharsets.US_ASCII);
        int offset=-1;
        for(int i=0;i<=malformed.length-marker.length;i++)
            if(Arrays.equals(malformed,i,i+marker.length,marker,0,marker.length))
                offset=i+marker.length;
        check(offset>=0 && java.nio.ByteBuffer.wrap(malformed,offset,8).getLong()==1,
                "fixture located retired revision");
        java.nio.ByteBuffer.wrap(malformed,offset,8).putLong(2L);
        reject(()->SharedJournal.decode(malformed,EPOCH,A,B),"retired daily wrong revision rejected");
    }
    public static void main(String[] args) throws Exception {
        var pair=grant(fresh(),Category.MEMORY);
        var binding=pair.a().reserveSource(Category.MEMORY,"entry:local-1","");
        var source=binding.binding().id();
        var written=binding.next().shareSource(source,Category.MEMORY,"entry:local-1","",
            sample(Category.MEMORY),pair.a().currentProof(Category.MEMORY,""));
        var sentMemory=deliver(new Pair(written,pair.b()),0);
        var comment=sentMemory.b().queue(id(980),Category.MEMORY,"",false,
            List.of("Duo/Reaction/1/"+source,"Adorei!","","0","general"));
        var author=deliver(new Pair(comment,sentMemory.a()),0).b();
        var feedback=author.peerProjection().get(0);
        check(author.displaySubject(feedback).equals("entry:local-1"),"memory reply maps to original");
        check(feedback.subject().isEmpty(),"no local id in transport");
        check(author.allow(Category.MEMORY,false).displaySubject(feedback).isEmpty(),"revocation hides reply");
        var defaults=fresh().a().pairingDefaults();
        for(var category:Category.values()){
            check(defaults.localConsent(category).allowed(),"all confirmed categories active "+category);
            check(!defaults.mutuallyAllowed(category),"one phone is not mutual consent");
        }
        var both=controls(new Pair(defaults,fresh().b().pairingDefaults()));
        for(var category:Category.values())check(both.a().mutuallyAllowed(category),"mutual "+category);
        var automatic=both.a().automaticAnswersOnFirstGrant();
        check(automatic.autoAnswerPolicy().allowed(),"auto reveal for new answers");
        var disabled=automatic.selectAutoAnswers(automatic.autoAnswerPolicy(),1,1,false)
            .allow(Category.INTIMACY,false).pairingDefaults();
        check(!disabled.localConsent(Category.INTIMACY).allowed(),"repeat QR preserves revocation");
        check(!disabled.autoAnswerPolicy().allowed(),"repeat QR preserves manual reveal");
        check(automatic.pending().isEmpty(),"defaults do not enqueue personal history");
        resources(); replayAndLoss(); revocation(); limits(); immutableAnswerConsent(); persistedDailyAuthority();
        System.out.println("SharedJournal v2 synthetic checks: "+checks+" passed");
    }
}
