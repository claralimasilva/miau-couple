import 'dart:async';

// Keep the pinned Material UI.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/main.dart';
import 'package:miau_couple/model.dart';
import 'package:miau_couple/shared_link.dart';
import 'package:miau_couple/shared_model.dart';
import 'package:miau_couple/shared_pair_panel.dart';

import 'lan_ui_test.dart' show TestLan;
import 'widget_test.dart' show TestVault,date,screen,tap;
import 'package:miau_couple/lan_panel.dart' show LanPanelLaunch;

class PairScanner extends TestLan {
  String? scanResult;
  @override
  Future<bool> requestCamera()async=>true;
  @override
  Future<String?> takeScan()async{
    final next=scanResult;
    scanResult=null;
    return next;
  }
}

const epoch='141e388e-9ccf-43d6-8016-a9039c3c2787';
const token='a5deec40-8131-4c7e-9fb8-747eb406bd14';
const peer='2222222222222222222222222222222222222222222222222222222222222222';
const own='1111111111111111111111111111111111111111111111111111111111111111';

Map<String,Object> capability(bool enabled)=>{'version':2,'enabled':enabled,
  'resources':enabled?[for(final c in SharedCategory.values)c.wire]:<String>[]};

Map<String,Object> status({bool intimacy=false,bool confirm=false,bool answerLocal=false,bool answerPeer=false,int memoryReceived=0,bool memoryRevoked=false})=>{
  'phase':confirm?'confirm':'offline','message':'','qr':'','matrix':'',
  'code':confirm?'ABCDE 12345':'','confirmationToken':confirm?token:'',
  'sharedTransport':confirm,'pairingPhase':confirm?'NONE':'READY','ready':!confirm,
  'epoch':confirm?'':epoch,'peer':confirm?'':peer,'own':confirm?'':own,
  'dailyCoordinator':!confirm,'reconnectAvailable':!confirm,'reconnectPaused':false,'grants':confirm?<Object>[]:[
    for(final c in SharedCategory.values){
      'category':c.wire,
      'localAllowed':c==SharedCategory.intimacy?intimacy:c==SharedCategory.answer?answerLocal:c==SharedCategory.memory?memoryReceived>0:false,
      'peerAllowed':c==SharedCategory.intimacy||c==SharedCategory.answer&&answerPeer||c==SharedCategory.memory&&(memoryReceived>0||memoryRevoked),
      'localRevision':c==SharedCategory.memory&&memoryRevoked?2:(c==SharedCategory.intimacy&&intimacy||c==SharedCategory.answer&&answerLocal||c==SharedCategory.memory&&memoryReceived>0)?1:0,
      'peerRevision':(c==SharedCategory.intimacy||c==SharedCategory.answer&&answerPeer||c==SharedCategory.memory&&(memoryReceived>0||memoryRevoked))?1:0,
      'pending':0,'received':c==SharedCategory.memory?memoryReceived:0,
    },
  ],
};

