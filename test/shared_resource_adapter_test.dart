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
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/local-resource-adapter');
  const link = SharedLink(channel: channel);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final scope = SharedScope(epoch, peer);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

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
}
