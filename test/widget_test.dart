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
  int exportCount = 0;

  @override
  Future<String?> unlock() async {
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

Future<void> enter(WidgetTester tester, TestVault vault) async {
  await tester.pumpWidget(MiauCouple(vault: vault, clock: () => date));
  await tester.pumpAndSettle();
  await tap(tester, find.text('Desbloquear'));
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
    final handle = tester.ensureSemantics();
    addTearDown(handle.dispose);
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
      final handle = tester.ensureSemantics();
      addTearDown(handle.dispose);
      final vault = TestVault()..offline = true;
      await enter(tester, vault);
      await tap(tester, find.bySemanticsLabel('Perguntas'));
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
      await tester.enterText(
        find.byType(TextFormField).first,
        'fotografia sintetica',
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text('Qual fotografia sintética?'));
      await tester.enterText(find.byType(TextField).last, 'A foto da fixture.');
      await tap(tester, find.text('Salvar resposta'));
      await tap(tester, find.text('Meu histórico'));
      expect(find.text('A foto da fixture.'), findsOneWidget);
      await tap(tester, find.byTooltip('Bloquear cantinho'));
      expect(find.text('A foto da fixture.'), findsNothing);
      expect(vault.open, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await enter(tester, vault);
      await tap(tester, find.bySemanticsLabel('Perguntas'));
      await tap(tester, find.text('Meu histórico'));
      expect(find.text('A foto da fixture.'), findsOneWidget);
    },
  );

  testWidgets(
    'saída em segundo plano bloqueia e exportação exige confirmação explícita',
    (tester) async {
      screen(tester, const Size(360, 800));
      final handle = tester.ensureSemantics();
      addTearDown(handle.dispose);
      final vault = TestVault()..offline = true;
      await enter(tester, vault);
      await tap(tester, find.bySemanticsLabel('Nós'));
      final export = find.text('Exportar cópia criptografada');
      await tester.scrollUntilVisible(export, 300);
      await tap(tester, export);
      final save = find.widgetWithText(FilledButton, 'Escolher onde salvar');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tap(tester, find.text('Guardei o código'));
      await tap(tester, save);
      expect(vault.exportCount, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pumpAndSettle();
      expect(vault.open, isFalse);
      expect(find.text('Desbloquear'), findsOneWidget);
      expect(find.text('Código da cópia'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    },
  );
}
