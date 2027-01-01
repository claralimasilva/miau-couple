import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/gift_card.dart';
import 'package:miau_couple/gift_link.dart';
import 'package:miau_couple/gift_preview.dart';
import 'package:miau_couple/model.dart';

import 'widget_test.dart' show TestVault, screen, enter, tap;

void main() {
  test('Links de presentes preservam notas e rejeitam destinos indevidos', () {
    final url = giftUri('loja.example.com/item?cor=rosa#p');
    expect(url.toString(), 'https://loja.example.com/item?cor=rosa#p');
    final saved = GiftNote('Azul\nTamanho M', url).encode();
    expect(GiftNote.read(saved).details, 'Azul\nTamanho M');
    expect(GiftNote.read(saved).url, url);
    expect(GiftNote.read('Nota antiga').encode(), 'Nota antiga');
    expect(GiftNote.read('Azul\n$url').url, url);
    for (final invalid in [
      'file:///a',
      'javascript:alert(1)',
      'https://user@loja.com',
      'http://127.0.0.1',
      'sem link',
    ]) {
      expect(giftUri(invalid), isNull);
    }
    for (final ip in [
      '192.168.1.42',
      '127.0.0.1',
      '10.0.0.1',
      '169.254.1.2',
      '::1',
    ]) {
      expect(publicGiftAddress(InternetAddress(ip)), isFalse);
    }
  });
  test('Prévia interpreta Open Graph, imagem relativa e título simples', () {
    final page = Uri.parse('https://loja.example.com/oferta/1');
    final data = giftMetadata(
      '<title>Loja</title><meta content="Café &amp; livros" property="og:title"><meta property="og:image" content="/foto.jpg">',
      page,
    );
    expect(data.title, 'Café & livros');
    expect(data.image, page.resolve('/foto.jpg'));
    expect(giftMetadata('<title>Serviço</title>', page).title, 'Serviço');
  });
  testWidgets(
    'Link do par só consulta a loja por escolha e abre o endereço original',
    (tester) async {
      const channel = MethodChannel('miau_duo/gift');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: GiftDetails(
              note: 'Link: https://loja.example.com/a',
              title: 'Livro',
              fromPeer: true,
              received: true,
            ),
          ),
        ),
      );
      expect(find.text('Recebido pelo meu par'), findsOneWidget);
      expect(find.text('Carregar prévia do site'), findsOneWidget);
      expect(calls, isEmpty);
      await tester.tap(find.text('loja.example.com'));
      await tester.pumpAndSettle();
      expect(calls.single.method, 'open');
      expect(calls.single.arguments, 'https://loja.example.com/a');
    },
  );
  testWidgets('Salvar, receber e desfazer preservam o link no cofre', (
    tester,
  ) async {
    screen(tester, const Size(360, 800));
    final vault = TestVault();
    await enter(tester, vault);
    final gifts = find.text('Presentes desejados');
    await tester.scrollUntilVisible(gifts, 200);
    await tap(tester, gifts);
    await tap(tester, find.text('Adicionar desejo'));
    await tester.enterText(find.byType(TextField).first, 'Livro');
    await tester.enterText(find.byType(TextField).at(1), 'loja.example.com/a');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Salvar'));
    expect(find.text('loja.example.com'), findsOneWidget);
    await tap(tester, find.byTooltip('Marcar como recebido: Livro'));
    expect(CoupleData.decode(vault.raw!).entries.single.done, isTrue);
    expect(find.text('Recebido'), findsOneWidget);
    await tap(tester, find.byTooltip('Desmarcar como recebido: Livro'));
    final entry = CoupleData.decode(vault.raw!).entries.single;
    expect(entry.done, isFalse);
    expect(
      GiftNote.read(entry.note).url.toString(),
      'https://loja.example.com/a',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
