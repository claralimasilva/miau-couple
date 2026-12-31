package br.com.miauapps.miau_couple;

import java.util.*;

final class SharedQuestionCatalogTest {
    static final String EPOCH="141e388e-9ccf-43d6-8016-a9039c3c2787",A="1".repeat(64),B="2".repeat(64);
    static int checks;
    static void check(boolean ok,String why){if(!ok)throw new AssertionError(why);checks++;}
    interface Attempt{void run()throws Exception;}
    static void reject(Attempt a,String why){try{a.run();}catch(Exception expected){checks++;return;}throw new AssertionError(why);}
    static String id(){return UUID.randomUUID().toString();}
    static final class Pair {
        SharedJournal a=new SharedJournal(EPOCH,A,B),b=new SharedJournal(EPOCH,B,A);
        void controls(){
            for(var c:a.consentFrames())b=b.accept(c);
            for(var c:b.consentFrames())a=a.accept(c);
            for(var q:a.revealFrames())b=b.accept(q);
            for(var q:b.revealFrames())a=a.accept(q);
        }
        void grant(SharedJournal.Category category){a=a.allow(category,true);b=b.allow(category,true);controls();}
        void sendA(String record){
            var frame=a.pending().stream().filter(c->c.id().equals(record)).findFirst().orElseThrow();
            var applied=b.accept(frame);b=applied.next();a=a.accept(applied.receipt());
        }
        void sendB(String record){
            var frame=b.pending().stream().filter(c->c.id().equals(record)).findFirst().orElseThrow();
            var applied=a.accept(frame);a=applied.next();b=b.accept(applied.receipt());
        }
        void restart()throws Exception{a=SharedJournal.decode(a.encode(),EPOCH,A,B);b=SharedJournal.decode(b.encode(),EPOCH,B,A);}
    }
    public static void main(String[] args)throws Exception {
        Pair p=new Pair();var q=SharedJournal.Category.QUESTION;var answer=SharedJournal.Category.ANSWER;
        String record=id(),prompt="Pergunta personalizada?";
        String subject=SharedJournal.answerSubject(A,"local-1",prompt);
        p.grant(answer);
        reject(()->p.a.allowReveal(subject,true),"no approved catalog");
        p.grant(q);
        p.a=p.a.queue(record,q,"",false,List.of("local-1",prompt));
        check(p.a.questionCatalog().isEmpty(),"pending own custom not eligible");
        reject(()->p.a.allowReveal(subject,true),"unacknowledged local item");
        p.sendA(record);p.restart();
        check(p.a.knownCustomQuestion(A,"local-1",prompt)&&p.b.knownCustomQuestion(A,"local-1",prompt),"both exact custom catalog");
        check(!p.b.knownCustomQuestion(B,"local-1",prompt),"author distinguished");
        String other=id();p.b=p.b.queue(other,q,"",false,List.of("local-1","Outra pergunta?"));p.sendB(other);
        check(p.a.questionCatalog().size()==2&&p.b.questionCatalog().size()==2,"same IDs different authors");
        p.a=p.a.allowReveal(subject,true);p.b=p.b.allowReveal(subject,true);p.controls();
        var proof=p.b.currentProof(answer,subject);
        String response=id();p.b=p.b.queue(response,answer,subject,false,List.of(prompt,"Resposta","2026-12-30T00:00:00Z"));p.sendB(response);
        p.restart();
        check(p.a.peerProjection().stream().anyMatch(c->c.category()==answer&&c.subject().equals(subject)),"peer answer real author exact");
        p.a=p.a.queue(record,q,"",false,List.of("local-1","Editada?"));p.sendA(record);p.restart();
        check(p.a.peerProjection().stream().noneMatch(c->c.category()==answer),"old question version retires answer projection");
        reject(()->p.b.currentProof(answer,subject),"old edition cannot use old reveal");
        String newSubject=SharedJournal.answerSubject(A,"local-1","Editada?");
        reject(()->p.a.currentProof(answer,newSubject),"edited question needs independent reveal");
        p.a=p.a.allowReveal(newSubject,true);p.b=p.b.allowReveal(newSubject,true);p.controls();
        check(p.b.currentProof(answer,newSubject)!=null,"new exact mutual reveal");
        p.a=p.a.allow(q,false);p.controls();p.restart();
        check(p.a.questionCatalog().isEmpty()&&p.b.questionCatalog().isEmpty(),"revoked catalog hidden");
        reject(()->p.b.currentProof(answer,newSubject),"custom reveal retired by catalog revoke");
        p.grant(q);
        check(p.a.questionCatalog().isEmpty(),"regrant no historical catalog resurrection");
        reject(()->p.b.currentProof(answer,subject),"old grant not resurrected");
        System.out.println("Shared custom question catalog synthetic checks: "+checks+" passed");
    }
}
