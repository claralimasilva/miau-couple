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
    static SharedJournal.AutoBatch waitingBatch(SharedJournal j,SharedJournal.AutoKind kind,
            String source,String subject,List<String> fields) {
        var captured=kind==SharedJournal.AutoKind.WAIT_CREATE?j.newAnswerProof(source,subject):j.waitingProof(source,subject);
        if(captured==null)throw new IllegalArgumentException("Fixture proof unavailable");
        return new SharedJournal.AutoBatch(UUID.randomUUID().toString(),EPOCH,OWN,PEER,List.of(
            new SharedJournal.AutoChange(kind,SharedJournal.Category.ANSWER,source,subject,fields,
                new SharedJournal.Fence(j.localConsent(SharedJournal.Category.ANSWER).number(),
                    j.remoteConsent(SharedJournal.Category.ANSWER).number(),0,0),j.autoAnswerPolicy().number(),
                    captured.id(),captured.localReveal(),captured.peerReveal())));
    }
    static void waitingAtomic()throws Exception {
        var c=SharedJournal.Category.ANSWER;
        var initial=allowed(c);
        var base=initial.selectAutoAnswers(initial.autoAnswerPolicy(),1,1,true);
        String prompt="Pergunta nova?",subject=SharedJournal.answerSubject("builtin","q-new",prompt);
        String when="2026-12-30T00:00:00Z",source="answer:local-1";
        var row=new AutoSnapshot.AnswerRow("local-1","q-new",prompt,"Resposta",when,false,"","");
        var create=waitingBatch(base,SharedJournal.AutoKind.WAIT_CREATE,source,subject,List.of(prompt,"Resposta",when));
        AutoSnapshot.verifyAnswerChanges(create,List.of(),List.of(row));checks++;
        var saved=AutoSnapshot.decode(AutoSnapshot.encode(new AutoSnapshot.State("{\"answers\":[{}]}",create)));
        check(saved.pending().equals(create)&&base.pending().isEmpty(),"waiting intent codec and save-before-receipt boundary");
        var decision=AutoSnapshot.recover(base,saved.pending());
        check(!decision.discarded()&&decision.fenceSession(),"actual Android recovery helper fences local reveal mutation");
        var first=decision.next();
        check(first.waitingAnswerCount()==1&&first.pending().isEmpty(),"atomic journal waiting, no payload before peer answer");
        var recovered=reopen(first);
        check(recovered.automaticBatchApplied(create)&&recovered.applyAutomatic(create).replay(),
                "journal-before-snapshot-clear exact receipt replay");
        var replayDecision=AutoSnapshot.recover(recovered,create);
        check(replayDecision.next()==recovered&&!replayDecision.discarded()&&!replayDecision.fenceSession(),
                "actual recovery receipt check precedes changed proof");
        var updatedRow=new AutoSnapshot.AnswerRow("local-1","q-new",prompt,"Editada",when,false,"","");
        var update=waitingBatch(recovered,SharedJournal.AutoKind.WAIT_UPDATE,source,subject,List.of(prompt,"Editada",when));
        AutoSnapshot.verifyAnswerChanges(update,List.of(row),List.of(updatedRow));checks++;
        var updated=recovered.applyAutomatic(update).next();
        check(updated.waitingAnswerCount()==1&&updated.pending().isEmpty(),"editing waiting intent remains local");
        var otherReveal=new SharedJournal.Reveal(EPOCH,PEER,subject,1,1,new SharedJournal.Version(1,true));
        var promoted=reopen(updated).accept(otherReveal);
        check(promoted.waitingAnswerCount()==0&&promoted.pending().size()==1&&
                promoted.pending().get(0).fields().get(1).equals("Editada"),"only latest committed waiting payload promotes");
        check(promoted.applyAutomatic(update).replay(),"update intent replay after promotion");
        var raced=reopen(recovered).accept(otherReveal).applyAutomatic(update).next();
        check(raced.pending().size()==1&&raced.pending().get(0).fields().get(1).equals("Editada"),
                "peer reveal between update preparation and commit updates exact promoted ID");
        var delete=waitingBatch(recovered,SharedJournal.AutoKind.WAIT_DELETE,source,subject,List.of());
        AutoSnapshot.verifyAnswerChanges(delete,List.of(row),List.of());checks++;
        var deleted=recovered.applyAutomatic(delete).next().accept(otherReveal);
        check(deleted.waitingAnswerCount()==0&&deleted.pending().isEmpty(),"deleted waiting response never promotes");
        var paused=base.selectAutoAnswers(base.autoAnswerPolicy(),1,1,false);
        check(!paused.automaticProofCurrent(create.changes().get(0)),"policy fence prevents recovery across pause");
        check(AutoSnapshot.recover(paused,create).discarded()&&AutoSnapshot.recover(paused,create).next()==paused,
                "actual recovery drops stale policy without touching journal");
        reject(()->paused.applyAutomatic(create),"stale waiting create cannot apply");
        var revoked=first.selectAutoAnswers(first.autoAnswerPolicy(),1,1,false);
        check(revoked.applyAutomatic(create).replay()&&revoked.waitingAnswerCount()==0,
                "old durable receipt after revoke never resurrects");
        check(AutoSnapshot.recover(revoked,create).next()==revoked&&!AutoSnapshot.recover(revoked,create).discarded(),
                "receipt after revoke clears local intent without resurrecting data");
        var otherEpoch=new SharedJournal("341e388e-9ccf-43d6-8016-a9039c3c2787",OWN,PEER);
        check(AutoSnapshot.recover(otherEpoch,create).discarded(),"other epoch recovery cannot adopt pending private answer");
        var bad=new SharedJournal.AutoBatch(create.id(),EPOCH,OWN,PEER,List.of(
                new SharedJournal.AutoChange(SharedJournal.AutoKind.WAIT_CREATE,c,source,subject,
                        List.of(prompt,"Outra resposta",when),new SharedJournal.Fence(1,1,0,0),1,
                        create.changes().get(0).waitingBinding(),create.changes().get(0).waitingLocalReveal(),
                        create.changes().get(0).waitingPeerReveal())));
        reject(()->recovered.automaticBatchApplied(bad),"conflicting waiting receipt ID");
        reject(()->AutoSnapshot.verifyAnswerChanges(create,List.of(row),List.of(row)),
                "existing previously unrecognized source never CREATE");
        var legacy=new AutoSnapshot.AnswerRow("","q-new",prompt,"Resposta",when,false,"","");
        reject(()->AutoSnapshot.verifyAnswerChanges(create,List.of(legacy),List.of(row)),
                "legacy ID assignment is not new history");
        var peerRow=new AutoSnapshot.AnswerRow("local-1","q-new",prompt,"Resposta",when,true,
                PEER,"341e388e-9ccf-43d6-8016-a9039c3c2787");
        reject(()->AutoSnapshot.verifyAnswerChanges(create,List.of(),List.of(peerRow)),"peer old-epoch provenance invalid");
        reject(()->AutoSnapshot.verifyAnswerChanges(update,List.of(),List.of(updatedRow)),"unproven historical update");
        reject(()->AutoSnapshot.verifyAnswerChanges(delete,List.of(row),List.of(row)),"projected disappearance not local deletion");
        reject(()->AutoSnapshot.verifyAnswerChanges(create,List.of(),List.of(row,row)),"duplicate local answer identity");
        reject(()->new SharedJournal.AutoChange(SharedJournal.AutoKind.WAIT_CREATE,c,source,subject,
                List.of(prompt,"Resposta",when),new SharedJournal.Fence(1,1,1,1),1,"",0,0),"waiting payload cannot use reveal proof");
        var staleCreate=base.allowReveal(subject,true).allowReveal(subject,false).allowReveal(subject,true);
        check(AutoSnapshot.recover(staleCreate,create).discarded(),"new answer prepared before per-question revoke/regrant is stale");
        var original=update.changes().get(0).waitingBinding();
        var manuallyRegranted=recovered.allowReveal(subject,false).allowReveal(subject,true).accept(otherReveal);
        var newReservation=manuallyRegranted.reserveSource(c,source,subject);
        var newPublished=newReservation.next().shareSource(newReservation.binding().id(),c,source,subject,
                List.of(prompt,"Novo compartilhamento explícito",when),newReservation.next().currentProof(c,subject));
        check(!newReservation.binding().id().equals(original),"retired waiting source receives a new explicit network UUID");
        check(AutoSnapshot.recover(newPublished,update).discarded()&&
                AutoSnapshot.recover(newPublished,delete).discarded(),"stale wait update/delete cannot modify recreated manual source");
        check(newPublished.pending().size()==1&&newPublished.pending().get(0).fields().get(1).equals("Novo compartilhamento explícito"),
                "new explicit source untouched");
        // Adopt manual authority before first promotion, so local reveal
        // revision does NOT change when peer revokes/regrants. The first-slot
        // revision fence must still reject the stale waiting mutation.
        var manualPromotion=recovered.allowReveal(subject,true).accept(otherReveal);
        var peerRevoked=manualPromotion.accept(new SharedJournal.Reveal(EPOCH,PEER,subject,1,1,new SharedJournal.Version(2,false)));
        var peerRegranted=peerRevoked.accept(new SharedJournal.Reveal(EPOCH,PEER,subject,1,1,new SharedJournal.Version(3,true)));
        var sameBinding=peerRegranted.lookupSource(c,source,subject);
        var reshared=peerRegranted.shareSource(sameBinding.id(),c,source,subject,List.of(prompt,"Nova edição manual",when),
                peerRegranted.currentProof(c,subject));
        check(sameBinding.id().equals(original)&&reshared.pending().get(0).revision()==2&&
                reshared.currentProof(c,subject).senderReveal()==update.changes().get(0).waitingLocalReveal(),
                "same UUID and local reveal but newer manual publication");
        check(AutoSnapshot.recover(reshared,update).discarded()&&
                AutoSnapshot.recover(reshared,delete).discarded(),"old wait mutation cannot refresh a peer-regranted slot");
        var firstPromotionDeleted=recovered.accept(otherReveal).applyAutomatic(delete).next();
        check(firstPromotionDeleted.waitingAnswerCount()==0&&firstPromotionDeleted.pending().stream().noneMatch(x->!x.deleted()),
                "legitimate first promotion DELETE operates on exact reserved identity");
    }
    static void currentProfileSeed()throws Exception {
        var name=SharedJournal.Category.NAME;var dates=SharedJournal.Category.DATES;
        var base=allowed(name).allow(dates,true)
                .accept(new SharedJournal.Consent(EPOCH,PEER,dates,new SharedJournal.Version(1,true)));
        var a=new SharedJournal.ProfileSeed(name,List.of("Pessoa"),base.currentProof(name,""));
        var b=new SharedJournal.ProfileSeed(dates,List.of("marriage","2020-01-01","2022-03-04"),base.currentProof(dates,""));
        List<SharedJournal.ProfileSeed> chosen=List.of(a,b);
        var actual=new AutoSnapshot.CurrentProfile("Pessoa","marriage","2020-01-01","2022-03-04");
        check(base.pending().isEmpty()&&!base.profileSeeded(name)&&!base.profileSeeded(dates),
                "category consent alone never seeds existing profile");
        AutoSnapshot.verifyProfileSeed(chosen,actual);checks++;
        var seeded=base.seedCurrentProfile(chosen);
        check(seeded.pending().size()==2&&seeded.profileSeeded(name)&&seeded.profileSeeded(dates),
                "single explicit whole current profile seed");
        var nameBinding=seeded.lookupSource(name,"display-name","");
        var datesBinding=seeded.lookupSource(dates,"relationship","");
        check(nameBinding!=null&&datesBinding!=null&&!nameBinding.id().equals(datesBinding.id()),
                "fixed distinct singleton identities");
        check(seeded.pending().stream().anyMatch(r->r.category()==name&&r.fields().equals(List.of("Pessoa")))&&
                seeded.pending().stream().anyMatch(r->r.category()==dates&&r.fields().equals(List.of("marriage","2020-01-01","2022-03-04"))),
                "typed current display name and two dates only");
        var restarted=reopen(seeded);
        check(restarted.seedCurrentProfile(chosen)==restarted&&restarted.pending().size()==2,
                "explicit seed retry after commit is idempotent");
        var editedName=batch(restarted,SharedJournal.AutoKind.UPDATE,name,"display-name","",List.of("Nome editado"));
        var editedDates=batch(restarted,SharedJournal.AutoKind.UPDATE,dates,"relationship","",List.of("marriage","2020-01-01","2022-06-07"));
        var changed=restarted.applyAutomatic(editedName).next().applyAutomatic(editedDates).next();
        check(changed.pending().stream().anyMatch(r->r.id().equals(nameBinding.id())&&r.revision()==2&&r.fields().equals(List.of("Nome editado")))&&
                changed.pending().stream().anyMatch(r->r.id().equals(datesBinding.id())&&r.revision()==2&&r.fields().get(2).equals("2022-06-07")),
                "later auto edits keep exact seeded singleton identities");
        reject(()->AutoSnapshot.verifyProfileSeed(chosen,new AutoSnapshot.CurrentProfile("Outro nome","marriage","2020-01-01","2022-03-04")),
                "changed current display name refuses stale confirmation");
        reject(()->AutoSnapshot.verifyProfileSeed(chosen,new AutoSnapshot.CurrentProfile("Pessoa","marriage","2020-01-01","")),
                "missing current wedding cannot invent a date");
        var stale=base.allow(dates,false).allow(dates,true);
        reject(()->stale.seedCurrentProfile(chosen),"stale second category blocks entire seed atomically");
        check(stale.pending().isEmpty()&&!stale.profileSeeded(name),"no partial name publication");
        reject(()->base.seedCurrentProfile(List.of(a,a)),"duplicate seed category");
        reject(()->new SharedJournal.ProfileSeed(SharedJournal.Category.MEMORY,List.of("Histórico","Privado","","0","general"),a.proof()),
                "history category cannot use current profile seed");
        reject(()->new SharedJournal.ProfileSeed(name,List.of("Pessoa","gênero privado"),a.proof()),
                "extra profile fields unsupported");
        var revoked=changed.allow(name,false).allow(name,true);
        check(!revoked.profileSeeded(name)&&revoked.profileSeeded(dates),"regrant needs explicit seed of name only");
        reject(()->revoked.seedCurrentProfile(List.of(a)),"old name proof cannot seed after revoke");
        var again=new SharedJournal.ProfileSeed(name,List.of("Nome editado"),revoked.currentProof(name,""));
        check(revoked.seedCurrentProfile(List.of(again)).profileSeeded(name),"fresh exact explicit re-seed");
    }
    static void phones()throws Exception{
        var a=new SharedJournal(EPOCH,OWN,PEER).pairingDefaults();
        var b=new SharedJournal(EPOCH,PEER,OWN).pairingDefaults();
        for(var c:b.consentFrames())a=a.accept(c);
        for(var c:a.consentFrames())b=b.accept(c);
        a=a.automaticAnswersOnFirstGrant();
        b=b.automaticAnswersOnFirstGrant();
        String prompt="Como foi?",subject=SharedJournal.answerSubject("builtin","base-1",prompt);
        String when="2026-12-30T00:00:00.000Z",source="answer:local-1";
        var answer=SharedJournal.Category.ANSWER;
        a=a.reserveSource(answer,source,subject).next();
        a=reopen(a.applyAutomatic(waitingBatch(a,SharedJournal.AutoKind.WAIT_CREATE,source,subject,List.of(prompt,"A",when))).next());
        b=BackgroundBatch.apply(b,BackgroundBatch.encode(a,a.consentFrames().get(0))).next();
        check(b.peerProjection().isEmpty(),"first answer remains private");
        b=b.reserveSource(answer,source,subject).next();
        b=b.stageNewAnswer(source,subject,List.of(prompt,"B",when),b.autoAnswerPolicy(),1,1);
        var delivery=BackgroundBatch.apply(a,BackgroundBatch.encode(b,b.pending().get(0)));
        a=reopen(delivery.next());
        check(a.peerProjection().get(0).fields().get(1).equals("B"),"first phone sees B");
        b=BackgroundBatch.apply(b,BackgroundBatch.encode(a,delivery.receipt())).next();
        b=BackgroundBatch.apply(b,BackgroundBatch.encode(a,a.pending().get(0))).next();
        check(b.peerProjection().get(0).fields().get(1).equals("A"),"second phone sees A");
        var cal=SharedJournal.Category.CALENDAR;
        var create=batch(a,SharedJournal.AutoKind.CREATE,cal,"calendar:local-2","",List.of("2026-12-31","Evento",""));
        a=a.applyAutomatic(create).next();
        var event=a.calendarProjection().get(0);
        b=BackgroundBatch.apply(b,BackgroundBatch.encode(a,event)).next();
        check(b.calendarProjection().equals(List.of(event)),"same event on both phones, answers excluded");
        check(b.allow(cal,false).calendarProjection().isEmpty(),"revoked events excluded");
        a=a.applyAutomatic(batch(a,SharedJournal.AutoKind.DELETE,cal,"calendar:local-2","",List.of())).next();
        check(a.calendarProjection().isEmpty(),"removed event excluded");
        var google=Map.of("google:one",List.of("2026-12-31","Consulta","13:00"));
        a=reopen(a.reconcileGoogle(google));
        var imported=a.calendarProjection().get(0);
        check(a.fromGoogle(imported)&&!a.fromGoogle(event),"Google origin survives restart without echo");
        var peer=SharedJournal.decode(BackgroundBatch.apply(b,BackgroundBatch.encode(a,imported)).next().encode(),EPOCH,PEER,OWN);
        check(peer.fromGoogle(peer.calendarProjection().stream().filter(c->c.id().equals(imported.id())).findFirst().orElseThrow()),
            "Google origin survives transport and peer restart");
        check(!peer.fromGoogle(event),"ordinary Duo event still exportable");
        check(a.reconcileGoogle(google)==a,"repeated provider notification is idempotent");
        var edited=a.reconcileGoogle(Map.of("google:one",List.of("2027-01-01","Consulta","17:00")));
        var updated=edited.calendarProjection().get(0);
        check(imported.id().equals(updated.id())&&updated.revision()==2,"event changes in place");
        var removed=edited.reconcileGoogle(Map.of());
        check(removed.calendarProjection().isEmpty()&&removed.pending().stream().anyMatch(c->c.id().equals(imported.id())&&c.deleted()),"propagate Google deletion");
        reject(()->edited.allow(cal,false).reconcileGoogle(google),"Google needs mutual calendar grant");
    }
    static void explicitCurrentMood()throws Exception {
        var c=SharedJournal.Category.MOOD;
        String day="2027-01-01",source="mood:"+day;
        var a=allowed(c);
        var b=new SharedJournal(EPOCH,PEER,OWN).allow(c,true)
            .accept(new SharedJournal.Consent(EPOCH,OWN,c,new SharedJournal.Version(1,true)));
        // The day's mood was saved privately before the bilateral grant.
        a=a.reserveSource(c,source,"").next();
        var oldEdit=batch(a,SharedJournal.AutoKind.UPDATE,c,source,"",List.of(day,"happy"));
        var ignored=a.applyAutomatic(oldEdit);
        check(ignored.privateCount()==1&&ignored.next().pending().isEmpty(),"ordinary historical edit remains private");
        a=ignored.next();
        var fields=List.of(day,"happy","calm","Synthetic note","talk");
        var explicit=batch(a,SharedJournal.AutoKind.PUBLISH_MOOD,c,source,"",fields);
        AutoSnapshot.verifyMoodPublication(explicit,day,fields);checks++;
        reject(()->AutoSnapshot.verifyMoodPublication(explicit,"2027-01-02",fields),"past day must not publish on new save");
        reject(()->AutoSnapshot.verifyMoodPublication(explicit,day,List.of(day,"sad")),"different local payload rejected");
        var mixed=new SharedJournal.AutoBatch(UUID.randomUUID().toString(),EPOCH,OWN,PEER,
            List.of(explicit.changes().get(0),new SharedJournal.AutoChange(SharedJournal.AutoKind.UPDATE,c,"mood:2026-12-31","",List.of("2026-12-31","sad"),a.currentProof(c,""))));
        reject(()->AutoSnapshot.verifyMoodPublication(mixed,day,fields),"no additional historical changes in explicit save");
        var payload=AutoSnapshot.decode(AutoSnapshot.encode(new AutoSnapshot.State("{\"moods\":{}}",explicit)));
        var recovered=AutoSnapshot.recover(a,payload.pending());
        a=reopen(recovered.next());
        check(a.pending().size()==1&&a.pending().get(0).fields().equals(fields),"previously private current-day mood queued durably");
        var id=a.pending().get(0).id();
        var incoming=BackgroundBatch.apply(b,BackgroundBatch.encode(a,a.pending().get(0)));
        b=SharedJournal.decode(incoming.next().encode(),EPOCH,PEER,OWN);
        check(b.peerProjection().size()==1&&b.peerProjection().get(0).fields().equals(fields),"partner receives mood and details");
        a=BackgroundBatch.apply(a,BackgroundBatch.encode(b,incoming.receipt())).next();
        check(a.pending().isEmpty(),"partner receipt clears queue");
        var same=batch(a,SharedJournal.AutoKind.PUBLISH_MOOD,c,source,"",fields);
        check(a.applyAutomatic(same).queued()==0,"same Save after confirmed delivery is idempotent");
        var edit=batch(a,SharedJournal.AutoKind.PUBLISH_MOOD,c,source,"",List.of(day,"sad"));
        a=a.applyAutomatic(edit).next();
        check(a.pending().size()==1&&a.pending().get(0).id().equals(id)&&a.pending().get(0).revision()==2,"same day's changed mood uses same record");
        b=BackgroundBatch.apply(b,BackgroundBatch.encode(a,a.pending().get(0))).next();
        check(b.peerProjection().size()==1&&b.peerProjection().get(0).fields().equals(List.of(day,"sad")),"same-count edit reaches partner");
        final var stale=a.allow(c,false).allow(c,true);
        var staleNew=batch(a,SharedJournal.AutoKind.PUBLISH_MOOD,c,source,"",List.of(day,"love"));
        check(AutoSnapshot.recover(stale,staleNew).discarded()&&stale.pending().isEmpty(),"revoked proof cannot replay");
        reject(()->new SharedJournal.AutoChange(SharedJournal.AutoKind.PUBLISH_MOOD,SharedJournal.Category.MEMORY,"mood:"+day,"",List.of("Memory","","","0","general"),explicit.changes().get(0).proof()),"explicit mood kind cannot share another category");
    }

    // Actual legacy MCA1 bytes: one real committed receipt followed by a
    // full history of distinct receipt IDs, using the old on-disk layout.
    // Construct the historical portion without quadratic fixture writes.
    static SharedJournal legacyFull(SharedJournal oneReceipt)throws Exception {
        byte[] encoded=oneReceipt.encode();
        int tail=encoded.length-(4+4+4+36+4+64);
        var view=java.nio.ByteBuffer.wrap(encoded,tail,8);
        check(view.getInt()==0x4d434131&&view.getInt()==1,"legacy MCA1 fixture shape");
        var bytes=new java.io.ByteArrayOutputStream();
        var out=new java.io.DataOutputStream(bytes);
        out.write(encoded,0,tail+4);
        out.writeInt(SharedJournal.MAX_AUTO_RECEIPTS);
        out.write(encoded,tail+8,encoded.length-tail-8);
        for(int i=1;i<SharedJournal.MAX_AUTO_RECEIPTS;i++){
            byte[] id=new UUID(0,i).toString().getBytes(java.nio.charset.StandardCharsets.UTF_8);
            byte[] digest="a".repeat(64).getBytes(java.nio.charset.StandardCharsets.UTF_8);
            out.writeInt(id.length);out.write(id);
            out.writeInt(digest.length);out.write(digest);
        }
        out.flush();
        return SharedJournal.decode(bytes.toByteArray(),EPOCH,OWN,PEER);
    }

    static SharedJournal.AutoBatch conflictingMood(SharedJournal.AutoBatch original,String day){
        return new SharedJournal.AutoBatch(original.id(),EPOCH,OWN,PEER,List.of(
            new SharedJournal.AutoChange(SharedJournal.AutoKind.PUBLISH_MOOD,
                SharedJournal.Category.MOOD,"mood:"+day,"",List.of(day,"love"),
                original.changes().get(0).proof())));
    }

    static void boundedIntentReceipts()throws Exception {
        var c=SharedJournal.Category.MOOD;
        String day="2027-01-01",source="mood:"+day;
        var base=allowed(c);
        var original=batch(base,SharedJournal.AutoKind.PUBLISH_MOOD,c,source,"",List.of(day,"happy"));
        var committed=base.applyAutomatic(original).next();
        var legacy=legacyFull(committed);
        byte[] legacyBytes=legacy.encode();
        check(legacy.automaticBatchApplied(original),"legacy pending receipt is present");
        var pending=AutoSnapshot.decode(AutoSnapshot.encode(
            new AutoSnapshot.State("{\"moods\":{}}",original)));
        reject(()->AutoSnapshot.preflight(legacy,pending,original),"preflight cannot replace an uncleared intent");
        reject(()->AutoSnapshot.recover(legacy,conflictingMood(original,day)),"full legacy conflicting intent fails closed");
        check(Arrays.equals(legacy.encode(),legacyBytes),"failed conflict preserves full legacy journal");

        // Journal was committed, but snapshot clear was interrupted. The old
        // receipt needed by the actual pending intent survives migration.
        var recovery=AutoSnapshot.recover(legacy,pending.pending());
        var migrated=reopen(recovery.next());
        check(!recovery.discarded()&&!recovery.fenceSession()&&migrated.automaticBatchApplied(original),
            "legacy matching pending receipt survives compaction");
        check(migrated.pending().equals(committed.pending())&&migrated.encode().length==committed.encode().length,
            "compaction changes only historical receipt bytes");
        check(AutoSnapshot.recover(migrated,original).next()==migrated,"second crash before clear is idempotent");
        reject(()->AutoSnapshot.recover(migrated,conflictingMood(original,day)),"compacted receipt still detects conflicting ID");

        var cleared=AutoSnapshot.decode(AutoSnapshot.encode(new AutoSnapshot.State(pending.personal(),null)));
        var fresh=batch(legacy,SharedJournal.AutoKind.PUBLISH_MOOD,c,source,"",List.of(day,"sad"));
        // Old code rejected a new Save at the full receipt limit. A preflight
        // must now simulate the bounded transition without touching the disk.
        AutoSnapshot.preflight(legacy,cleared,fresh);
        check(Arrays.equals(legacy.encode(),legacyBytes),"preflight never commits compaction before the intent");
        var freshPending=AutoSnapshot.decode(AutoSnapshot.encode(new AutoSnapshot.State(cleared.personal(),fresh)));
        var freshCommitted=reopen(AutoSnapshot.recover(legacy,freshPending.pending()).next());
        check(freshCommitted.pending().size()==1&&freshCommitted.pending().get(0).revision()==2&&
                freshCommitted.pending().get(0).fields().equals(List.of(day,"sad")),
            "full legacy uncommitted intent advances the exact record once");
        check(freshCommitted.automaticBatchApplied(fresh)&&!freshCommitted.automaticBatchApplied(original),
            "only the active receipt is retained");
        check(AutoSnapshot.recover(freshCommitted,fresh).next()==freshCommitted,
            "full-history migration remains replay safe before clear");

        // A genuinely pending, already committed intent stays replay-safe
        // even after revocation, and never reseeds a past publication.
        var revoked=freshCommitted.allow(c,false).allow(c,true);
        var replay=AutoSnapshot.recover(revoked,fresh);
        check(replay.next()==revoked&&!replay.discarded()&&revoked.pending().isEmpty(),
            "receipt after revocation clears without resending");

        // Exercise a complete production preflight -> encrypted-snapshot
        // codec -> recovery/receipt -> snapshot clear cycle 4097 times. Use
        // one existing source so an unrelated model/record cap cannot mask
        // the lifetime-of-receipts regression.
        var journal=freshCommitted;
        var before=new AutoSnapshot.State(freshPending.personal(),null);
        var previousBatch=fresh;
        var stableId=journal.pending().get(0).id();
        int initialSize=journal.encode().length;
        for(int i=0;i<4097;i++){
            String mood=i%2==0?"happy":"sad";
            var change=batch(journal,SharedJournal.AutoKind.PUBLISH_MOOD,c,source,"",List.of(day,mood));
            AutoSnapshot.preflight(journal,before,change);
            var intent=AutoSnapshot.decode(AutoSnapshot.encode(new AutoSnapshot.State(before.personal(),change)));
            journal=reopen(AutoSnapshot.recover(journal,intent.pending()).next());
            check(journal.automaticBatchApplied(change)&&!journal.automaticBatchApplied(previousBatch),
                "one active receipt per sequential save");
            check(journal.pending().size()==1&&journal.pending().get(0).id().equals(stableId)&&
                    journal.pending().get(0).revision()==i+3L&&journal.pending().get(0).fields().equals(List.of(day,mood)),
                "every save updates the same shared record");
            check(journal.encode().length<=initialSize+2,"receipt bytes stay bounded");
            check(AutoSnapshot.recover(journal,change).next()==journal,"replay after journal commit is exact");
            before=AutoSnapshot.decode(AutoSnapshot.encode(new AutoSnapshot.State(intent.personal(),null)));
            check(before.pending()==null,"durable clear permits next save");
            previousBatch=change;
        }
        check(journal.pending().get(0).revision()==4099,"4097 sequential saves complete without receipt limit");
    }

    public static void main(String[] args)throws Exception{
        phones();crashBoundaries();privacy();waitingAtomic();currentProfileSeed();explicitCurrentMood();boundedIntentReceipts();System.out.println("Automatic encrypted snapshot/outbox synthetic checks: "+checks+" passed");
    }
}
