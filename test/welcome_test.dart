// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/lan_link.dart';
import 'package:miau_couple/main.dart';
import 'package:miau_couple/model.dart';

import 'widget_test.dart' show TestVault, date, screen, tap;

const invitation = 'miau-couple-lan-v1:fixture';
const token = 'fixture-attempt';
const code = 'ABCDE 12345';

class WelcomeLan implements LanLink {
  LanStatus value = emptyLanStatus;
  bool cameraEnabled = false;
  int cameraRequests = 0;
  String? scanned;
  final calls = <(String, String?)>[];

  LanStatus state({
    String phase = 'offline',
    bool paired = false,
    String qr = '',
    String matrix = '',
    String confirmation = '',
    String display = '',
  }) => (
    phase: phase,
    message: '',
    qr: qr,
    matrix: matrix,
    code: display,
    confirmationToken: confirmation,
    paired: paired,
    pending: false,
    peerMood: null,
    receivedAt: 0,
    receivedSequence: 0,
  );

  @override
  Future<LanStatus> status() async => value;

  @override
  Future<void> action(String method, [String? argument]) async {
    calls.add((method, argument));
    switch (method) {
      case 'invite':
        value = state(
          phase: 'offering',
          qr: invitation,
          matrix: List.filled(21 * 21, '0').join(),
        );
      case 'connect':
        expect(argument, invitation);
        value = state(phase: 'confirm', confirmation: token, display: code);
      case 'confirm':
        expect(value.phase, 'confirm');
        expect(argument, '$token:$code');
        // Simulate confirmation by both native peers. Real TLS and the gate
        // remain covered by native tests, not by this widget fixture.
        value = state(phase: 'connected', paired: true);
      case 'cancel':
        value = state(paired: value.paired);
      default:
        fail('Unexpected LAN action during welcome: $method');
    }
  }

  @override
  Future<bool> requestCamera() async {
    cameraRequests++;
    return cameraEnabled;
  }

  @override
  Future<String?> takeScan() async {
    final result = scanned;
    scanned = null;
    return result;
  }
}

Future<void> openApp(
  WidgetTester tester,
  TestVault vault,
  WelcomeLan link,
) async {
  await tester.pumpWidget(
    MiauCouple(vault: vault, clock: () => date, lan: link),
  );
  await tester.pumpAndSettle();
  expect(vault.open, isTrue);
}

Finder profileField(String name) => find.byKey(ValueKey('local-profile:$name'));

