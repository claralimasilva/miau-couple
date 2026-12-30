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

const epoch='141e388e-9ccf-43d6-8016-a9039c3c2787';
const token='a5deec40-8131-4c7e-9fb8-747eb406bd14';
const peer='2222222222222222222222222222222222222222222222222222222222222222';
const own='1111111111111111111111111111111111111111111111111111111111111111';

Map<String,Object> capability(bool enabled)=>{'version':2,'enabled':enabled,
  'resources':enabled?[for(final c in SharedCategory.values)c.wire]:<String>[]};

Map<String,Object> status({bool intimacy=false,bool confirm=false})=>{
  'phase':confirm?'confirm':'offline','message':'','qr':'','matrix':'',
  'code':confirm?'ABCDE 12345':'','confirmationToken':confirm?token:'',
  'sharedTransport':confirm,'pairingPhase':confirm?'NONE':'READY','ready':!confirm,
  'epoch':confirm?'':epoch,'peer':confirm?'':peer,'own':confirm?'':own,
  'dailyCoordinator':!confirm,'reconnectAvailable':!confirm,'reconnectPaused':false,'grants':confirm?<Object>[]:[
    for(final c in SharedCategory.values){
      'category':c.wire,'localAllowed':c==SharedCategory.intimacy&&intimacy,
      'peerAllowed':c==SharedCategory.intimacy,'localRevision':c==SharedCategory.intimacy&&intimacy?1:0,
      'peerRevision':c==SharedCategory.intimacy?1:0,'pending':0,'received':0,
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
  tearDown(()=>messenger.setMockMethodCallHandler(channel,null));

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
    final share=find.widgetWithText(TextButton,'Compartilhar dia');
    await revealOnPage(tester,share);
    final oldShare=tester.widget<TextButton>(share).onPressed!;
    final remove=find.widgetWithText(FilledButton,'Remover registro');
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    expect(remove.hitTestable(),findsOneWidget);
    await tester.tap(remove.hitTestable());
    await tester.pumpAndSettle();
    expect(lookupCount,1);
    expect(tester.widget<TextButton>(share).onPressed,isNull);
    oldShare(); // callback from the previous frame must not acquire a second lease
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

}
