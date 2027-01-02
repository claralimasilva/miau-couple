import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/daily_schedule.dart';
import 'package:miau_couple/shared_link.dart';
import 'package:miau_couple/shared_model.dart';

const epoch='141e388e-9ccf-43d6-8016-a9039c3c2787';
const recordId='a5deec40-8131-4c7e-9fb8-747eb406bd14';
const secondId='9f6b8679-10ce-44fd-9dd8-e603b965e4db';
const own='1111111111111111111111111111111111111111111111111111111111111111';
const peer='2222222222222222222222222222222222222222222222222222222222222222';
const digest='3333333333333333333333333333333333333333333333333333333333333333';
const recordProof={'localConsent':1,'peerConsent':1,'localReveal':0,'peerReveal':0};
const answerProof={'localConsent':1,'peerConsent':1,'localReveal':1,'peerReveal':1};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel=MethodChannel('test/shared-v2');
  const link=SharedLink(channel:channel);
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(()=>messenger.setMockMethodCallHandler(channel,null));

  test('every shared category retains the exact native wire spelling', () {
    const expected = [
      'MOOD', 'CALENDAR', 'INTIMACY', 'ANSWER', 'MEMORY', 'PLAN',
      'LIST', 'GIFT', 'DATES', 'NAME', 'DAILY', 'QUESTION',
    ];
    expect(SharedCategory.values.map((category) => category.wire), expected);
    for (final category in SharedCategory.values) {
      expect(SharedCategory.fromWire(category.wire), same(category));
    }
    expect(() => SharedCategory.fromWire('name'), throwsFormatException);
  });

  test('disabled capability cannot access journal or send typed item',() async {
    final calls=<String>[];
    messenger.setMockMethodCallHandler(channel,(call) async {
      calls.add(call.method);
      if(call.method!='capabilities') throw StateError('Unexpected shared operation');
      return {'version':2,'enabled':false,'resources':<String>[]};
    });
    await expectLater(link.queueRecord(SharedIdentityBinding(SharedScope(epoch,peer),SharedCategory.name,'display-name',recordId),
      const SharedNamePayload('Pessoa'),proof:SharedShareProof.decode(recordProof,SharedScope(epoch,peer),SharedCategory.name)),throwsA(isA<PlatformException>()));
    await expectLater(link.connection(),throwsA(isA<PlatformException>()));
    expect(calls,['capabilities','capabilities']);
  });

  test('typed service emits one selected item, not a snapshot',() async {
    final calls=<MethodCall>[];
    messenger.setMockMethodCallHandler(channel,(call) async {
      if(call.method=='capabilities') return {
        'version':2,'enabled':true,'resources':[for(final c in SharedCategory.values)c.wire],
      };
      calls.add(call);
      if(call.method=='reserveRecord') return {'id':recordId,'category':'NAME','source':'display-name'};
      if(call.method=='recordProof') return recordProof;
      if(call.method=='answerProof') return answerProof;
      if(call.method=='answerGrant') return {'localConsent':1,'peerConsent':1,'localRevision':0,'peerRevision':0,'localAllowed':false,'peerAllowed':false};
      if(call.method=='reserveAnswer') return {'id':secondId,'category':'ANSWER','source':'answer:local-1'};
      return null;
    });
    final scope=SharedScope(epoch,peer);
    final binding=await link.reserveRecord(scope,SharedCategory.name,'display-name');
    expect(calls.single.method,'reserveRecord');
    expect(calls.single.arguments,{'epoch':epoch,'peer':peer,'category':'NAME','source':'display-name'});
    final proof=await link.recordProof(scope,SharedCategory.name);
    await link.queueRecord(binding,const SharedNamePayload('Pessoa'),proof:proof);
    expect(calls.last.method,'queueRecord');
    expect(calls.last.arguments,{
      'epoch':epoch,'peer':peer,'source':'display-name','id':recordId,'category':'NAME','deleted':false,
      'payload':{'displayName':'Pessoa'},'proof':recordProof,
    });
    final question=SharedQuestion('builtin','q1','Pergunta exata');
    final grant=await link.answerGrant(scope,question);
    await link.allowAnswer(grant,true);
    expect(calls.last.arguments,{
      'epoch':epoch,'peer':peer,'authorScope':'builtin','questionId':'q1',
      'prompt':'Pergunta exata','enabled':true,'expected':{'localConsent':1,'peerConsent':1,'localRevision':0,'peerRevision':0},
    });
    final answerBinding=await link.reserveAnswer(scope,'answer:local-1',question);
    final revealProof=await link.answerProof(scope,question);
    await link.removeAnswer(answerBinding,question,proof:revealProof);
    expect(calls.last.arguments,{
      'epoch':epoch,'peer':peer,'source':'answer:local-1','id':secondId,'authorScope':'builtin','questionId':'q1',
      'prompt':'Pergunta exata','response':'','when':'','deleted':true,'proof':answerProof,
    });
  });

  test('projection rejects wrong author, extra private fields, and incoherent cursor',() {
    final scope=SharedScope(epoch,peer);
    final row={
      'id':recordId,'author':peer,'category':'NAME','revision':1,'subject':'',
      'payload':{'displayName':'Outro aparelho'},
    };
    final page={'token':digest,'nextOffset':-1,'records':[row]};
    final parsed=SharedRecordPage.decode(page,scope,SharedCategory.name,1,0);
    expect((parsed.records.single.payload as SharedNamePayload).displayName,'Outro aparelho');
    expect(()=>SharedRecordPage.decode({...page,'records':[{...row,'author':own}]},scope,SharedCategory.name,1,0),
      throwsFormatException);
    expect(()=>SharedRecordPage.decode({...page,'records':[{...row,'payload':{'displayName':'Pessoa','gender':'private'}}]},
      scope,SharedCategory.name,1,0),throwsFormatException);
    expect(()=>SharedRecordPage.decode({...page,'nextOffset':4},scope,SharedCategory.name,1,0),throwsFormatException);
  });

  test('projection accepts page and counts beyond the old 1024-record cap', () async {
    final scope = SharedScope(epoch, peer);
    final row = {
      'id': recordId, 'author': peer, 'category': 'NAME', 'revision': 1,
      'subject': '', 'payload': {'displayName': 'Outro aparelho'},
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'capabilities') return {
        'version': 2, 'enabled': true,
        'resources': [for (final c in SharedCategory.values) c.wire],
      };
      expect(call.method, 'records');
      expect((call.arguments as Map)['offset'], 1024);
      return {'token': digest, 'nextOffset': 1025, 'records': [row]};
    });
    final page = await link.records(scope, SharedCategory.name,
        offset: 1024, limit: 1, token: digest);
    expect(page.nextOffset, 1025);
    final grant = SharedGrant.decode({
      'category': 'MOOD', 'localAllowed': true, 'peerAllowed': true,
      'localRevision': 1, 'peerRevision': 1, 'pending': 1025, 'received': 1025,
    });
    expect(grant.received, 1025);
    expect(() => SharedGrant.decode({
      'category': 'MOOD', 'localAllowed': true, 'peerAllowed': true,
      'localRevision': 1, 'peerRevision': 1, 'pending': 0,
      'received': sharedRecordLimit + 1,
    }), throwsFormatException);
  });

  test('identity reservation is immutable, stable across restore and never reuses retired UUID',() {
    final scope=SharedScope(epoch,peer);
    final old=SharedIdentityLedger();
    final reserved=old.reserve(scope,SharedCategory.memory,'local-8',createId:()=>recordId);
    expect(old.bindings,isEmpty);
    final restored=SharedIdentityLedger.fromJson(reserved.next.toJson());
    expect(restored.reserve(scope,SharedCategory.memory,'local-8',createId:()=>secondId).binding.network,recordId);
    final retired=restored.retire(reserved.binding);
    final fresh=retired.reserve(scope,SharedCategory.memory,'local-8',createId:()=>secondId);
    expect(fresh.binding.network,secondId);
    expect(fresh.next.bindings.length,2);
    expect(()=>retired.reserve(scope,SharedCategory.memory,'local-8',createId:()=>recordId),throwsFormatException);
    expect(()=>fresh.next.retire(reserved.binding),throwsFormatException);
  });

  test('coordinator random schedule has no repeats, survives restart and never rerolls a date',() {
    var schedule=DailySchedule();
    const pool=['builtin:q1','builtin:q2','builtin:q3'];
    final first=schedule.assign(day:'2026-12-28',coordinator:true,eligible:pool,
      verifiedPoolDigest:digest,pickIndex:(n)=>n-1);
    expect(schedule.assigned,isEmpty);
    expect(first.assignment.questionId,pool.last);
    schedule=DailySchedule.fromJson(first.next.toJson());
    final again=schedule.assign(day:'2026-12-28',coordinator:true,eligible:pool,
      verifiedPoolDigest:digest,pickIndex:(_)=>0);
    expect(again.assignment.questionId,first.assignment.questionId);
    final second=schedule.assign(day:'2026-12-29',coordinator:true,eligible:pool,
      verifiedPoolDigest:digest,pickIndex:(_)=>0);
    final third=second.next.assign(day:'2026-12-30',coordinator:true,eligible:pool,
      verifiedPoolDigest:digest,pickIndex:(_)=>0);
    expect({first.assignment.questionId,second.assignment.questionId,third.assignment.questionId}.length,3);
    final fourth=third.next.assign(day:'2026-12-31',coordinator:true,eligible:pool,
      verifiedPoolDigest:digest,pickIndex:(_)=>0);
    expect(fourth.next.assigned.length,4);
    expect(fourth.next.cycleUsed.length,1);
    expect(()=>fourth.next.assign(day:'2027-01-01',coordinator:false,eligible:pool,
      verifiedPoolDigest:digest),throwsFormatException);
    expect(()=>fourth.next.assign(day:'2026-12-27',coordinator:true,eligible:pool,
      verifiedPoolDigest:digest),throwsFormatException);
    expect(()=>fourth.next.assign(day:'2026-02-30',coordinator:true,eligible:pool,
      verifiedPoolDigest:digest),throwsFormatException);
  });
}
