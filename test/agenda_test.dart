// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/agenda.dart';
import 'package:miau_couple/model.dart';

import 'widget_test.dart' show TestVault, enter, screen, tap;

void main() {
  test('Comemora meses só no primeiro ano, ajustando o último dia', () {
    List<String> labels(DateTime d) =>
        milestones(d, '2024-01-31', null, RelationshipMode.dating);
    expect(labels(DateTime(2024, 1, 31)), isEmpty);
    expect(labels(DateTime(2024, 2, 29)), ['1 mês de namoro']);
    expect(labels(DateTime(2024, 12, 31)), ['11 meses de namoro']);
    expect(labels(DateTime(2025, 1, 31)), ['1 ano de namoro']);
    expect(labels(DateTime(2025, 2, 28)), isEmpty);
    expect(
      milestones(
        DateTime(2025, 2, 28),
        '2020-02-29',
        '2024-02-29',
        RelationshipMode.marriage,
      ),
      ['5 anos juntos', '1 ano de casamento'],
    );
  });
  test('Retorna nomes de bodas mensais e anuais', () {
    expect(bodasName(1), 'Bodas de Beijinho');
    expect(bodasName(3), 'Bodas de Algodão-Doce');
    expect(bodasName(6), 'Bodas de Plumas');
    expect(bodasName(9), 'Bodas de Maternidade');
    expect(bodasName(11), 'Bodas de Chiclete');
    expect(bodasName(12), 'Bodas de Papel');
    expect(bodasName(60), 'Bodas de Madeira');
    expect(bodasName(12 * 15), 'Bodas de Cristal');
    expect(bodasName(12 * 25), 'Bodas de Prata');
    expect(bodasName(12 * 50), 'Bodas de Ouro');
    expect(bodasName(12 * 80), 'Bodas de Carvalho');
    expect(bodasName(13), isNull);
    expect(
      milestoneDetails(
        DateTime(2025, 2, 28),
        '2020-02-29',
        '2024-02-29',
        RelationshipMode.marriage,
      ),
      [
        (label: '5 anos juntos', bodas: 'Bodas de Madeira'),
        (label: '1 ano de casamento', bodas: 'Bodas de Papel'),
      ],
    );
  });
  testWidgets('Ajuda acompanha a página e fecha sem mudar de aba', (
    tester,
  ) async {
    screen(tester, const Size(320, 711));
    await enter(tester, TestVault());
    for (final title in [
      'Início',
      'Calendário',
      'Perguntas',
      'Memórias',
      'Nós',
    ]) {
      await tap(tester, find.bySemanticsLabel(title));
      await tap(tester, find.byTooltip('Como usar esta página'));
      expect(find.text('Como usar · $title'), findsOneWidget);
      await tap(tester, find.text('Entendi'));
      expect(find.byType(AlertDialog), findsNothing);
    }
  });
  testWidgets('Agenda lê uma vez por mês em cache e limpa ao desconectar', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var reads = 0;
    messenger.setMockMethodCallHandler(AgendaController.channel, (call) async {
      if(call.method=='mirror'){
        expect(call.arguments,{'id':2,'scope':'one/1/1','enabled':true});
      }
      if(call.method=='incoming'){
        expect(call.arguments,{'id':2,'scope':'one/1/1','enabled':true});
      }
      if(call.method=='sync')expect(call.arguments,isEmpty);
      if (call.method == 'month') {
        reads++;
        return {
          'id': 2,
          'name': 'Pessoal',
          'write': true,
          'events': [
            {'title': 'Aniversário', 'day': '2026-12-30'},
          ],
        };
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(AgendaController.channel, null),
    );
    final a = AgendaController(() {}, fail);
    addTearDown(a.dispose);
    await a.load(DateTime(2026, 12));
    await a.load(DateTime(2026, 12));
    expect(reads, 1);
    expect(a.events.single['title'], 'Aniversário');
    await a.mirror(true,'one/1/1',DateTime(2026,12));
    expect(reads,2);
    await a.sync();
    expect(reads,2);
    expect(a.upcoming('2026-12-29','2026-12-29',{}).single['title'],'Aniversário');
    expect(a.upcoming('2026-12-29','2026-12-29',{('2026-12-30','Aniversário')}),isEmpty);
    await a.shareGoogle(true,'one/1/1',DateTime(2026,12));
    expect(reads,3);
    await a.disconnect();
    expect(a.events, isEmpty);
    expect(a.name, isNull);
  });
}
