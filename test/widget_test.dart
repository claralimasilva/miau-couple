// Keep the existing Material UI on the pinned Flutter 3.50.2 SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/main.dart';
import 'package:miau_couple/model.dart';
import 'package:miau_couple/vault.dart';

class TestVault implements Vault {
  String? raw;
  bool open = false;
  bool failSave = false;
  bool offline = false;
  int saveAttempts = 0;
  int unlockAttempts = 0;
  bool cancelUnlock = false;
  int exportCount = 0;

  @override
  Future<String?> unlock() async {
    unlockAttempts++;
    if (cancelUnlock) {
      throw PlatformException(code: 'CANCELLED', message: 'Desbloqueio cancelado.');
    }
    open = true;
    return raw;
  }

  @override
  Future<void> lock() async => open = false;

  @override
  Future<void> save(String json) async {
    saveAttempts++;
    if (!open || failSave) throw PlatformException(code: 'TEST');
    raw = json;
  }

  @override
  Future<String> recoveryCode() async => 'FixtureDeCodigoDeCopia000000001';

  @override
  Future<bool> export(String code) async {
    expect(open && offline, isTrue);
    exportCount++;
    return true;
  }
}

final date = DateTime(2026, 12, 29, 10);

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.pumpAndSettle();
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder.hitTestable());
  await tester.pumpAndSettle();
}

// The questions header is a lazy SliverList. Return to its controls before
// acting rather than depending on an unrelated mounted TextFormField.
Future<void> revealQuestionHeader(WidgetTester tester, Finder control) async {
  final questions = find.byKey(const PageStorageKey('questions'));
  final scrollable = find
      .descendant(of: questions, matching: find.byType(Scrollable))
      .first;
  expect(scrollable, findsOneWidget);
  if (control.evaluate().isEmpty) {
    await tester.scrollUntilVisible(control, -200, scrollable: scrollable);
  }
  await tester.ensureVisible(control);
  await tester.pumpAndSettle();
  expect(control.hitTestable(), findsOneWidget);
}

Future<void> enter(WidgetTester tester, TestVault vault) async {
  await tester.pumpWidget(MiauCouple(vault: vault, clock: () => date));
  await tester.pumpAndSettle();
  expect(vault.open, isTrue);
  expect(find.text('Desbloquear'), findsNothing);
}

