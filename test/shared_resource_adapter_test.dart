import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/model.dart';
import 'package:miau_couple/questions.dart';
import 'package:miau_couple/shared_link.dart';
import 'package:miau_couple/shared_model.dart';
import 'package:miau_couple/shared_resource_adapter.dart';

const epoch = '141e388e-9ccf-43d6-8016-a9039c3c2787';
const network = 'a5deec40-8131-4c7e-9fb8-747eb406bd14';
const own = '1111111111111111111111111111111111111111111111111111111111111111';
const peer = '2222222222222222222222222222222222222222222222222222222222222222';
const digest = '3333333333333333333333333333333333333333333333333333333333333333';
const day = '2026-12-30';
const proofFields = {'localConsent':1,'peerConsent':1,'localReveal':0,'peerReveal':0};

Map<String, Object> capabilities() => {
  'version': 2,
  'enabled': true,
  'resources': [for (final c in SharedCategory.values) c.wire],
};

Map<String, Object> connection({bool allowed = true}) => {
  'phase': 'offline',
  'message': '',
  'qr': '',
  'matrix': '',
  'code': '',
  'confirmationToken': '',
  'sharedTransport': false,
  'pairingPhase': 'READY',
  'ready': true,
  'epoch': epoch,
  'peer': peer,
  'own': own,
  'dailyCoordinator': true,
  'reconnectAvailable': true,
  'reconnectPaused': false,
  'grants': [
    for (final c in SharedCategory.values)
      {
        'category': c.wire,
        'localAllowed': allowed,
        'peerAllowed': allowed,
        'localRevision': 1,
        'peerRevision': 1,
        'pending': 0,
        'received': 0,
      },
  ],
};