// The outer ListView owns the tested page's vertical scrolling. Its own
// Scrollable is visited before descendants such as the QR TextField,
// SelectableText or the calendar's non-scrollable GridView.
Future<void> revealOnPage(WidgetTester tester,Finder target,{double delta=220}) async {
  final page=find.byType(ListView);
  expect(page,findsOneWidget);
  final scrollable=find.descendant(of:page,matching:find.byType(Scrollable)).first;
  expect(tester.widget<Scrollable>(scrollable).axisDirection,AxisDirection.down);
  await tester.scrollUntilVisible(target,delta,scrollable:scrollable);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  expect(target.hitTestable(),findsOneWidget);
}

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel=MethodChannel('test/shared-ui-v2');
  const link=SharedLink(channel:channel);
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const transport=MethodChannel('br.com.miauapps.miau_couple/background');
  final backgroundCalls=<MethodCall>[];
  setUp((){
    backgroundCalls.clear();
    messenger.setMockMethodCallHandler(transport,(call)async{
      backgroundCalls.add(call);
      if(call.method=='status')return 'off';
      throw StateError('Background session requires explicit consent');
    });
  });
  tearDown((){
    messenger.setMockMethodCallHandler(channel,null);
    messenger.setMockMethodCallHandler(transport,null);
    for(final call in backgroundCalls){
      expect(call.method,'status');
      expect(call.arguments,{'epoch':epoch,'peer':peer});
    }
  });

  testWidgets('internet requires explicit choice, supports stop and never asks for IP',(tester) async {
    screen(tester,const Size(412,892));
    final actions=<String>[];
    var enabled=false;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return status();
      throw StateError('Unexpected shared mutation');
    });
    messenger.setMockMethodCallHandler(transport,(call)async{
      if(call.method=='status')return enabled?'internet':'off';
      actions.add(call.method);
      if(call.method=='permission')return true;
      if(call.method=='start'){
        expect(call.arguments,{'epoch':epoch,'peer':peer,'host':'internet'});
        enabled=true;
        return true;
      }
      if(call.method=='stop'){enabled=false;return 'off';}
      throw StateError('Unknown transport method');
    });
    await tester.pumpWidget(MaterialApp(home:SharedPairPanel(link:link,camera:TestLan(),current:()=>true)));
    await tester.pumpAndSettle();
    final start=find.text('Ativar sincronização');
    await revealOnPage(tester,start);
    await tap(tester,start);
    expect(actions,isEmpty);
    expect(find.textContaining('48 horas'),findsOneWidget);
    expect(find.textContaining('VPN'),findsNothing);
    await tap(tester,find.text('Usar internet'));
    await tester.pumpAndSettle();
    expect(actions,['permission','start']);
    final stop=find.text('Parar sincronização');
    await revealOnPage(tester,stop);
    await tap(tester,stop);
    await tester.pumpAndSettle();
    expect(actions,['permission','start','stop']);
    expect(enabled,isFalse);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('legacy push repair explains QR renewal without removing pair', (tester) async {
    screen(tester,const Size(320,711),textScale:2);
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return status();
      throw StateError('No automatic shared mutation');
    });
    messenger.setMockMethodCallHandler(transport,(call)async{
      backgroundCalls.add(call);
      if(call.method=='status')return 'internetPushRepair';
      throw StateError('No automatic background mutation');
    });
    await tester.pumpWidget(MaterialApp(home:SharedPairPanel(
      link:link,camera:TestLan(),current:()=>true,
    )));
    await tester.pumpAndSettle();
    final message=find.textContaining('este vínculo precisa atualizar');
    await revealOnPage(tester,message,delta:130);
    expect(find.textContaining('Não removam o vínculo'),findsOneWidget);
    expect(find.text('Parar sincronização'),findsOneWidget);
    expect(backgroundCalls.every((call)=>call.method=='status'),isTrue);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('native OFF keeps the existing ordinary app and never opens v2', (tester) async {
    screen(tester,const Size(320,711),textScale:2);
    final calls=<String>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      calls.add(call.method);
      if(call.method=='capabilities')return capability(false);
      throw StateError('Shared action while disabled');
    });
    final vault=TestVault()..raw=(CoupleData()..start='2020-01-01').encode();
    await tester.pumpWidget(MiauCouple(vault:vault,clock:()=>date,lan:TestLan(),shared:link));
    await tester.pumpAndSettle();
    expect(find.text('Meu humor'),findsOneWidget);
    expect(calls,['capabilities']);
    expect(backgroundCalls,isEmpty);
    expect(find.byType(SharedPairPanel),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('category consent shows exact state and sends one CAS at 320dp/2x', (tester) async {
    screen(tester,const Size(320,711),textScale:2);
    var enabled=false;
    final actions=<MethodCall>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return status(intimacy:enabled);
      actions.add(call);
      if(call.method=='allow'){enabled=true;return null;}
      throw StateError('Unexpected action');
    });
    await tester.pumpWidget(MaterialApp(home:SharedPairPanel(
      link:link,camera:TestLan(),current:()=>true,onboarding:true,
    )));
    await tester.pumpAndSettle();
    expect(backgroundCalls,isNotEmpty);
    final tile=find.widgetWithText(SwitchListTile,'Registros íntimos');
    await revealOnPage(tester,tile,delta:250);
    await tap(tester,tile);
    await tester.pumpAndSettle();
    expect(find.text('Autorizar Registros íntimos?'),findsOneWidget);
    await tap(tester,find.widgetWithText(FilledButton,'Autorizar'));
    await tester.pumpAndSettle();
    expect(actions.single.method,'allow');
    expect(actions.single.arguments,{'epoch':epoch,'peer':peer,'selection':{
      'INTIMACY':{'allowed':true,'localRevision':0,'peerRevision':1},
    }});
    expect(tester.widget<SwitchListTile>(tile).value,isTrue);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('QR guest saves only the profile and opens scanner without date entry',(tester)async{
    screen(tester,const Size(360,800));
    final camera=PairScanner();
    final vault=TestVault()..raw=(CoupleData.fresh()..welcomeStep=WelcomeStep.profile).encode();
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return {...status(confirm:true),'phase':'offline','code':'','confirmationToken':''};
      throw StateError('Unexpected operation');
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,(call)async=>call.method=='create'?1:null);
    addTearDown(()=>messenger.setMockMethodCallHandler(SystemChannels.platform_views,null));
    await tester.pumpWidget(MiauCouple(vault:vault,clock:()=>date,lan:camera,shared:link));
    await tester.pumpAndSettle();
    await tap(tester,find.text('Entrar com o QR do meu par'));
    expect(find.byType(AndroidView),findsOneWidget);
    expect(find.text('A história de vocês'),findsNothing);
    expect(CoupleData.decode(vault.raw!).start,isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('received dates drive guest counters until revocation without overwriting the vault',(tester)async{
    screen(tester,const Size(412,892));
    final vault=TestVault()..raw=CoupleData().encode();
    final mock=status();
    final grants=(mock['grants']! as List).cast<Map<String,Object>>();
    mock['grants']=[for(final row in grants)if(row['category']=='DATES')
      {...row,'localAllowed':true,'peerAllowed':true,'localRevision':1,'peerRevision':1,'received':1}
      else row];
    var allowed=true;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return allowed?mock:status();
      if(call.method=='records')return {'token':peer,'nextOffset':-1,'records':[{
        'id':token,'author':peer,'category':'DATES','revision':1,'subject':'',
        'payload':{'mode':'marriage','start':'2020-01-01','wedding':'2024-02-29'},
      }]};
      throw StateError('Unexpected operation');
    });
    await tester.pumpWidget(MiauCouple(vault:vault,clock:()=>date,lan:TestLan(),shared:link));
    await tester.pumpAndSettle();
    expect(find.text('${daysTogether("2024-02-29",date)} dias de casamento'),findsOneWidget);
    expect(CoupleData.decode(vault.raw!).start,isNull);
    allowed=false;
    await tester.pump(const Duration(seconds:1));
    await tester.pumpAndSettle();
    expect(find.textContaining('dias de casamento'),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for(final success in [true,false]){
    testWidgets('QR v2 stays on progress until confirmation or explicit failure ($success)',(tester)async{
      screen(tester,const Size(360,800));
      final camera=PairScanner();
      const qr='miau-duo-v1:$peer:$token:$own';
      final calls=<Object?>[];
      var phase='offline';
      messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (call)async{
          if(call.method=='create')return 1;
          if(call.method=='resize')return {'width':call.arguments['width'],'height':call.arguments['height']};
          return null;
        });
      addTearDown(()=>messenger.setMockMethodCallHandler(SystemChannels.platform_views,null));
      messenger.setMockMethodCallHandler(channel,(call)async{
        if(call.method=='capabilities')return capability(true);
        if(call.method=='connection'){
          if(phase=='confirm')return status(confirm:true);
          return {...status(confirm:true),'phase':phase,'code':'','confirmationToken':'',
            'message':phase=='error'?'O celular não respondeu.':''};
        }
        if(call.method=='connect'){calls.add(call.arguments);phase='starting';return null;}
        throw StateError('Unexpected action ${call.method}');
      });
      await tester.pumpWidget(MaterialApp(home:SharedPairPanel(
        link:link,camera:camera,current:()=>true,launch:LanPanelLaunch.scan,onboarding:true)));
      await tester.pumpAndSettle();
      expect(find.byType(AndroidView),findsOneWidget);
      camera.scanResult='unrelated';
      await tester.pump(const Duration(milliseconds:450));
      await tester.pump();
      expect(calls,isEmpty);
      camera.scanResult=qr;
      await tester.pump(const Duration(milliseconds:450));
      await tester.pump();
      await tester.pump(const Duration(milliseconds:500));
      await tester.pump();
      await tester.pump();
      expect(calls,[{'qr':qr}]);
      expect(find.text('Conectando ao outro celular'),findsOneWidget);
      expect(find.text('Ler QR do meu par'),findsNothing);
      phase=success?'confirm':'error';
      await tester.pump(const Duration(seconds:1));
      await tester.pumpAndSettle();
      expect(find.text(success?'Os códigos são iguais?':'O celular não respondeu.'),findsOneWidget);
      if(!success)expect(find.text('Ler novo QR'),findsOneWidget);
      expect(find.text('Ler QR do meu par'),findsNothing);
      expect(calls,hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('v2 confirms exact displayed token and code, not a bare click', (tester) async {
    screen(tester,const Size(320,711),textScale:2);
    final calls=<MethodCall>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return status(confirm:true);
      calls.add(call);return null;
    });
    await tester.pumpWidget(MaterialApp(home:SharedPairPanel(
      link:link,camera:TestLan(),current:()=>true,
    )));
    await tester.pumpAndSettle();
    expect(SharedConnection.decode(status(confirm:true)).displayedProof,'$token:ABCDE 12345');
    final code=find.byWidgetPredicate((widget)=>widget is SelectableText&&widget.data=='ABCDE 12345');
    await revealOnPage(tester,code);
    final button=find.widgetWithText(FilledButton,'Os códigos são iguais');
    await revealOnPage(tester,button);
    await tap(tester,button);
    expect(calls.single.method,'confirm');
    expect(calls.single.arguments,{'proof':'$token:ABCDE 12345'});
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('new answer grant places one explicit automatic reveal confirmation in context',(tester) async {
    screen(tester,const Size(320,711),textScale:2);
    var local=false,automatic=false;
    final actions=<MethodCall>[];
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return status(answerLocal:local,answerPeer:true);
      if(call.method=='autoAnswerState')return {
        'allowed':automatic,'revision':automatic?1:0,'localConsent':1,'peerConsent':1,'waiting':0,
      };
      actions.add(call);
      if(call.method=='allow'){local=true;return null;}
      if(call.method=='selectAutoAnswers'){automatic=true;return null;}
      throw StateError('Unexpected answer action');
    });
    await tester.pumpWidget(MaterialApp(home:SharedPairPanel(link:link,camera:TestLan(),current:()=>true)));
    await tester.pumpAndSettle();
    final answers=find.widgetWithText(SwitchListTile,'Respostas');
    await revealOnPage(tester,answers);
    await tap(tester,answers);
    expect(find.text('Autorizar Respostas?'),findsOneWidget);
    await tap(tester,find.widgetWithText(FilledButton,'Autorizar'));
    expect(actions.single.method,'allow');
    expect(find.text('Revelar novas respostas quando os dois responderem?'),findsOneWidget);
    expect(find.textContaining('já autorizou individualmente esta pergunta'),findsOneWidget);
    expect(find.textContaining('continua valendo até revogar Respostas'),findsOneWidget);
    expect(automatic,isFalse);
    await tap(tester,find.widgetWithText(FilledButton,'Autorizar novas respostas'));
    expect(actions.length,2);
    expect(actions.last.method,'selectAutoAnswers');
    expect(actions.last.arguments,{'epoch':epoch,'peer':peer,'expectedAllowed':false,
      'expectedRevision':0,'localConsent':1,'peerConsent':1,'enabled':true});
    final preference=find.widgetWithText(SwitchListTile,'Revelar novas respostas quando os dois responderem');
    await revealOnPage(tester,preference);
    expect(tester.widget<SwitchListTile>(preference).value,isTrue);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Memória mostra curtida e comentário do par sem cartões extras',(tester) async {
    screen(tester,const Size(360,800));
    final data=CoupleData()..start='2020-01-01';
    data.entries.add(Entry(data.newId(),ItemKind.memory,'Nosso passeio','',dayKey(date)));
    final vault=TestVault()..raw=data.encode();
    var allowed=true;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return status(memoryReceived:allowed?2:0,memoryRevoked:!allowed);
      if(call.method=='records'){
        final firstOnly=call.arguments['limit']==1;
        return {'token':peer,'nextOffset':firstOnly?1:-1,'records':[
          for(final like in [true,if(!firstOnly)false]) {
            'id':like?token:epoch,'author':peer,'category':'MEMORY','revision':1,
            'subject':'entry:${data.entries.single.id}',
            'payload':{'title':'$memoryReactionTag$token','note':like?'':'Foi um dia lindo!',
              'day':'','done':like,'listCategory':'general'},
          },
        ]};
      }
      throw StateError('Leitura não deve gravar dados');
    });
    await tester.pumpWidget(MiauCouple(vault:vault,clock:()=>date,lan:TestLan(),shared:link));
    await tester.pumpAndSettle();
    await tap(tester,find.bySemanticsLabel('Memórias'));
    await tester.pump(const Duration(seconds:1));
    await tester.pumpAndSettle();
    final card=find.byKey(ValueKey('entry:${data.entries.single.id}'));
    for(final text in ['Seu par curtiu esta memória','Foi um dia lindo!']){
      expect(find.descendant(of:card,matching:find.text(text)),findsOneWidget);
    }
    expect(find.textContaining(memoryReactionTag),findsNothing);
    expect(find.text('Do meu par'),findsNothing);
    allowed=false;
    await tester.pump(const Duration(seconds:1));
    await tester.pumpAndSettle();
    expect(find.text('Foi um dia lindo!'),findsNothing);
    expect(CoupleData.decode(vault.raw!).entries.length,1);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('confirmed peer memory is inline, read-only, never local history',(tester) async {
    screen(tester,const Size(320,711),textScale:2);
    final data=CoupleData()..start='2020-01-01';
    final vault=TestVault()..raw=data.encode();
    var received=1,reads=0;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return status(memoryReceived:received,memoryRevoked:received==0);
      if(call.method=='records'){
        reads++;
        expect((call.arguments as Map)['category'],'MEMORY');
        return {'token':'3'.padLeft(64,'3'),'nextOffset':-1,'records':[{
          'id':token,'author':peer,'category':'MEMORY','revision':1,'subject':'',
          'payload':{'title':'Memória recebida','note':'Nota do par','day':dayKey(date),'done':false,'listCategory':'general'},
        }]};
      }
      throw StateError('Inline projection should not send or import');
    });
    await tester.pumpWidget(MiauCouple(vault:vault,clock:()=>date,lan:TestLan(),shared:link));
    await tester.pumpAndSettle();
    await tap(tester,find.bySemanticsLabel('Memórias'));
    await tester.pump(const Duration(seconds:1));
    await tester.pumpAndSettle();
    final memory=find.text('Memória recebida');
    final page=find.byType(ListView);
    final scrollable=find.descendant(of:page,matching:find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(memory,220,scrollable:scrollable);
    await tester.ensureVisible(memory);
    await tester.pumpAndSettle();
    expect(memory,findsOneWidget);
    expect(tester.getRect(memory).overlaps(const Rect.fromLTWH(0,0,320,711)),isTrue);
    expect(find.text('Do meu par'),findsOneWidget);
    expect(find.text('Nota do par'),findsOneWidget);
    final before=reads;
    await tester.tap(find.bySemanticsLabel('Início'));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Memórias'));
    await tester.pump();
    expect(memory,findsOneWidget);
    expect(reads,before);
    expect(CoupleData.decode(vault.raw!).entries,isEmpty);
    expect(find.text('Compartilhar'),findsNothing);
    received=0;
    await tester.pump(const Duration(seconds:1));
    await tester.pumpAndSettle();
    expect(find.text('Memória recebida'),findsNothing);
    expect(CoupleData.decode(vault.raw!).entries,isEmpty);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('solo daily is random without replacement, persists exact day and text', (){
    var data=CoupleData()..mode=RelationshipMode.together;
    final first=data.ensureSoloDaily(DateTime(2026,12,28),choose:(n)=>n-1);
    data=CoupleData.decode(data.encode());
    final again=data.ensureSoloDaily(DateTime(2026,12,28),choose:(_)=>throw StateError('reroll'));
    expect(again.id,first.id);
    expect(again.text,first.text);
    final second=data.ensureSoloDaily(DateTime(2026,12,29),choose:(_)=>0);
    expect(second.id,isNot(first.id));
    expect(data.soloCycleUsed.length,2);
    expect(data.soloQuestions.length,2);
    data.mode=RelationshipMode.marriage;
    final third=data.ensureSoloDaily(DateTime(2026,12,30),choose:(_)=>0);
    expect({first.id,second.id,third.id}.length,3);
    expect(CoupleData.decode(data.encode()).soloCycleUsed.length,3);
  });

  testWidgets('intimate removal holds the UI lease and rechecks an absent reservation', (tester) async {
    screen(tester,const Size(360,800));
    final data=CoupleData()..start='2020-01-01';
    data.intimateDays.add(dayKey(date));
    final vault=TestVault()..raw=data.encode();
    final firstLookup=Completer<Object?>();
    final actions=<String>[];
    var lookupCount=0;
    var externallyReserved=false;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return status(intimacy:true);
      actions.add(call.method);
      if(call.method=='lookupRecord'){
        lookupCount++;
        if(lookupCount==1)return firstLookup.future;
        return externallyReserved
          ?{'found':true,'id':token,'category':'INTIMACY','source':'intimacy:${dayKey(date)}'}
          :{'found':false};
      }
      throw StateError('No native share or tombstone should be issued');
    });
    await tester.pumpWidget(MiauCouple(vault:vault,clock:()=>date,lan:TestLan(),shared:link));
    await tester.pumpAndSettle();
    await tap(tester,find.bySemanticsLabel('Calendário'));
    final add=find.ancestor(of:find.text('Adicionar evento'),matching:find.byWidgetPredicate((w)=>w is FilledButton));
    await revealOnPage(tester,add);
    final oldAdd=tester.widget<FilledButton>(add).onPressed!;
    expect(find.text('Compartilhar dia'),findsNothing);
    final remove=find.widgetWithText(FilledButton,'Remover registro');
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    expect(remove.hitTestable(),findsOneWidget);
    await tester.tap(remove.hitTestable());
    await tester.pumpAndSettle();
    expect(lookupCount,1);
    final scrollable=find.descendant(of:find.byType(ListView),matching:find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(add,220,scrollable:scrollable);
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(add).onPressed,isNull);
    oldAdd(); // callback from the previous frame must not start another local mutation
    await tester.pump();
    expect(actions,['lookupRecord']);
    firstLookup.complete({'found':false});
    await tester.pumpAndSettle();
    expect(find.text('Remover registro deste dia?'),findsOneWidget);
    externallyReserved=true;
    await tap(tester,find.widgetWithText(FilledButton,'Remover'));
    await tester.pumpAndSettle();
    expect(lookupCount,2);
    expect(actions,['lookupRecord','lookupRecord']);
    expect(CoupleData.decode(vault.raw!).intimateDays,{dayKey(date)});
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('inviteLinkFromQr and normalizeInviteInput support QR, deep link, and pasted messages',(){
    const qr='miau-duo-v1:$peer:$token:$own';
    const expectedLink='miau-duo://conectar/$peer/$token/$own';
    expect(inviteLinkFromQr(qr),expectedLink);
    expect(inviteLinkFromQr(expectedLink),expectedLink);
    expect(inviteLinkFromQr('$expectedLink/'),expectedLink);
    expect(inviteLinkFromQr('invalid'),isNull);
    expect(normalizeInviteInput('Oi! Clique: $expectedLink agora'),expectedLink);
    expect(normalizeInviteInput('  $qr  '),qr);
    expect(normalizeInviteInput('miau-duo://conectar/curto/demais'),isNull);
  });

  testWidgets('SharedPairPanel shows clickable link alongside QR and triggers shareInviteLink',(tester)async{
    screen(tester,const Size(360,800));
    const qr='miau-duo-v1:$peer:$token:$own';
    const expectedLink='miau-duo://conectar/$peer/$token/$own';
    String? sharedArg;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return {
        ...status(confirm:true),
        'phase':'offering',
        'qr':qr,
        'matrix':List.filled(21*21,'0').join(),
        'code':'',
        'confirmationToken':'',
      };
      if(call.method=='shareInviteLink'){
        sharedArg=(call.arguments as Map)['link'] as String?;
        return true;
      }
      throw StateError('Unexpected action ${call.method}');
    });
    await tester.pumpWidget(MaterialApp(home:SharedPairPanel(
      link:link,camera:TestLan(),current:()=>true,onboarding:true)));
    await tester.pumpAndSettle();
    expect(find.text('Mostre este QR'),findsOneWidget);
    expect(find.text('Ou envie este link'),findsOneWidget);
    expect(find.text(expectedLink),findsOneWidget);
    expect(find.text('Copiar link'),findsOneWidget);
    await tap(tester,find.text('Enviar link'));
    expect(sharedArg,expectedLink);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('welcome intro lets second person join by link, then create profile before entering app',(tester)async{
    screen(tester,const Size(360,800));
    const expectedLink='miau-duo://conectar/$peer/$token/$own';
    final vault=TestVault()..raw=CoupleData.fresh().encode();
    final calls=<Object?>[];
    var paired=false;
    var phase='offline';
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection'){
        if(paired)return status();
        if(phase=='confirm')return status(confirm:true);
        return {...status(confirm:true),'phase':phase,'code':'','confirmationToken':''};
      }
      if(call.method=='connect'){
        calls.add(call.arguments);
        phase='confirm';
        return null;
      }
      if(call.method=='confirm'){
        paired=true;
        phase='offline';
        return null;
      }
      if(call.method=='records'){
        return {'token':peer,'nextOffset':-1,'records':<Object>[]};
      }
      throw StateError('Unexpected action ${call.method}');
    });
    await tester.pumpWidget(MiauCouple(vault:vault,clock:()=>date,lan:TestLan(),shared:link));
    await tester.pumpAndSettle();
    expect(find.text('Um cantinho só de vocês.'),findsOneWidget);
    expect(find.text('Entrar com QR ou link'),findsOneWidget);
    await tap(tester,find.text('Entrar com QR ou link'));
    expect(find.text('Colar link de convite'),findsOneWidget);
    await tap(tester,find.text('Colar link de convite'));
    await tester.enterText(find.byKey(const ValueKey('shared-invite-link-input')),expectedLink);
    await tap(tester,find.widgetWithText(FilledButton,'Conectar'));
    expect(calls,[{'qr':expectedLink}]);
    expect(find.text('Os códigos são iguais?'),findsOneWidget);
    await tap(tester,find.widgetWithText(FilledButton,'Os códigos são iguais'));
    await tester.pumpAndSettle();
    await tap(tester,find.widgetWithText(FilledButton,'Continuar'));
    // Must land on profile creation step, NOT directly inside the app!
    expect(find.text('Como devemos te chamar?'),findsOneWidget);
    expect(find.textContaining('Vínculo confirmado!'),findsOneWidget);
    expect(find.bySemanticsLabel('Início'),findsNothing);
    expect(CoupleData.decode(vault.raw!).welcomeStep,WelcomeStep.profile);
    await tester.enterText(find.byKey(const ValueKey('local-profile:name')),'Bia');
    await tap(tester,find.widgetWithText(FilledButton,'Salvar perfil e entrar'));
    expect(find.bySemanticsLabel('Início'),findsOneWidget);
    final saved=CoupleData.decode(vault.raw!);
    expect(saved.welcomeStep,WelcomeStep.complete);
    expect(saved.profile.name,'Bia');
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

}
