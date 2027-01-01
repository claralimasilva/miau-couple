// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/event_schedule.dart';
import 'package:miau_couple/record_editor.dart';

void main() {
  test('Old notes, origin, alerts and different times survive editing', () {
    expect(EventSchedule.read('Nota antiga').summary, 'Nota antiga');
    expect(EventSchedule.read('Duo/1|G|||NONE||\n13:00').google, isTrue);
    final s = EventSchedule(
      start: '13:30',
      end: '14:15',
      repeat: 'WEEKLY',
      place: 'Sala | 3',
      alerts: {10, 60},
    );
    final parsed = EventSchedule.read(s.encode('A\nB'));
    expect(
      parsed.summary,
      '13:30 – 14:15\nSala | 3\nSemanalmente\nAvisos · 10 min, 1 hora antes\nA\nB',
    );
    parsed.end = '13:30';
    expect(parsed.valid, isFalse);
    parsed.end = '09:00';
    expect(parsed.valid, isFalse);
  });
  test('Occurrences cross year boundaries and skip missing dates', () {
    final s = EventSchedule(repeat: 'WEEKLY');
    expect(s.inMonth('2026-12-31', DateTime(2027, 1)), [
      '2027-01-07',
      '2027-01-14',
      '2027-01-21',
      '2027-01-28',
    ]);
    s.repeat = 'MONTHLY';
    expect(s.inMonth('2027-01-31', DateTime(2027, 2)), isEmpty);
    s.repeat = 'YEARLY';
    expect(s.inMonth('2024-02-29', DateTime(2028, 2)), ['2028-02-29']);
    s.repeat = 'DAILY';
    expect(s.inMonth('2027-01-30', DateTime(2027, 1)).length, 2);
  });
  testWidgets('Event fits 320 dp and saves with a location and two alerts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordEditor(
            heading: 'Adicionar evento',
            label: 'Título',
            limit: 160,
            action: 'Salvar evento',
            initial: 'Cinema',
            note: '',
            date: '2027-01-01',
            withDate: true,
            now: DateTime(2027),
            schedule: EventSchedule(),
            commit: (title, note, day) async {
              saved = note;
              return false;
            },
          ),
        ),
      ),
    );
    Future<void> tap(String text) async {
      final f = find.text(text);
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap('Dia inteiro');
    expect(find.text('Término · 10:00'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'Shopping');
    await tap('10 min');
    await tap('1 hora');
    await tap('Salvar evento');
    final s = EventSchedule.read(saved!);
    expect(s.place, 'Shopping');
    expect(s.alerts, {10, 60});
    expect(s.start, '09:00');
  });
}
