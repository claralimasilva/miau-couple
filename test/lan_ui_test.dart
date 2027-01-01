// Keep the pinned Material UI.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/lan_link.dart';
import 'package:miau_couple/lan_panel.dart';
import 'package:miau_couple/main.dart';
import 'package:miau_couple/model.dart';

import 'widget_test.dart' show TestVault, date, screen, tap;

class TestLan implements LanLink {
  LanStatus value = emptyLanStatus;
  final calls = <(String, String?)>[];

  @override
  Future<LanStatus> status() async => value;

  @override
  Future<void> action(String method, [String? value]) async {
    calls.add((method, value));
    if (method == 'shareMood') {
      this.value = (
        phase: 'offline',
        message: 'Humor salvo para envio.',
        qr: '',
        matrix: '',
        code: '',
        confirmationToken: '',
        paired: true,
        pending: true,
        peerMood: Mood.sad,
        receivedAt: date.millisecondsSinceEpoch,
        receivedSequence: 1,
      );
    }
  }

  @override
  Future<bool> requestCamera() async => false;

  @override
  Future<String?> takeScan() async => null;
}

void main() {
  testWidgets(
    'humores separados, sem compartilhamento implícito e fila explícita a 320 dp/2×',
    (tester) async {
      screen(tester, const Size(320, 711), textScale: 2);
      final vault = TestVault()
        ..raw = (CoupleData()..start = '2026-12-25').encode();
      final link = TestLan();
      await tester.pumpWidget(
        MiauCouple(vault: vault, clock: () => date, lan: link),
      );
      await tester.pumpAndSettle();
      expect(find.text('Meu humor'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Registrar humor'), 160);
      await tap(tester, find.text('Registrar humor'));
      await tap(tester, find.text('Feliz'));
      await tap(tester, find.text('Salvar humor'));
      expect(link.calls, isEmpty);
      expect(CoupleData.decode(vault.raw!).moods[dayKey(date)], Mood.happy);
      await tester.scrollUntilVisible(find.text('Meu par'), 150);
      expect(find.text('Sem humor recebido'), findsOneWidget);

      link.value = (
        phase: 'offline',
        message: '',
        qr: '',
        matrix: '',
        code: '',
        confirmationToken: '',
        paired: true,
        pending: false,
        peerMood: Mood.sad,
        receivedAt: date.millisecondsSinceEpoch,
        receivedSequence: 1,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final share = find.byTooltip('Compartilhar meu humor');
      await tester.scrollUntilVisible(share, 150);
      expect(find.text('Triste'), findsOneWidget);
      expect(find.text('Compartilhar meu humor'), findsNothing);
      final shareButton = find.ancestor(
        of: share,
        matching: find.byType(IconButton),
      );
      expect(shareButton, findsOneWidget);
      expect(tester.getSize(shareButton).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(shareButton).height, greaterThanOrEqualTo(48));
      expect(find.byTooltip('Conexão com meu par'), findsOneWidget);
      await tap(tester, share);
      expect(link.calls, [('shareMood', 'happy')]);
      expect(
        find.text('Humor pendente de envio. Abra a conexão Wi-Fi com seu par.'),
        findsOneWidget,
      );
      expect(CoupleData.decode(vault.raw!).moods.values, [Mood.happy]);
      expect(CoupleData.decode(vault.raw!).intimateDays, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('confirmação usa o token e o código que o botão exibiu', (
    tester,
  ) async {
    screen(tester, const Size(320, 711), textScale: 2);
    final link = TestLan();
    LanStatus displayed(String token, String code) => (
      phase: 'confirm',
      message: '',
      qr: '',
      matrix: '',
      code: code,
      confirmationToken: token,
      paired: false,
      pending: false,
      peerMood: null,
      receivedAt: 0,
      receivedSequence: 0,
    );
    final status = ValueNotifier<LanStatus>(
      displayed('attempt-one', 'ABCDE 12345'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LanPairPanel(
            link: link,
            status: status,
            action: (method, [value]) async {
              await link.action(method, value);
              return value ==
                  '${status.value.confirmationToken}:${status.value.code}';
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'Os códigos são iguais');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    final oldClick = tester.widget<FilledButton>(button).onPressed!;
    status.value = displayed('attempt-two', 'FFFFF 98765');
    await tester.pumpAndSettle();
    oldClick();
    await tester.pumpAndSettle();
    expect(link.calls.single, ('confirm', 'attempt-one:ABCDE 12345'));
    // A fresh tap uses the new actual tuple. No bare confirmation.
    await tap(tester, button);
    expect(link.calls.last, ('confirm', 'attempt-two:FFFFF 98765'));
    await tester.pumpWidget(const SizedBox.shrink());
    status.dispose();
  });
}
