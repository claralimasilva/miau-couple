// Keep the existing Material API on the pinned Flutter 3.50.2 SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/miau_travel_handoff.dart';
import 'package:miau_couple/record_editor.dart';

void main() {
  testWidgets('paste prefill is separate from saving a new plan', (
    tester,
  ) async {
    final raw = TravelHandoff(
      action: TravelHandoffAction.duo,
      title: 'Viagem sintética',
      start: '2027-07-15',
      end: '2027-07-29',
      destination: 'Tallinn',
    ).encode();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': raw};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    String? savedTitle, savedDate, savedNote;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordEditor(
            heading: 'Adicionar meta',
            label: 'Título',
            limit: 160,
            action: 'Salvar',
            initial: '',
            note: '',
            date: '',
            withDate: true,
            allowTravelImport: true,
            now: DateTime(2027),
            commit: (title, note, date) async {
              savedTitle = title;
              savedNote = note;
              savedDate = date;
              return false;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      final finder = find.text(label).last;
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap('Colar do Miau Viagens');
    await tap('Cancelar');
    expect(savedTitle, isNull);
    await tap('Colar do Miau Viagens');
    await tap('Preencher plano');
    expect(savedTitle, isNull);
    await tap('Salvar');
    expect(savedTitle, 'Viagem sintética');
    expect(savedDate, '2027-07-15');
    expect(savedNote, 'Destino: Tallinn\nFim da viagem: 2027-07-29');
    expect(tester.takeException(), isNull);
  });
}