void screen(WidgetTester tester, Size size, {double textScale = 1}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

void main() {
  testWidgets('320 dp claro e escuro, fonte ampliada e calendário separado', (
    tester,
  ) async {
    screen(tester, const Size(320, 711), textScale: 1.35);
    final vault = TestVault()
      ..raw = (CoupleData()..start = '2026-12-25').encode();
    await enter(tester, vault);
    expect(find.text('4').hitTestable(), findsOneWidget);
    expect(find.bySemanticsLabel('Bloquear cantinho'), findsOneWidget);
    await tap(tester, find.byTooltip('Ativar tema escuro'));
    expect(CoupleData.decode(vault.raw!).dark, isTrue);
    await tap(tester, find.bySemanticsLabel('Calendário'));
    expect(find.text('Calendário privado'), findsOneWidget);
    final register = find.text('Registrar dia');
    if (!register.evaluate().any((e) => e.renderObject!.attached)) {
      await tester.scrollUntilVisible(
        register,
        200,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await tap(tester, register);
    expect(CoupleData.decode(vault.raw!).intimateDays, {'2026-12-29'});
    await tap(tester, find.bySemanticsLabel('Início'));
    expect(find.text('Dia registrado'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '20:9 e offline, pergunta personalizada, falha de escrita e reabertura',
    (tester) async {
      screen(tester, const Size(360, 800));
      final vault = TestVault()..offline = true;
      await enter(tester, vault);
      await tap(tester, find.bySemanticsLabel('Perguntas'));
      final library = find.text('100 perguntas');
      await tester.scrollUntilVisible(library, 200);
      await tap(tester, library);
      await tap(tester, find.text('Criar pergunta'));
      await tester.enterText(
        find.byType(TextField).last,
        'Qual fotografia sintética?',
      );
      vault.failSave = true;
      await tap(tester, find.text('Salvar pergunta'));
      expect(vault.saveAttempts, 1);
      expect(vault.raw, isNull);
      expect(
        find.text('O texto continua aqui. Tente salvar novamente.'),
        findsOneWidget,
      );
      expect(find.text('Qual fotografia sintética?'), findsOneWidget);
      vault.failSave = false;
      await tap(tester, find.text('Salvar pergunta'));
      expect(
        CoupleData.decode(vault.raw!).customQuestions.single.text,
        'Qual fotografia sintética?',
      );
      final search = find.byKey(const ValueKey('questions-search'));
      await revealQuestionHeader(tester, search);
      await tester.enterText(search, 'fotografia sintetica');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Qual fotografia sintética?'));
      await tester.enterText(find.byType(TextField).last, 'A foto da fixture.');
      await tap(tester, find.text('Salvar resposta'));
      final history = find.text('Meu histórico');
      await revealQuestionHeader(tester, history);
      await tap(tester, history);
      expect(find.text('A foto da fixture.'), findsOneWidget);
      await tap(tester, find.byTooltip('Bloquear cantinho'));
      expect(find.text('A foto da fixture.'), findsNothing);
      expect(vault.open, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await enter(tester, vault);
      await tap(tester, find.bySemanticsLabel('Perguntas'));
      await tester.scrollUntilVisible(find.text('100 perguntas'), 200);
      await tap(tester, find.text('100 perguntas'));
      await revealQuestionHeader(tester, history);
      await tap(tester, history);
      expect(find.text('A foto da fixture.'), findsOneWidget);
    },
  );

  testWidgets(
    'saída em segundo plano bloqueia e exportação exige confirmação explícita',
    (tester) async {
      screen(tester, const Size(360, 800));
      final vault = TestVault()..offline = true;
      await enter(tester, vault);
      await tap(tester, find.bySemanticsLabel('Nós'));
      final export = find.text('Exportar cópia criptografada');
      await tester.scrollUntilVisible(export, 300);
      await tap(tester, export);
      final recoveryCode = find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            widget.data == 'FixtureDeCodigoDeCopia000000001',
      );
      expect(recoveryCode, findsOneWidget);
      final save = find.widgetWithText(FilledButton, 'Escolher onde salvar');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tap(tester, find.text('Guardei o código'));
      await tap(tester, save);
      expect(vault.exportCount, 1);
      expect(find.text('Código da cópia'), findsNothing);
      expect(recoveryCode, findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pumpAndSettle();
      // Hidden lifecycle suppresses frames, but the vault must close now.
      expect(vault.open, isFalse);
      expect(find.text('Código da cópia'), findsNothing);
      expect(recoveryCode, findsNothing);
      vault.cancelUnlock = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(vault.unlockAttempts, 2);
      expect(find.text('Desbloquear').hitTestable(), findsOneWidget);
      expect(find.text('Código da cópia'), findsNothing);
      expect(recoveryCode, findsNothing);
      expect(vault.open, isFalse);
    },
  );
  testWidgets('initial automatic unlock only once; manual retry after cancel', (
    tester,
  ) async {
    screen(tester, const Size(320, 711), textScale: 2);
    final vault = TestVault()..cancelUnlock = true;
    await tester.pumpWidget(MiauCouple(vault: vault, clock: () => date));
    await tester.pumpAndSettle();
    expect(vault.unlockAttempts, 1);
    expect(vault.open, isFalse);
    expect(find.text('Desbloquear'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(vault.unlockAttempts, 1);
    vault.cancelUnlock = false;
    await tap(tester, find.text('Desbloquear'));
    expect(vault.unlockAttempts, 2);
    expect(vault.open, isTrue);
    await tester.scrollUntilVisible(find.text('Planos e listas'), 250);
    expect(find.text('Planos e listas'), findsOneWidget);
    expect(find.text('Calendário privado'), findsNothing);
    await tap(tester, find.byTooltip('Bloquear cantinho'));
    expect(vault.open, isFalse);
    expect(vault.unlockAttempts, 2);
    expect(find.text('Desbloquear'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('married mode keeps separate real dates', (tester) async {
    screen(tester, const Size(360, 800));
    final vault = TestVault()
      ..raw = (CoupleData()
        ..mode = RelationshipMode.marriage
        ..start = '2026-12-25'
        ..wedding = '2026-12-28').encode();
    await enter(tester, vault);
    expect(find.text('4'), findsOneWidget);
    expect(find.text('1 dia de casamento'), findsOneWidget);
    await tap(tester, find.bySemanticsLabel('Nós'));
    expect(find.text('Juntos desde 25/12/2026'), findsOneWidget);
    expect(find.text('Casados desde 28/12/2026'), findsOneWidget);
    await tap(tester, find.text('Namoro'));
    final restored = CoupleData.decode(vault.raw!);
    expect(restored.start, '2026-12-25');
    expect(restored.wedding, '2026-12-28');
    expect(find.text('Casados desde 28/12/2026'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