void main() {
  test('Memory likes and comments follow the active grant and can be undone',(){
    final current=SharedConnection.decode(connection());
    final before=CoupleData();
    final after=CoupleData.decode(before.encode());
    after.reactions['memory:$epoch:1:1:$network']=RecordReaction(liked:true,comments:[
      const RecordComment('local-2','Que dia bom!',day),
    ]);
    after.reactions['memory:$network']=RecordReaction(liked:true);
    final sent=automaticDiff(before,after,current,DateTime(2027));
    expect(sent.length,2);
    expect(sent.every((item)=>item.selection.payload.fields['title']=='$memoryReactionTag$network'),isTrue);
    expect(sent.last.selection.payload.fields['note'],'Que dia bom!');
    expect(automaticDiff(after,before,current,DateTime(2027)).every((item)=>item.kind==AutomaticKind.delete),isTrue);
    expect(automaticDiff(before,after,SharedConnection.decode(connection(allowed:false)),DateTime(2027)),isEmpty);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test('Eventos do par acompanham o mês aberto inclusive na virada do ano',(){
    const events=[
      SharedCalendarPayload('2026-12-01','A',''),
      SharedCalendarPayload('2026-12-31','B',''),
      SharedCalendarPayload('2027-01-01','C',''),
    ];
    expect(SharedCalendarProjection.forMonth(events,DateTime(2026,12,30)),events.take(2));
    expect(SharedCalendarProjection.forMonth(events,DateTime(2027,1)),[events.last]);
    expect(SharedCalendarProjection.forMonth(events,DateTime(2027,12)),isEmpty);
  });

  const channel = MethodChannel('test/local-resource-adapter');
  const link = SharedLink(channel: channel);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final scope = SharedScope(epoch, peer);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'explicit current mood save publishes even if the day already existed privately',
    () async {
      final before = CoupleData()
        ..moods[day] = Mood.happy
        ..moods['2026-12-29'] = Mood.scared;
      final after = CoupleData.decode(before.encode())
        ..setMoodEntry(
          day,
          [Mood.calm, Mood.love],
          note: 'Teste',
          needs: [MoodNeed.hug],
        );
      final state = SharedConnection.decode(connection());
      final now = DateTime(2026, 12, 30, 14);
      expect(
        automaticDiff(before, after, state, now).single.kind,
        AutomaticKind.update,
      );
      final explicit = explicitMoodPublication(after, state, day, now);
      expect(explicit.single.kind, AutomaticKind.publishMood);
      expect(explicit.single.selection.source, 'mood:$day');
      expect(explicit.single.selection.payload.fields, {
        'day': day,
        'mood': 'calm',
        'extras': 'love',
        'note': 'Teste',
        'needs': 'hug',
      });
      expect(explicitMoodPublication(after, state, day, now).length, 1);
      expect(explicitMoodPublication(after, state, '2026-12-29', now), isEmpty);
      expect(
        explicitMoodPublication(
          after,
          SharedConnection.decode(connection(allowed: false)),
          day,
          now,
        ),
        isEmpty,
      );
      expect(explicitMoodPublication(CoupleData(), state, day, now), isEmpty);
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'capabilities') return capabilities();
        if (call.method == 'recordProof') return proofFields;
        throw StateError('Unexpected ${call.method}');
      });
      final wire = await prepareAutomaticItems(
        link,
        state,
        explicit,
        current: () => true,
      );
      expect(wire.single['kind'], 'PUBLISH_MOOD');
      expect(wire.single['source'], 'mood:$day');
      expect(wire.single['payload'], explicit.single.selection.payload.fields);
    },
  );

  test('same-day changed mood notifies under unchanged mutual grant only', () {
    final state = SharedConnection.decode(connection());
    const previous = SharedMoodPayload(day, SharedMood.happy);
    const edited = SharedMoodPayload(day, SharedMood.calm);
    expect(hasChangedPartnerMood(state, state, previous, edited), isTrue);
    expect(hasChangedPartnerMood(state, state, previous, previous), isFalse);
    expect(hasChangedPartnerMood(null, state, previous, edited), isFalse);
    expect(hasChangedPartnerMood(state, state, null, edited), isFalse);
    final revoked = SharedConnection.decode(connection(allowed: false));
    expect(hasChangedPartnerMood(state, revoked, previous, edited), isFalse);
    final regrant = connection();
    regrant['grants'] = [
      for (final c in SharedCategory.values)
        {
          'category': c.wire,
          'localAllowed': true,
          'peerAllowed': true,
          'localRevision': 2,
          'peerRevision': 2,
          'pending': 0,
          'received': 0,
        },
    ];
    expect(
      hasChangedPartnerMood(
        state,
        SharedConnection.decode(regrant),
        previous,
        edited,
      ),
      isFalse,
    );
  });

  test('partner notices only signal new records under unchanged mutual grants', () {
    SharedConnection state({
      int mood = 0,
      int answers = 0,
      int revision = 1,
      bool allowed = true,
      String peerPin = peer,
    }) {
      final raw = connection(allowed: allowed);
      raw['peer'] = peerPin;
      raw['grants'] = [
        for (final category in SharedCategory.values)
          {
            'category': category.wire,
            'localAllowed': allowed,
            'peerAllowed': allowed,
            'localRevision': revision,
            'peerRevision': revision,
            'pending': 0,
            'received': !allowed ? 0 : category == SharedCategory.mood
                ? mood : category == SharedCategory.answer ? answers : 0,
          },
      ];
      return SharedConnection.decode(raw);
    }

    final before = state();
    expect(hasNewPartnerNotice(null, state(mood: 1)), isFalse);
    expect(hasNewPartnerNotice(before, state(mood: 1)), isTrue);
    expect(hasNewPartnerNotice(before, state(answers: 1)), isTrue);
    expect(hasNewPartnerNotice(state(answers: 1), state(answers: 1)), isFalse);
    expect(hasNewPartnerNotice(state(mood: 2), state(mood: 1)), isFalse);
    expect(hasNewPartnerNotice(before, state(mood: 1, revision: 2)), isFalse);
    expect(hasNewPartnerNotice(before, state(allowed: false)), isFalse);
    expect(hasNewPartnerNotice(state(allowed: false), state(answers: 1)), isFalse);
    expect(hasNewPartnerNotice(before, state(mood: 1, peerPin: digest)), isFalse);
  });

  test('local migration and each typed source preserve original data', () {
    final q = builtInQuestions.first;
    final data = CoupleData()
      ..profile = const LocalProfile(name: 'Pessoa', pronouns: 'privado',
        gender: 'privado', orientation: 'privado')
      ..mode = RelationshipMode.marriage
      ..start = '2020-01-01'
      ..wedding = '2022-01-01'
      ..moods[day] = Mood.happy
      ..intimateDays.add(day)
      ..answers.addAll([
        Answer(q.id, q.text, 'Resposta', '2026-12-30T00:00:00Z'),
        Answer(q.id, q.text, 'Resposta', '2026-12-30T00:00:00Z'),
      ]);
    final old = CoupleData.decode(data.encode());
    expect(old.answers.map((a) => a.localId), [null, null]);
    old.assignAnswerIds();
    final ids = old.answers.map((a) => a.localId).toList();
    expect(ids.toSet().length, 2);
    for (final kind in ItemKind.values) {
      old.entries.add(Entry(old.newId(), kind, kind.name, 'nota', day,
        category: ListCategory.films));
    }
    final calendarId = old.newId();
    old.calendarEvents.add(CalendarEvent(calendarId, day, 'Evento', 'Nota'));
    final restored = CoupleData.decode(old.encode());
    restored.assignAnswerIds();
    expect(restored.answers.map((a) => a.localId), ids);
    expect(restored.answers.map((a) => a.text), ['Resposta', 'Resposta']);
    expect(restored.profile.orientation, 'privado');
    expect(LocalShareSelection.name(restored).payload.fields, {'displayName': 'Pessoa'});
    expect(LocalShareSelection.mood(restored, day).payload.category, SharedCategory.mood);
    expect(LocalShareSelection.intimacy(restored, day).payload.fields, {'day': day});
    expect(LocalShareSelection.dates(restored, DateTime.utc(2026,12,30)).payload.fields,
      {'mode': 'marriage', 'start': '2020-01-01', 'wedding': '2022-01-01'});
    expect(LocalShareSelection.calendar(restored, calendarId).payload.fields,
      {'day': day, 'title': 'Evento', 'note': 'Nota'});
    expect(restored.entries.map((e) => LocalShareSelection.entry(restored,e.id).category).toSet(),
      {SharedCategory.memory, SharedCategory.plan, SharedCategory.list, SharedCategory.gift});
    expect(LocalShareSelection.answer(restored, ids.first!, q, own).question!.authorScope, 'builtin');
    expect(() => LocalShareSelection.answer(restored, ids.first!,
      Question(q.id, q.theme, 'Editada'), own), throwsFormatException);
    expect(() => LocalShareSelection.intimacy(restored, '2026-01-01'), throwsFormatException);
  });

  test('explicit saved item share reserves ID; changed local value never queues', () async {
    final data = CoupleData()..profile = const LocalProfile(name: 'Pessoa', gender: 'privado');
    final displayed = LocalShareSelection.name(data);
    final calls = <MethodCall>[];
    final reserveStarted = Completer<void>();
    final reservation = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'capabilities') return capabilities();
      calls.add(call);
      if (call.method == 'reserveRecord') {
        reserveStarted.complete();
        return reservation.future;
      }
      throw StateError('Unexpected queue');
    });
    final sharing = LocalResourceSharing(link);
    final pending = sharing.shareSelected(
      displayedConnection: SharedConnection.decode(connection()),
      displayed: displayed,
      displayedProof: SharedShareProof.decode(proofFields,scope,SharedCategory.name),
      currentSelection: () => LocalShareSelection.name(data),
      stillUnlocked: () => true,
    );
    final expectation = expectLater(pending, throwsFormatException);
    await reserveStarted.future;
    data.profile = const LocalProfile(name: 'Editada');
    reservation.complete({'id':network,'category':'NAME','source':'display-name'});
    await expectation;
    expect(calls.map((c) => c.method), ['reserveRecord']);
    expect(calls.single.arguments, {
      'epoch': epoch, 'peer': peer, 'category': 'NAME', 'source': 'display-name',
    });
  });

  test('explicit share conveys exactly selected name, no private profile or history', () async {
    final data = CoupleData()..profile = const LocalProfile(name:'Pessoa', orientation:'privado');
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if(call.method == 'capabilities') return capabilities();
      calls.add(call);
      if(call.method == 'reserveRecord') return {'id':network,'category':'NAME','source':'display-name'};
      return null;
    });
    final binding = await LocalResourceSharing(link).shareSelected(
      displayedConnection: SharedConnection.decode(connection()),
      displayed: LocalShareSelection.name(data),
      displayedProof: SharedShareProof.decode(proofFields,scope,SharedCategory.name),
      currentSelection: () => LocalShareSelection.name(data),
      stillUnlocked: () => true,
    );
    expect(binding.network, network);
    expect(calls.map((c) => c.method), ['reserveRecord','queueRecord']);
    expect(calls.last.arguments, {
      'epoch': epoch, 'peer': peer, 'source': 'display-name', 'id': network,
      'category': 'NAME', 'deleted': false, 'payload': {'displayName':'Pessoa'}, 'proof':proofFields,
    });
  });

  test('daily pool includes custom only after explicit selection and verifies exact prompt', () async {
    final d = CoupleData()..mode = RelationshipMode.marriage;
    d.customQuestions.add(Question(d.newId(), 'Personalizadas', 'Pergunta particular?'));
    final pool = sharedDailyQuestions(d, own);
    final guest=CoupleData();
    final inherited=sharedDailyQuestions(guest,peer,mode:d.mode);
    expect(inherited.map((q)=>q.fields),pool.map((q)=>q.fields));
    expect(guest.mode,RelationshipMode.dating);
    expect(pool.every((q) => q.authorScope == 'builtin'), isTrue);
    final selected = sharedDailyQuestions(d, own,
      explicitlySelectedCustom: {d.customQuestions.single.id});
    expect(selected.last.authorScope, own);
    expect(selected.length, pool.length + 1);
    final first = pool.first;
    final qualified = '${first.authorScope}:${first.stableId}';
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'capabilities') return capabilities();
      if (call.method == 'dailyPool') return {'digest': digest, 'ids': [qualified]};
      if (call.method == 'assignDaily') {
        final args = call.arguments as Map;
        expect(args.containsKey('questionId'), isFalse);
        return {'day':day, 'questionId':qualified, 'poolDigest':digest};
      }
      throw StateError('Unexpected action');
    });
    final verified = await link.dailyPool(scope, [first]);
    final assignment = await link.assignDaily(scope,day,[first],verified);
    expect(await resolveSharedDaily(link,scope,assignment,[first],stillCurrent:()=>true),first);
    final mismatch = SharedDailyPayload(day,qualified,'4'.padLeft(64,'4'));
    expect(await resolveSharedDaily(link,scope,mismatch,[first],stillCurrent:()=>true),isNull);
  });

  test('peer projection never imports records into local history and fails on revoke', () async {
    final data = CoupleData();
    var revoked = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'capabilities') return capabilities();
      if (call.method == 'connection') return connection(allowed: !revoked);
      if (call.method == 'records') return {
        'token': digest, 'nextOffset': -1,
        'records': [{
          'id': network, 'author': peer, 'category': 'NAME', 'revision': 1,
          'subject': '', 'payload': {'displayName': 'Outro aparelho'},
        }],
      };
      throw StateError('Unexpected action');
    });
    final view = await SharedPeerView.load(link,SharedConnection.decode(connection()),SharedCategory.name,
      stillUnlocked:()=>true);
    expect(view.records.single.author,peer);
    expect(data.profile.isEmpty,isTrue);
    revoked = true;
    await expectLater(SharedPeerView.load(link,SharedConnection.decode(connection()),SharedCategory.name,
      stillUnlocked:()=>true),throwsFormatException);
  });

  test('old answer recognition and catalog disappearance never classify history as creation or deletion', () {
    final state=SharedConnection.decode(connection());
    final before=CoupleData()..answers.add(Answer('custom-existing','Pergunta antiga?',
      'Histórico privado','2026-12-30T00:00:00Z',localId:'local-4'));
    final recognized=CoupleData.decode(before.encode())
      ..customQuestions.add(const Question('custom-existing','Personalizadas','Pergunta antiga?'));
    final created=automaticDiff(before,recognized,state,DateTime.utc(2026,12,30));
    expect(created.map((item)=>item.selection.category),[SharedCategory.question]);
    final retired=CoupleData.decode(recognized.encode())..customQuestions.clear();
    final removed=automaticDiff(recognized,retired,state,DateTime.utc(2026,12,30));
    expect(removed.map((item)=>item.selection.category),[SharedCategory.question]);
    final q=builtInQuestions.first;
    final legacy=CoupleData()..answers.addAll([
      Answer(q.id,q.text,'A','2026-12-30T01:00:00Z'),
      Answer(q.id,q.text,'B','2026-12-30T02:00:00Z'),
    ]);
    final moved=CoupleData.decode(legacy.encode());
    moved.answers.clear();
    moved.answers.addAll([
      Answer(q.id,q.text,'B','2026-12-30T02:00:00Z',localId:'local-1'),
      Answer(q.id,q.text,'A','2026-12-30T01:00:00Z',localId:'local-2'),
    ]);
    expect(automaticDiff(legacy,moved,state,DateTime.utc(2026,12,30)),isEmpty);
  });

  test('one-time auto preference prepares waiting CREATE, UPDATE and DELETE, no reveal-proof shortcut', () async {
    final state=SharedConnection.decode(connection());
    final q=builtInQuestions.first;
    final before=CoupleData();
    final created=CoupleData.decode(before.encode())
      ..answers.add(Answer(q.id,q.text,'Nova','2026-12-30T01:00:00Z',localId:'local-1'));
    final edited=CoupleData.decode(created.encode());
    edited.answers[0]=Answer(q.id,q.text,'Editada','2026-12-30T01:00:00Z',localId:'local-1');
    final deleted=CoupleData.decode(edited.encode())..answers.clear();
    var allowed=true;
    var policy=1;
    var stale=false;
    var preferenceReads=0;
    final calls=<String>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capabilities();
      calls.add(call.method);
      if(call.method=='autoAnswerState'){
        preferenceReads++;
        return {'allowed':allowed,'revision':stale&&preferenceReads>1?policy+1:policy,
          'localConsent':1,'peerConsent':1,'waiting':allowed?1:0};
      }
      if(call.method=='newAnswerEligible'){
        expect((call.arguments as Map)['source'],'answer:local-1');
        return {'eligible':true,'binding':'','localReveal':0,'peerReveal':0};
      }
      if(call.method=='waitingAnswerSource')return {'waiting':true,'binding':network,'localReveal':1,'peerReveal':0};
      if(call.method=='answerGrant')return {'localConsent':1,'peerConsent':1,'localRevision':0,
        'peerRevision':0,'localAllowed':false,'peerAllowed':false};
      throw StateError('Unexpected action');
    });
    for(final pair in [(before,created,'WAIT_CREATE'),(created,edited,'WAIT_UPDATE'),(edited,deleted,'WAIT_DELETE')]){
      final diff=automaticDiff(pair.$1,pair.$2,state,DateTime.utc(2026,12,30));
      final wire=await prepareAutomaticItems(link,state,diff,current:()=>true);
      expect(wire.single['kind'],pair.$3);
      expect(wire.single['waitingPolicy'],1);
      expect(wire.single['waitingBinding'],pair.$3=='WAIT_CREATE'?'':network);
      expect(wire.single['waitingLocalReveal'],pair.$3=='WAIT_CREATE'?0:1);
      expect(wire.single['waitingPeerReveal'],0);
      expect(wire.single['proof'],{'localConsent':1,'peerConsent':1,'localReveal':0,'peerReveal':0});
    }
    expect(calls, isNot(contains('answerGrant')));
    expect(calls, isNot(contains('answerProof')));
    allowed=false;policy=2;
    expect(await prepareAutomaticItems(link,state,
      automaticDiff(before,created,state,DateTime.utc(2026,12,30)),current:()=>true),isEmpty);
    allowed=true;policy=3;stale=true;preferenceReads=0;
    await expectLater(prepareAutomaticItems(link,state,
      automaticDiff(before,created,state,DateTime.utc(2026,12,30)),current:()=>true),throwsFormatException);
  });

  test('explicit current profile seed sends only selected name and dates under exact grants', () async {
    final data=CoupleData()
      ..profile=const LocalProfile(name:'Pessoa',pronouns:'privado',gender:'privado',orientation:'privado')
      ..mode=RelationshipMode.marriage
      ..start='2020-01-01'
      ..wedding='2022-03-04'
      ..intimateDays.add(day);
    final original=data.encode();
    final displayed=SharedConnection.decode(connection());
    var seeded=false;
    Map? request;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capabilities();
      if(call.method=='profileSeedStatus')return {
        'NAME':{'seeded':seeded,'localConsent':1,'peerConsent':1},
        'DATES':{'seeded':seeded,'localConsent':1,'peerConsent':1},
      };
      if(call.method=='seedCurrentProfile'){
        request=call.arguments as Map;seeded=true;return null;
      }
      throw StateError('No history or profile object may be sent');
    });
    final before=await link.profileSeedStatus(scope);
    expect(before.seeded(displayed,SharedCategory.name),isFalse);
    expect(before.seeded(displayed,SharedCategory.dates),isFalse);
    await link.seedCurrentProfile(displayed,{
      SharedCategory.name:LocalShareSelection.name(data).payload,
      SharedCategory.dates:LocalShareSelection.dates(data,DateTime.utc(2026,12,30)).payload,
    },stillCurrent:()=>true);
    expect(request!.keys.toSet(),{'epoch','peer','selection'});
    final selection=request!['selection'] as Map;
    expect(selection.keys.toSet(),{'NAME','DATES'});
    expect(selection['NAME'],{'payload':{'displayName':'Pessoa'},
      'proof':{'localConsent':1,'peerConsent':1,'localReveal':0,'peerReveal':0}});
    expect(selection['DATES'],{'payload':{'mode':'marriage','start':'2020-01-01','wedding':'2022-03-04'},
      'proof':{'localConsent':1,'peerConsent':1,'localReveal':0,'peerReveal':0}});
    expect(request.toString(),isNot(contains('privado')));
    expect(data.encode(),original);
    final after=await link.profileSeedStatus(scope);
    expect(after.seeded(displayed,SharedCategory.name),isTrue);
    expect(after.seeded(displayed,SharedCategory.dates),isTrue);
    final revoked=SharedConnection.decode(connection(allowed:false));
    expect(after.seeded(revoked,SharedCategory.name),isNull);
    await expectLater(link.seedCurrentProfile(displayed,{
      SharedCategory.intimacy:LocalShareSelection.intimacy(data,day).payload,
    }),throwsFormatException);
  });

  test('one bulk consent sends every exact displayed category revision, no item data', () async {
    final displayed=SharedConnection.decode(connection());
    Map? request;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capabilities();
      if(call.method=='allow'){request=call.arguments as Map;return null;}
      throw StateError('Unexpected action');
    });
    await link.allow(displayed,{for(final c in SharedCategory.values)c:true},stillCurrent:()=>true);
    expect(request!.keys.toSet(),{'epoch','peer','selection'});
    expect(request!['epoch'],epoch);
    expect(request!['peer'],peer);
    final selected=request!['selection'] as Map;
    expect(selected.keys.toSet(),SharedCategory.values.map((c)=>c.wire).toSet());
    for(final value in selected.values){
      expect(value,{'allowed':true,'localRevision':1,'peerRevision':1});
    }
    await link.allow(displayed,{for(final c in SharedCategory.values)c:false},stillCurrent:()=>true);
    expect((request!['selection'] as Map).values.every((r)=>(r as Map)['allowed']==false),isTrue);
  });

  test('confirmed memory and answer projections are read-only, exact and revoked immediately',() async {
    final local=CoupleData();
    local.entries.add(Entry(local.newId(),ItemKind.memory,'Minha memória','Privada',day));
    final before=local.encode();
    var allowed=true,swapped=false,locked=false,edited=false,badCount=false;
    String rowToken()=>edited?'4'.padLeft(64,'4'):digest;
    Map<String,Object> confirmed()=> {
      ...connection(),
      if(swapped) 'epoch':'341e388e-9ccf-43d6-8016-a9039c3c2787',
      'grants':[
        for(final c in SharedCategory.values){
          'category':c.wire,'localAllowed':allowed,'peerAllowed':true,
          'localRevision':allowed?1:2,'peerRevision':1,'pending':0,
          'received':allowed?(c==SharedCategory.memory?(badCount?2:1):c==SharedCategory.answer?2:0):0,
        },
      ],
    };
    const question='Pergunta idêntica em dois IDs?';
    final exact=SharedQuestion('builtin','q1',question);
    messenger.setMockMethodCallHandler(channel,(call)async {
      if(call.method=='capabilities')return capabilities();
      if(call.method=='connection')return confirmed();
      if(call.method=='records'){
        final args=call.arguments as Map;
        final category=args['category'];
        final rows=category=='MEMORY'?[
          {'id':network,'author':peer,'category':'MEMORY','revision':edited?2:1,'subject':'',
            'payload':{'title':'Memória do meu par','note':edited?'Nota editada':'Nota do par',
              'day':day,'done':false,'listCategory':'general'}},
        ]:[
          {'id':network,'author':peer,'category':'ANSWER','revision':1,'subject':'q2/builtin/q1/$digest',
            'payload':{'prompt':question,'response':'Resposta correta','when':'2026-12-30T00:00:00Z'}},
          {'id':'b5deec40-8131-4c7e-9fb8-747eb406bd14','author':peer,'category':'ANSWER','revision':1,'subject':'q2/builtin/q2/$digest',
            'payload':{'prompt':question,'response':'Outro ID','when':'2026-12-30T00:00:00Z'}},
        ];
        return {'token':rowToken(),'nextOffset':-1,'records':rows.take(args['limit'] as int).toList()};
      }
      throw StateError('No projection mutation');
    });
    final initial=SharedConnection.decode(confirmed());
    final memory=(await SharedVisibleProjection.load(link,initial,SharedCategory.memory,stillUnlocked:()=>!locked))!;
    expect((memory.visible(initial).single.payload as SharedEntryPayload).title,'Memória do meu par');
    edited=true;
    final newer=(await SharedVisibleProjection.load(link,initial,SharedCategory.memory,stillUnlocked:()=>!locked))!;
    expect((newer.visible(initial).single.payload as SharedEntryPayload).note,'Nota editada');
    final answers=(await SharedVisibleProjection.load(link,initial,SharedCategory.answer,stillUnlocked:()=>!locked))!;
    expect((answers.answersFor(initial,exact).single.payload as SharedAnswerPayload).response,'Resposta correta');
    expect(answers.answersFor(initial,SharedQuestion('builtin','q1','Outro texto')),isEmpty);
    expect(answers.answersFor(initial,SharedQuestion(peer,'q1',question)),isEmpty);
    badCount=true;
    expect(await SharedVisibleProjection.load(link,SharedConnection.decode(confirmed()),SharedCategory.memory,stillUnlocked:()=>!locked),isNull);
    badCount=false;
    allowed=false;
    final revoked=SharedConnection.decode(confirmed());
    expect(memory.visible(revoked),isEmpty);
    expect(answers.answersFor(revoked,exact),isEmpty);
    expect(await SharedVisibleProjection.load(link,revoked,SharedCategory.memory,stillUnlocked:()=>!locked),isNull);
    allowed=true;swapped=true;
    expect(memory.visible(SharedConnection.decode(confirmed())),isEmpty);
    locked=true;
    expect(await SharedVisibleProjection.load(link,initial,SharedCategory.memory,stillUnlocked:()=>!locked),isNull);
    expect(local.encode(),before);
  });

  test('calendar reads confirmed peer events and intimacy independently without importing', () async {
    final data=CoupleData()..intimateDays.add('2026-12-29');
    final localId=data.newId();
    data.calendarEvents.add(CalendarEvent(localId,day,'Meu evento','Nota privada'));
    final original=data.encode();
    var revoke=false;
    var failIntimacy=false;
    var locked=false;
    var swapped=false;
    Map<String,Object> calendarState({bool invalidRevokedCount=false})=> {
      ...connection(),
      if(swapped) 'epoch':'341e388e-9ccf-43d6-8016-a9039c3c2787',
      if(swapped) 'peer':'f'.padLeft(64,'f'),
      'grants':[
        for(final c in SharedCategory.values)
          {
            'category':c.wire,'localAllowed':!(revoke&&c==SharedCategory.intimacy),
            'peerAllowed':true,'localRevision':revoke&&c==SharedCategory.intimacy?2:1,
            'peerRevision':1,'pending':0,
            // Native status suppresses received counts without mutual consent.
            'received':c==SharedCategory.calendar||((!revoke||invalidRevokedCount)&&c==SharedCategory.intimacy)?1:0,
          },
      ],
    };
    final recordCalls=<String>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capabilities();
      if(call.method=='connection')return calendarState();
      if(call.method=='records'){
        final category=(call.arguments as Map)['category'] as String;
        recordCalls.add(category);
        if(category=='INTIMACY'&&failIntimacy)throw PlatformException(code:'fixture-unavailable');
        return {
          'token':digest,'nextOffset':-1,
          'records':[{
            'id':category=='CALENDAR'?network:'b5deec40-8131-4c7e-9fb8-747eb406bd14',
            'author':peer,'category':category,'revision':1,'subject':'',
            'payload':category=='CALENDAR'
              ?{'day':day,'title':'Evento do par','note':'Nota do par'}:{'day':day},
          }],
        };
      }
      throw StateError('Calendar is read-only');
    });
    final initial=SharedConnection.decode(calendarState());
    final projection=(await SharedCalendarProjection.load(link,initial,stillUnlocked:()=>!locked))!;
    expect(projection.visibleEvents(initial).single.title,'Evento do par');
    expect(projection.visibleIntimateDays(initial),{day});
    expect(projection.visibleEvents(initial).single.note,'Nota do par');
    expect(data.encode(),original);
    expect(recordCalls.toSet(),{'CALENDAR','INTIMACY'});
    failIntimacy=true;
    final partial=(await SharedCalendarProjection.load(link,initial,stillUnlocked:()=>!locked))!;
    expect(partial.visibleEvents(initial).length,1);
    expect(partial.visibleIntimateDays(initial),isEmpty);
    expect(partial.unavailable,{SharedCategory.intimacy});
    failIntimacy=false;
    revoke=true;
    final revoked=SharedConnection.decode(calendarState());
    // A revoked category must not carry a visible received count. Reject
    // precisely the impossible status the previous fixture emitted.
    expect(()=>SharedConnection.decode(calendarState(invalidRevokedCount:true)),throwsFormatException);
    expect(projection.matches(revoked),isFalse);
    expect(projection.visibleIntimateDays(revoked),isEmpty);
    expect(projection.visibleEvents(revoked).length,1);
    final after=(await SharedCalendarProjection.load(link,revoked,stillUnlocked:()=>!locked))!;
    expect(after.visibleIntimateDays(revoked),isEmpty);
    expect(after.visibleEvents(revoked).length,1);
    swapped=true;
    final newScope=SharedConnection.decode(calendarState());
    expect(projection.visibleEvents(newScope),isEmpty);
    expect(await SharedCalendarProjection.load(link,initial,stillUnlocked:()=>!locked),isNull);
    locked=true;
    expect(await SharedCalendarProjection.load(link,initial,stillUnlocked:()=>!locked),isNull);
    expect(data.encode(),original);
  });

  test('absent name reservation becoming published before confirmation refuses local removal', () async {
    final data=CoupleData()..profile=const LocalProfile(name:'Pessoa',orientation:'privado');
    final displayed=LocalShareSelection.name(data);
    var nowReserved=false;
    final actions=<String>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capabilities();
      actions.add(call.method);
      if(call.method=='connection')return connection();
      if(call.method=='lookupRecord')return nowReserved
          ?{'found':true,'id':network,'category':'NAME','source':'display-name'}
          :{'found':false};
      throw StateError('No tombstone or new reservation may be issued');
    });
    final plan=await SharedRetirementPlan.prepare(link,displayed,current:()=>true);
    expect(plan.binding,isNull);
    // Another actor reserved/queued the item between opening the confirmation
    // and accepting. Even though the local name is identical, identity changed.
    nowReserved=true;
    await expectLater(plan.retireAfterConfirmation(current:()=>true),throwsFormatException);
    expect(actions,['connection','lookupRecord','connection','lookupRecord']);
    expect(data.profile.name,'Pessoa');
  });

  test('scope swapped during an intimate-day removal does not remove or query new peer', () async {
    final data=CoupleData()..intimateDays.add(day);
    final displayed=LocalShareSelection.intimacy(data,day);
    var swapped=false;
    final actions=<String>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capabilities();
      actions.add(call.method);
      if(call.method=='connection')return swapped
        ?{...connection(),'epoch':'341e388e-9ccf-43d6-8016-a9039c3c2787','peer':'f'.padLeft(64,'f')}
        :connection();
      if(call.method=='lookupRecord')return {'found':false};
      throw StateError('Unexpected mutation');
    });
    final plan=await SharedRetirementPlan.prepare(link,displayed,current:()=>true);
    swapped=true;
    await expectLater(plan.retireAfterConfirmation(current:()=>true),throwsFormatException);
    expect(actions,['connection','lookupRecord','connection']);
    expect(data.intimateDays,{day});
  });

  test('present intimate reservation requires exact pre-dialog proof and tombstone before local delete', () async {
    final data=CoupleData()..intimateDays.add(day);
    final displayed=LocalShareSelection.intimacy(data,day);
    final actions=<MethodCall>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capabilities();
      actions.add(call);
      if(call.method=='connection')return connection();
      if(call.method=='lookupRecord')return {'found':true,'id':network,'category':'INTIMACY','source':'intimacy:$day'};
      if(call.method=='recordProof')return proofFields;
      if(call.method=='queueRecord'){
        // Native tombstone must occur while the personal record still exists.
        expect(data.intimateDays.contains(day),isTrue);
        return null;
      }
      throw StateError('Unexpected action');
    });
    final plan=await SharedRetirementPlan.prepare(link,displayed,current:()=>data.intimateDays.contains(day));
    await plan.retireAfterConfirmation(current:()=>data.intimateDays.contains(day));
    expect(actions.map((c)=>c.method),['connection','lookupRecord','recordProof','connection','lookupRecord','recordProof','queueRecord']);
    expect(actions.last.arguments,{'epoch':epoch,'peer':peer,'source':'intimacy:$day','id':network,
      'category':'INTIMACY','deleted':true,'payload':<String,Object>{},'proof':proofFields});
    expect(data.intimateDays.remove(day),isTrue);
  });

  test('changed consent or stale local name after confirmation refuses the tombstone', () async {
    final data=CoupleData()..profile=const LocalProfile(name:'Pessoa');
    final item=LocalShareSelection.name(data);
    var newConsent=false;
    final actions=<String>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capabilities();
      actions.add(call.method);
      if(call.method=='connection'){
        final initial=connection();
        if(!newConsent)return initial;
        return {...initial,'grants':[
          for(final row in initial['grants'] as List)
            if((row as Map)['category']=='NAME') {...row,'localRevision':3}
            else row,
        ]};
      }
      if(call.method=='lookupRecord')return {'found':true,'id':network,'category':'NAME','source':'display-name'};
      if(call.method=='recordProof')return proofFields;
      throw StateError('Stale action must not send a tombstone');
    });
    final plan=await SharedRetirementPlan.prepare(link,item,current:()=>data.profile.name=='Pessoa');
    newConsent=true;
    await expectLater(plan.retireAfterConfirmation(current:()=>data.profile.name=='Pessoa'),throwsFormatException);
    expect(actions,['connection','lookupRecord','recordProof','connection']);
    data.profile=const LocalProfile(name:'Editada');
    await expectLater(plan.retireAfterConfirmation(current:()=>data.profile.name=='Pessoa'),throwsFormatException);
    expect(actions,['connection','lookupRecord','recordProof','connection']);
  });


  test('automatic diff selects only new and changed local items, not existing history or private profile',(){
    final q=builtInQuestions.first;
    final before=CoupleData()
      ..profile=const LocalProfile(name:'Pessoa',orientation:'privado')
      ..moods[day]=Mood.happy
      ..entries.add(Entry('local-1',ItemKind.memory,'Antiga','privada',day))
      ..answers.add(Answer(q.id,q.text,'Antiga','2026-12-30T00:00:00Z'))
      ..nextId=2;
    final after=CoupleData.decode(before.encode());
    after.assignAnswerIds(); // explicit local identity migration, not a new answer
    after.profile=const LocalProfile(name:'Pessoa',orientation:'editada');
    after.moods[day]=Mood.sad;
    after.entries.add(Entry(after.newId(),ItemKind.gift,'Novo presente','',day));
    final diff=automaticDiff(before,after,SharedConnection.decode(connection()),DateTime.utc(2026,12,30));
    expect(diff.map((e)=>e.kind),[AutomaticKind.update,AutomaticKind.create]);
    expect(diff.map((e)=>e.selection.category),[SharedCategory.mood,SharedCategory.gift]);
    expect(diff.any((e)=>e.selection.payload.fields.toString().contains('privad')),isFalse);
  });

  test('no mutual categories means no automatic payload',(){
    final before=CoupleData();
    final after=CoupleData.decode(before.encode())..intimateDays.add(day);
    expect(automaticDiff(before,after,SharedConnection.decode(connection(allowed:false)),DateTime.utc(2026,12,30)),isEmpty);
  });


  test('new custom question is automatic only under its own category; old custom stays private',(){
    final d=CoupleData()..customQuestions.add(const Question('local-1','Personalizadas','Antiga?'));
    final next=CoupleData.decode(d.encode())..customQuestions.add(const Question('local-2','Personalizadas','Nova?'));
    final result=automaticDiff(d,next,SharedConnection.decode(connection()),DateTime.utc(2026,12,30));
    expect(result.length,1);
    expect(result.single.kind,AutomaticKind.create);
    expect(result.single.selection.category,SharedCategory.question);
    expect(result.single.selection.payload.fields,{'questionId':'local-2','prompt':'Nova?'});
  });

  test('peer question answer carries the exact current scope; old or redacted provenance is local-only',(){
    final q=const Question('local-1','Personalizadas do meu par','Pergunta?');
    final d=CoupleData()..answers.add(Answer(q.id,q.text,'Resposta','2026-12-30T00:00:00Z',
      localId:'local-3',peerQuestion:true,questionPeer:peer,questionEpoch:epoch));
    final restored=CoupleData.decode(d.encode());
    final selection=LocalShareSelection.answer(restored,'local-3',q,own,scope:SharedScope(epoch,peer));
    expect(selection.question!.authorScope,peer);
    expect(()=>LocalShareSelection.answer(restored,'local-3',q,own,scope:SharedScope(
      '341e388e-9ccf-43d6-8016-a9039c3c2787',peer)),throwsFormatException);
    final noTransport=CoupleData()..answers.add(Answer(q.id,q.text,'Resposta','2026-12-30T00:00:00Z',
      localId:'local-3',peerQuestion:true));
    expect(()=>LocalShareSelection.answer(noTransport,'local-3',q,own,scope:SharedScope(epoch,peer)),throwsFormatException);
  });

}