Future<void> fillProfile(
  WidgetTester tester,
  String field,
  String value,
) async {
  final input = profileField(field);
  await tester.ensureVisible(input);
  await tester.pumpAndSettle();
  await tester.enterText(input, value);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'fresh welcome at 320 dp/2x: optional own profile, save failure, skip and reopen',
    (tester) async {
      screen(tester, const Size(320, 711), textScale: 2);
      final vault = TestVault();
      final link = WelcomeLan();
      await openApp(tester, vault, link);
      expect(vault.unlockAttempts, 1);
      expect(find.text('Um cantinho só de vocês.'), findsOneWidget);
      expect(find.bySemanticsLabel('Início'), findsNothing);
      await tap(tester, find.text('Começar'));
      expect(CoupleData.decode(vault.raw!).welcomeStep, WelcomeStep.profile);
      await fillProfile(tester, 'name', 'Pessoa de fixture');
      await fillProfile(tester, 'pronouns', 'elu/delu');
      await fillProfile(tester, 'gender', 'autodescrição de fixture');
      await tap(tester, find.byTooltip('Escolher Gênero (opcional)'));
      await tap(tester, find.text('Prefiro não informar'));
      expect(
        tester.widget<TextField>(profileField('gender')).controller!.text,
        isEmpty,
      );
      await fillProfile(tester, 'orientation', 'autodescrição livre');
      final lastCommitted = vault.raw;
      vault.failSave = true;
      await tap(tester, find.text('Continuar'));
      expect(vault.raw, lastCommitted);
      expect(find.text('Pessoa de fixture'), findsOneWidget);
      expect(
        find.text('Não foi possível salvar. Seus dados continuam aqui.'),
        findsOneWidget,
      );
      vault.failSave = false;
      await tap(tester, find.text('Continuar'));
      expect(find.text('A história de vocês'), findsOneWidget);
      final stored = CoupleData.decode(vault.raw!);
      expect(stored.profile.name, 'Pessoa de fixture');
      expect(stored.profile.pronouns, 'elu/delu');
      expect(stored.profile.gender, '');
      expect(stored.profile.orientation, 'autodescrição livre');
      await tap(tester, find.text('Casamento'));
      expect(find.text('Namoro'), findsNothing);
      expect(find.text('Juntos'), findsNothing);
      expect(find.text('Alterar'), findsOneWidget);
      expect(find.text('Definir data de início'), findsOneWidget);
      final wedding = find.widgetWithText(
        OutlinedButton,
        'Definir data de casamento',
      );
      expect(tester.widget<OutlinedButton>(wedding).onPressed, isNull);
      await tap(tester, find.text('Continuar'));
      expect(CoupleData.decode(vault.raw!).mode, RelationshipMode.marriage);
      expect(find.text('Vamos conectar vocês?'), findsOneWidget);
      expect(find.bySemanticsLabel('Início'), findsNothing);
      await tap(tester, find.text('Conectar depois'));
      expect(find.bySemanticsLabel('Início'), findsOneWidget);
      final completed = CoupleData.decode(vault.raw!);
      expect(completed.welcomeStep, WelcomeStep.complete);
      expect(completed.start, isNull);
      expect(completed.wedding, isNull);
      expect(completed.profile.toJson(), stored.profile.toJson());
      expect(link.calls, isEmpty);
      expect(find.text('Olá, Pessoa de fixture!'), findsOneWidget);
      await tap(tester, find.byTooltip('Bloquear cantinho'));
      expect(vault.open, isFalse);
      expect(find.text('Olá, Pessoa de fixture!'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await openApp(tester, vault, link);
      expect(find.text('Um cantinho só de vocês.'), findsNothing);
      expect(find.text('Olá, Pessoa de fixture!'), findsOneWidget);
      expect(link.calls, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'resumed relationship keeps two dates and editable local profile',
    (tester) async {
      screen(tester, const Size(360, 800));
      final initial = CoupleData.fresh()
        ..welcomeStep = WelcomeStep.relationship
        ..mode = RelationshipMode.marriage
        ..start = '2026-12-25'
        ..wedding = '2026-12-28'
        ..profile = const LocalProfile(name: 'Fixture');
      final vault = TestVault()..raw = initial.encode();
      final link = WelcomeLan();
      await openApp(tester, vault, link);
      expect(find.text('Juntos desde 25/12/2026'), findsOneWidget);
      expect(find.text('Casamento desde 28/12/2026'), findsOneWidget);
      expect(find.text('Namoro'), findsNothing);
      await tap(tester, find.text('Alterar'));
      expect(find.text('Juntos'), findsOneWidget);
      await tap(tester, find.text('Namoro'));
      expect(find.text('Juntos'), findsNothing);
      expect(find.text('Casamento'), findsNothing);
      expect(find.text('Casamento desde 28/12/2026'), findsNothing);
      await tap(tester, find.text('Continuar'));
      await tap(tester, find.text('Conectar depois'));
      final saved = CoupleData.decode(vault.raw!);
      expect(saved.mode, RelationshipMode.dating);
      expect(saved.start, initial.start);
      expect(saved.wedding, initial.wedding);
      expect(saved.profile.name, 'Fixture');
      expect(link.calls, isEmpty);

      await tap(tester, find.bySemanticsLabel('Nós'));
      final edit = find.text('Editar meu perfil');
      await tester.scrollUntilVisible(edit, 250);
      await tap(tester, edit);
      await fillProfile(tester, 'gender', 'identidade livre');
      await tap(tester, find.text('Salvar meu perfil'));
      expect(CoupleData.decode(vault.raw!).profile.gender, 'identidade livre');
      expect(link.calls, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'welcome invites, cancels, camera fallback and mutual confirmation',
    (tester) async {
      screen(tester, const Size(320, 711), textScale: 2);
      final initial = CoupleData.fresh()
        ..welcomeStep = WelcomeStep.connect
        ..profile = const LocalProfile(
          name: 'Somente local',
          gender: 'Campo privado',
          orientation: 'Outra descrição privada',
        );
      final vault = TestVault()..raw = initial.encode();
      final link = WelcomeLan();
      await openApp(tester, vault, link);
      await tap(tester, find.text('Gerar QR neste celular'));
      expect(link.calls, [('invite', null)]);
      expect(
        find.bySemanticsLabel('QR de conexão válido por dois minutos'),
        findsOneWidget,
      );
      expect(find.text('Mostre este QR'), findsOneWidget);
      await tap(tester, find.text('Cancelar convite'));
      expect(link.calls.last, ('cancel', null));
      expect(find.text('Vamos conectar vocês?'), findsOneWidget);
      expect(find.bySemanticsLabel('Início'), findsNothing);
      expect(CoupleData.decode(vault.raw!).welcomeStep, WelcomeStep.connect);
      expect(link.value.paired, isFalse);

      await tap(tester, find.text('Escanear QR do outro celular'));
      expect(link.cameraRequests, 1);
      expect(
        find.text(
          'A câmera não está disponível. Você pode colar o código de conexão.',
        ),
        findsOneWidget,
      );
      final codeField = find.widgetWithText(
        TextField,
        'Ou cole o código de conexão',
      );
      await tester.ensureVisible(codeField);
      await tester.enterText(codeField, invitation);
      await tap(tester, find.text('Conectar pelo código'));
      expect(link.calls.last, ('connect', invitation));
      expect(find.text(code), findsOneWidget);
      expect(link.value.paired, isFalse);
      await tap(tester, find.text('Os códigos são iguais'));
      expect(link.calls.last, ('confirm', '$token:$code'));
      expect(link.value.paired, isTrue);
      await tap(tester, find.byTooltip('Voltar da conexão'));
      expect(find.text('Vínculo confirmado. Conexão ativa.'), findsOneWidget);
      expect(find.bySemanticsLabel('Início'), findsNothing);
      const official = bool.fromEnvironment('MIAU_COUPLE_OFFICIAL');
      await tap(
        tester,
        find.text(official ? 'Entrar no Miau Duo' : 'Entrar no Miau Couple'),
      );
      expect(CoupleData.decode(vault.raw!).welcomeStep, WelcomeStep.complete);
      expect(find.bySemanticsLabel('Início'), findsOneWidget);
      expect(
        link.calls.map((call) => call.$1),
        everyElement(isIn(['invite', 'cancel', 'connect', 'confirm'])),
      );
      expect(
        link.calls.where((call) => call.$2?.contains('privad') == true),
        isEmpty,
      );
      expect(
        link.calls.where((call) => call.$2?.contains('Somente local') == true),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('scanner back and scan return stay inside first-run flow', (
    tester,
  ) async {
    screen(tester, const Size(360, 800));
    final vault = TestVault()
      ..raw = (CoupleData.fresh()..welcomeStep = WelcomeStep.connect).encode();
    final link = WelcomeLan()..cameraEnabled = true;
    final messenger = tester.binding.defaultBinaryMessenger;
    // Android platform view is simulated; no real camera or external data.
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => call.method == 'create' ? 1 : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
    await openApp(tester, vault, link);
    await tap(tester, find.text('Escanear QR do outro celular'));
    expect(find.byType(AndroidView), findsOneWidget);
    await tap(tester, find.text('Cancelar'));
    expect(link.calls, isEmpty);
    expect(find.text('Conectar meu par'), findsOneWidget);
    expect(CoupleData.decode(vault.raw!).welcomeStep, WelcomeStep.connect);
    await tap(tester, find.text('Ler QR do meu par'));
    link.scanned = invitation;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(link.calls, [('connect', invitation)]);
    expect(find.text(code), findsOneWidget);
    await tap(tester, find.text('Não são iguais · Cancelar'));
    expect(link.value.paired, isFalse);
    expect(find.text('Vamos conectar vocês?'), findsOneWidget);
    expect(find.bySemanticsLabel('Início'), findsNothing);
    await tap(tester, find.text('Gerar QR neste celular'));
    await tap(tester, find.text('Conectar depois'));
    expect(link.calls.last, ('cancel', null));
    expect(CoupleData.decode(vault.raw!).welcomeStep, WelcomeStep.complete);
    expect(find.bySemanticsLabel('Início'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
