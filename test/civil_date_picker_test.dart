// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/civil_date_picker.dart';

void main() {
  test('manual Brazilian dates support typing, pasting and caret edits', () {
    const mask = CivilDateInput();
    TextEditingValue edit(String value, int caret) => mask.formatEditUpdate(
      TextEditingValue.empty,
      TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: caret),
      ),
    );
    expect(edit('290', 3).text, '29/0');
    expect(edit('29/022', 6).text, '29/02/2');
    expect(edit('29022024', 8).text, '29/02/2024');
    expect(edit('29-02-2024', 10).text, '29/02/2024');
    expect(edit('29/02/2024', 4).selection.baseOffset, 4);
    expect(edit('29/', 3).text, '29');
  });

  testWidgets('invalid calendar day stays editable and leap day is accepted', (
    tester,
  ) async {
    DateTime? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                result = await pickCivilDate(
                  context: context,
                  initialDate: DateTime(2024),
                  firstDate: DateTime(2000),
                  lastDate: DateTime(2026),
                );
              },
              child: const Text('Abrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Digitar data'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '29022023');
    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.textContaining('Use uma data válida'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '29022024');
    expect(find.text('29/02/2024'), findsOneWidget);
    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2024, 2, 29));
  });
}
