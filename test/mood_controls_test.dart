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

import 'lan_ui_test.dart' show TestLan;
import 'widget_test.dart' show TestVault, date, screen;
import 'shared_ui_test.dart' show capability, status, revealOnPage;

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
    expect(tester.takeException(), isNull);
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
          if (raw['category'] == SharedCategory.mood.wire)
            {
              ...raw,
              'localAllowed': true,
              'peerAllowed': true,
              'localRevision': 1,
              'peerRevision': 1,
            }
          else
            raw,
      ];
      final writes = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'capabilities') return capability(true);
        if (call.method == 'connection') return mock;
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
      final privacy = find.byTooltip('Conexão e privacidade');
      await revealOnPage(tester, privacy, delta: 130);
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
