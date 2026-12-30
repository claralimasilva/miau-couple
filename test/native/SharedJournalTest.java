package br.com.miauapps.miau_couple;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import static br.com.miauapps.miau_couple.SharedJournal.Category;

final class SharedJournalTest {
    static final String EPOCH = "24b85e5d-52bb-420a-9d1d-f7fdec3d53ad";
    static final String OTHER_EPOCH = "fc64bde4-22ff-45bb-b86c-383ffc0d94d6";
    static final String A = "1".repeat(64), B = "2".repeat(64), OTHER = "3".repeat(64);
    static final String QUESTION = "builtin:daily-001";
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
            case ANSWER -> List.of("Pergunta 🎀","Resposta\nexata ç","2026-12-30T01:03:00Z");
            case MEMORY,PLAN,LIST,GIFT -> List.of("Lembrança","Nota\n🐈","2026-12-30","0","general");
            case DATES -> List.of("marriage","2020-01-01","2024-02-29");
            case NAME -> List.of("Pessoa A");
            case DAILY -> List.of("builtin:daily-001","f".repeat(64));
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
    public static void main(String[] args) throws Exception {
        resources(); replayAndLoss(); revocation(); limits();
        System.out.println("SharedJournal v2 synthetic checks: "+checks+" passed");
    }
}
