// Keep the pinned Material UI.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/couple_shell.dart' show Panel;
import 'package:miau_couple/main.dart';
import 'package:miau_couple/model.dart';
import 'package:miau_couple/shared_link.dart';
import 'package:miau_couple/shared_model.dart';
import 'package:miau_couple/vault.dart';
import 'package:miau_couple/mood_picker.dart';

import 'lan_ui_test.dart' show TestLan;
import 'widget_test.dart' show TestVault, date, screen, tap;
import 'shared_ui_test.dart' show capability, status, revealOnPage, peer, token;

void main() {
  testWidgets('Cartões de humor lado a lado têm o mesmo tamanho', (
    tester,
  ) async {
    screen(tester, const Size(320, 711));
    final vault = TestVault()
      ..raw = (CoupleData()..moods[dayKey(date)] = Mood.happy).encode();
    await tester.pumpWidget(
      MiauCouple(vault: vault, clock: () => date, lan: TestLan()),
    );
    await tester.pumpAndSettle();
    Rect card(String title) => tester.getRect(
      find.ancestor(of: find.text(title), matching: find.byType(Panel)).first,
    );

    final mine = card('Meu humor');
    final peer = card('Meu par');
    expect(mine.right, lessThan(peer.left));
    expect(mine.top, peer.top);
    expect(mine.size, peer.size);
    final cat = find.image(
      const AssetImage('assets/emotions/emotion_happy.png'),
    );
    expect(tester.getSize(cat), const Size.square(72));
    expect(tester.getCenter(cat).dx, closeTo(mine.center.dx, 0.5));
    expect(tester.widget<Text>(find.text('Feliz')).textAlign, TextAlign.center);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final dark in [false, true]) {
    testWidgets(
      'Novo humor começa vazio e cancelar preserva tudo: dark=$dark',
      (tester) async {
        screen(tester, const Size(320, 711), textScale: 2);
        final day = dayKey(date);
        final original = CoupleData()
          ..dark = dark
          ..setMoodEntry(
            day,
            [Mood.sad, Mood.tired],
            note: 'Motivo anterior',
            needs: [MoodNeed.hug, MoodNeed.talk],
          )
          ..moods['2026-12-28'] = Mood.happy;
        final vault = TestVault()..raw = original.encode();
        await tester.pumpWidget(
          MiauCouple(vault: vault, clock: () => date, lan: TestLan()),
        );
        await tester.pumpAndSettle();
        final before = vault.raw;
        final writesBefore = vault.saveAttempts;
        final sheet = find.byType(MoodPickerSheet);
        final save = find.descendant(
          of: sheet,
          matching: find.widgetWithText(FilledButton, 'Salvar humor'),
        );

        Future<void> openFresh() async {
          await revealOnPage(tester, find.text('Meu humor'), delta: 130);
          await tap(tester, find.text('Meu humor'));
          expect(sheet, findsOneWidget);
          expect(find.text('0/3'), findsOneWidget);
          expect(tester.widget<FilledButton>(save).onPressed, isNull);
          expect(
            find.descendant(of: sheet, matching: find.byType(InputChip)),
            findsNothing,
          );
          final note = find.descendant(
            of: sheet,
            matching: find.byType(TextField),
          );
          expect(tester.widget<TextField>(note).controller!.text, isEmpty);
          final needs = tester.widgetList<FilterChip>(
            find.descendant(of: sheet, matching: find.byType(FilterChip)),
          );
          expect(needs.length, MoodNeed.values.length);
          expect(needs.every((chip) => !chip.selected), isTrue);
        }

        await openFresh();
        await tap(tester, find.text('Feliz'));
        await tap(tester, find.text('Cancelar'));
        expect(vault.raw, before);
        expect(vault.saveAttempts, writesBefore);

        await openFresh();
        await tap(tester, find.text('Feliz'));
        expect(vault.raw, before);
        await tap(tester, save);
        final saved = CoupleData.decode(vault.raw!);
        expect(saved.moodsFor(day), [Mood.happy]);
        expect(saved.moodDetails[day], isNull);
        expect(saved.moods['2026-12-28'], Mood.happy);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'Salvar humor explicitamente readota o dia privado na fila Android, sem histórico',
    (tester) async {
      screen(tester, const Size(412, 850));
      const channel = MethodChannel('test/mood-explicit');
      const vaultChannel = MethodChannel('br.com.miauapps.miau_couple/vault');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(vaultChannel, null);
      });
      var raw =
          (CoupleData()
                ..moods[dayKey(date)] = Mood.happy
                ..moods['2026-12-28'] = Mood.sad)
              .encode();
      final changes = <Map<dynamic, dynamic>>[];
      var localWrites = 0;
      messenger.setMockMethodCallHandler(vaultChannel, (call) async {
        if (call.method == 'unlock') return raw;
        if (call.method == 'lock') return null;
        if (call.method == 'save') {
          localWrites++;
          raw = call.arguments as String;
          return null;
        }
        throw StateError('Unexpected vault action');
      });
      final mock = status();
      mock['grants'] = [
        for (final g in (mock['grants'] as List).cast<Map<String, Object>>())
          if (g['category'] == 'MOOD')
            {
              ...g,
              'localAllowed': true,
              'peerAllowed': true,
              'localRevision': 1,
              'peerRevision': 1,
            }
          else
            g,
      ];
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'capabilities':
            return capability(true);
          case 'connection':
            return mock;
          case 'refreshInbox':
            return null;
          case 'takePendingInvite':
            return null;
          case 'reserveRecord':
            return {
              'id': token,
              'category': 'MOOD',
              'source': 'mood:${dayKey(date)}',
            };
          case 'recordProof':
            return {
              'localConsent': 1,
              'peerConsent': 1,
              'localReveal': 0,
              'peerReveal': 0,
            };
          case 'saveAutomatic':
            final args = call.arguments as Map;
            expect(args['expected'], raw);
            final items = (args['changes'] as List).cast<Map>();
            expect(items.length, 1);
            changes.add(Map.of(items.single));
            raw = args['personal'] as String;
            return {'saved': true, 'pendingIntent': false};
        }
        throw StateError('Unexpected shared action ${call.method}');
      });
      await tester.pumpWidget(
        MiauCouple(
          vault: const AndroidVault(),
          clock: () => date,
          lan: TestLan(),
          shared: const SharedLink(channel: channel),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        changes,
        isEmpty,
      ); // opening, loading or consent do not publish history
      await revealOnPage(tester, find.text('Meu humor'), delta: 130);
      await tap(tester, find.text('Meu humor'));
      expect(find.byType(MoodPickerSheet), findsOneWidget);
      final writesBeforeSave = localWrites;
      expect(find.text('0/3'), findsOneWidget);
      await tap(
        tester,
        find.descendant(
          of: find.byType(MoodPickerSheet),
          matching: find.text('Feliz'),
        ),
      );
      await tap(
        tester,
        find.text('Salvar humor'),
      ); // explicitly save same selection
      expect(changes.single['kind'], 'PUBLISH_MOOD');
      expect(changes.single['source'], 'mood:${dayKey(date)}');
      expect(changes.single['payload'], {'day': dayKey(date), 'mood': 'happy'});
      expect(CoupleData.decode(raw).moods['2026-12-28'], Mood.sad);
      expect(localWrites, writesBeforeSave);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Recebimento de edição do mesmo dia atualiza o card, mesmo com a mesma contagem', (tester) async {
    screen(tester, const Size(412,850));
    const channel=MethodChannel('test/mood-receive-revision');
    final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(()=>messenger.setMockMethodCallHandler(channel,null));
    final mock=status();
    mock['grants']=[for(final g in (mock['grants'] as List).cast<Map<String,Object>>())
      if(g['category']=='MOOD') {...g,'localAllowed':true,'peerAllowed':true,'localRevision':1,'peerRevision':1,'received':1} else g];
    int revision=1;
    messenger.setMockMethodCallHandler(channel,(call)async{
      if(call.method=='capabilities')return capability(true);
      if(call.method=='connection')return mock;
      if(call.method=='records')return {'token':peer,'nextOffset':-1,'records':[{
        'id':token,'author':peer,'category':'MOOD','revision':revision,'subject':'',
        'payload':{'day':dayKey(date),'mood':revision==1?'sad':'calm'},
      }]};
      throw StateError('Unexpected shared call');
    });
    final vault=TestVault()..raw=(CoupleData()..moods[dayKey(date)]=Mood.happy).encode();
    await tester.pumpWidget(MiauCouple(vault:vault,clock:()=>date,lan:TestLan(),shared:const SharedLink(channel:channel)));
    await tester.pumpAndSettle();
    await revealOnPage(tester,find.text('Meu par'),delta:130);
    expect(find.text('Triste'),findsOneWidget);
    revision=2;
    await tester.pump(const Duration(seconds:2));
    await tester.pumpAndSettle();
    expect(find.text('Triste'),findsNothing);
    expect(find.text('Tranquilo(a)'),findsOneWidget);
    expect(CoupleData.decode(vault.raw!).moods[dayKey(date)],Mood.happy);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final dark in [false, true]) {
    testWidgets('V2 mood uses compact privacy control: dark=$dark', (
      tester,
    ) async {
      screen(tester, const Size(320, 711), textScale: 2);
      const channel = MethodChannel('test/mood-controls');
      const link = SharedLink(channel: channel);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final mock = status();
      final grants = (mock['grants']! as List).cast<Map<String, Object>>();
      mock['grants'] = [
        for (final raw in grants)
          if (raw['category'] == SharedCategory.mood.wire ||
              raw['category'] == SharedCategory.name.wire)
            {
              ...raw,
              'localAllowed': true,
              'peerAllowed': true,
              'localRevision': 1,
              'peerRevision': 1,
              'received': 1,
            }
          else
            raw,
      ];
      final writes = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'capabilities') return capability(true);
        if (call.method == 'connection') return mock;
        if (call.method == 'records') {
          final category = call.arguments['category'] as String;
          return {
            'token': peer,
            'nextOffset': -1,
            'records': [
              {
                'id': token,
                'author': peer,
                'category': category,
                'revision': 1,
                'subject': '',
                'payload': category == 'NAME'
                    ? {'displayName': 'Nome comprido do par'}
                    : {'day': '2026-12-29', 'mood': 'sad'},
              },
            ],
          };
        }
        writes.add(call.method);
        throw StateError('Unexpected native mutation');
      });
      final vault = TestVault()
        ..raw =
            (CoupleData()
                  ..dark = dark
                  ..moods[dayKey(date)] = Mood.happy)
                .encode();
      await tester.pumpWidget(
        MiauCouple(
          vault: vault,
          clock: () => date,
          lan: TestLan(),
          shared: link,
        ),
      );
      await tester.pumpAndSettle();
      // The ListView builds the pair lazily at 320 dp with 2x text.
      final privacy = find.byTooltip('Conexão e privacidade');
      await revealOnPage(tester, privacy, delta: 130);
      final name = find.text('Nome comprido do par');
      expect(name, findsOneWidget);
      final formatted = MaterialLocalizations.of(
        tester.element(name),
      ).formatCompactDate(DateTime(2026, 12, 29));
      expect(find.text('Meu par • $formatted'), findsOneWidget);
      Rect panel(Finder label) => tester.getRect(
        find.ancestor(of: label, matching: find.byType(Panel)).first,
      );
      final mine = panel(find.text('Meu humor'));
      final partner = panel(name);
      expect(partner.top, greaterThan(mine.bottom));
      expect(mine.size, partner.size);
      expect(
        find.text('Humor autorizado · Wi-Fi desconectado'),
        findsOneWidget,
      );
      expect(find.byTooltip('Compartilhar meu humor'), findsNothing);
      expect(find.text('Compartilhar meu humor'), findsNothing);
      final button = find.ancestor(
        of: privacy,
        matching: find.byType(IconButton),
      );
      expect(button, findsOneWidget);
      expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      expect(tester.widget<IconButton>(button).onPressed, isNotNull);
      expect(writes, isEmpty);
      expect(CoupleData.decode(vault.raw!).moods[dayKey(date)], Mood.happy);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
