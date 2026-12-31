import 'dart:io';
import 'dart:ui' as ui;

// Same pinned Material API as the app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/main.dart';
import 'package:miau_couple/model.dart';
import 'widget_test.dart' show TestVault, date, enter, screen, tap;

void main() {
  test('contraste do texto nas superfícies e ações dos dois temas', () {
    for (final brightness in Brightness.values) {
      final theme = miauTheme(brightness);
      final c = theme.colorScheme;
      for (final (foreground, background) in [
        (c.onSurface, c.surface),
        (c.onSurfaceVariant, theme.scaffoldBackgroundColor),
        (c.onSurface, c.primaryContainer),
        (c.onSurface, c.secondaryContainer),
        (c.primary, c.primaryContainer),
        (c.primary, theme.scaffoldBackgroundColor),
        (c.onPrimary, c.primary),
        (c.error, c.surface),
        (c.onError, c.error),
      ]) {
        final values = [
          foreground.computeLuminance(),
          background.computeLuminance(),
        ]..sort();
        expect(
          (values.last + 0.05) / (values.first + 0.05),
          greaterThanOrEqualTo(4.5),
          reason: '$brightness $foreground / $background',
        );
      }
    }
  });
  test('Juntos mantém as duas datas e usa perguntas sem rótulo', () {
    final data = CoupleData.decode(
      (CoupleData()
            ..mode = RelationshipMode.together
            ..start = '2020-02-29'
            ..wedding = '2021-02-28')
          .encode(),
    );
    expect(data.mode, RelationshipMode.together);
    expect(data.start, '2020-02-29');
    expect(data.wedding, '2021-02-28');
    expect(data.daily(date).theme, isNot(isIn(['Namoro', 'Casamento'])));
  });

  test('lugares preservam a identidade e os dados da lista anterior', () {
    final entry = Entry(
      'legacy-place',
      ItemKind.list,
      'Restaurante antigo',
      'Nota preservada',
      '2026-12-28',
      category: ListCategory.restaurants,
    );
    final before = entry.toJson();
    expect(before['category'], 'restaurants');
    final data = CoupleData.decode(
      (CoupleData()..entries.add(entry)).encode(),
    );
    expect(data.entries.single.toJson(), before);
    expect(data.entries.single.category.label, 'Lugares que quero visitar');
  });

  testWidgets(
    'trocar de mês registra no mês visível e cancelar preserva o dia',
    (tester) async {
      screen(tester, const Size(412, 915));
      final vault = TestVault();
      await enter(tester, vault);
      await tap(tester, find.bySemanticsLabel('Calendário'));
      await tap(tester, find.byTooltip('Mês anterior'));
      await tap(tester, find.text('Registrar dia'));
      expect(CoupleData.decode(vault.raw!).intimateDays, {'2026-11-29'});
      await tap(tester, find.text('Remover registro'));
      await tap(tester, find.text('Cancelar'));
      expect(CoupleData.decode(vault.raw!).intimateDays, {'2026-11-29'});
    },
  );

  testWidgets('presente local com teclado, volta ao início e reabertura', (
    tester,
  ) async {
    screen(tester, const Size(360, 800));
    final vault = TestVault();
    await enter(tester, vault);
    final gifts = find.text('Presentes desejados');
    await tester.scrollUntilVisible(gifts, 200);
    await tap(tester, gifts);
    await tap(tester, find.text('Adicionar desejo'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 310);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Livro de teste');
    await tap(tester, find.text('Salvar'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(CoupleData.decode(vault.raw!).entries.single.kind, ItemKind.gift);
    await tap(tester, find.text('Voltar para Início'));
    expect(gifts, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await enter(tester, vault);
    await tester.scrollUntilVisible(gifts, 200);
    await tap(tester, gifts);
    expect(find.text('Livro de teste'), findsOneWidget);
  });

  testWidgets('320 dp a 2× em Memórias com texto longo e tema escuro', (
    tester,
  ) async {
    screen(tester, const Size(320, 711), textScale: 2);
    final vault = TestVault()
      ..raw =
          (CoupleData()
                ..dark = true
                ..entries.add(
                  Entry(
                    'm',
                    ItemKind.memory,
                    'Passeio de teste',
                    'Detalhe. ' * 120,
                    '2026-12-28',
                  ),
                ))
              .encode();
    await enter(tester, vault);
    await tap(tester, find.bySemanticsLabel('Memórias'));
    await tester.scrollUntilVisible(
      find.byTooltip('Opções de Passeio de teste'),
      200,
    );
    expect(tester.takeException(), isNull);
  });

  // Only synthetic data. No real vault or Android screen capture.
  testWidgets('evidência Flutter dos destinos principais em 412 dp', (
    tester,
  ) async {
    screen(tester, const Size(412, 915));
    final vault = TestVault()
      ..raw =
          (CoupleData()
                ..start = '2025-12-29'
                ..moods[dayKey(date)] = Mood.happy
                ..entries.add(
                  Entry(
                    'm',
                    ItemKind.memory,
                    'Passeio de teste',
                    '',
                    '2026-12-28',
                  ),
                ))
              .encode();
    final key = GlobalKey();
    await tester.runAsync(() async {
      for (final family in ['Nunito', 'Quicksand', 'MaterialIcons']) {
        final path = family == 'MaterialIcons'
            ? 'fonts/MaterialIcons-Regular.otf'
            : 'assets/fonts/$family.ttf';
        await (FontLoader(family)..addFont(rootBundle.load(path))).load();
      }
    });
    await tester.pumpWidget(
      const Directionality(textDirection: TextDirection.ltr, child: SizedBox()),
    );
    final host = tester.element(find.byType(SizedBox).first);
    for (final asset in <ImageProvider<Object>>[
      const AssetImage('assets/emotions/emotion_happy.png'),
      ResizeImage(const AssetImage('assets/cats/rosa-lilas.png'), width: 139),
      ResizeImage(const AssetImage('assets/cats/rosa-lilas.png'), width: 112),
    ]) {
      await tester.runAsync(() => precacheImage(asset, host));
    }
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MiauCouple(vault: vault, clock: () => date),
      ),
    );
    await tester.pumpAndSettle();
    for (final (index, label) in [
      'Início',
      'Calendário',
      'Perguntas',
      'Memórias',
      'Nós',
    ].indexed) {
      if (index != 0) await tap(tester, find.bySemanticsLabel(label));
      await tester.pumpAndSettle();
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final file = File('entregas/widgets-412dp/$index-$label.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
      });
      expect(tester.takeException(), isNull);
    }
  });
}
