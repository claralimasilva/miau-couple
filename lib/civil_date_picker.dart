// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class CivilDateInput extends TextInputFormatter {
  const CivilDateInput();
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue next,
  ) {
    final digits = next.text.replaceAll(RegExp('[^0-9]'), '');
    final raw = digits.length > 8 ? digits.substring(0, 8) : digits;
    String mask(String s) => [
      for (var i = 0; i < s.length; i++)
        '${i == 2 || i == 4 ? "/" : ""}${s[i]}',
    ].join();
    int caret(int position) {
      if (position < 0) return mask(raw).length;
      final count = next.text
          .substring(0, position.clamp(0, next.text.length))
          .replaceAll(RegExp('[^0-9]'), '')
          .length;
      return mask(raw.substring(0, count.clamp(0, raw.length))).length;
    }

    return TextEditingValue(
      text: mask(raw),
      selection: TextSelection(
        baseOffset: caret(next.selection.baseOffset),
        extentOffset: caret(next.selection.extentOffset),
      ),
    );
  }
}

Future<DateTime?> pickCivilDate({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  String helpText = 'Escolher data',
}) async {
  final first = DateUtils.dateOnly(firstDate),
      last = DateUtils.dateOnly(lastDate);
  var selected = DateUtils.dateOnly(initialDate);
  if (selected.isBefore(first)) selected = first;
  if (selected.isAfter(last)) selected = last;
  String format(DateTime date) =>
      '${date.day.toString().padLeft(2, "0")}/${date.month.toString().padLeft(2, "0")}/${date.year.toString().padLeft(4, "0")}';
  var typing = false;
  String? error;
  String input = format(selected);
  DateTime? parse() {
    if (input.length != 10) return null;
    final d = int.parse(input.substring(0, 2)),
        m = int.parse(input.substring(3, 5)),
        y = int.parse(input.substring(6));
    final date = DateTime(y, m, d);
    if (date.day != d ||
        date.month != m ||
        date.year != y ||
        date.isBefore(first) ||
        date.isAfter(last))
      return null;
    return date;
  }

  return showDialog<DateTime>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        void submit() {
          final result = typing ? parse() : selected;
          if (result == null) {
            update(
              () => error =
                  'Use uma data válida entre ${format(first)} e ${format(last)}.',
            );
          } else {
            Navigator.pop(context, result);
          }
        }

        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 16,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 8,
          ),
          title: Text(helpText),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton.icon(
                  onPressed: () => update(() {
                    if (typing) {
                      selected = parse() ?? selected;
                    } else {
                      input = format(selected);
                    }
                    error = null;
                    typing = !typing;
                  }),
                  icon: Icon(
                    typing
                        ? Icons.calendar_month_outlined
                        : Icons.edit_outlined,
                  ),
                  label: Text(typing ? 'Usar calendário' : 'Digitar data'),
                ),
                if (typing)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: TextFormField(
                      initialValue: input,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      selectAllOnFocus: true,
                      inputFormatters: const [CivilDateInput()],
                      decoration: InputDecoration(
                        labelText: 'Dia, mês e ano',
                        hintText: 'DD/MM/AAAA',
                        errorText: error,
                        errorMaxLines: 4,
                      ),
                      onChanged: (value) {
                        input = value;
                        if (error != null) update(() => error = null);
                      },
                      onFieldSubmitted: (_) => submit(),
                    ),
                  )
                else
                  CalendarDatePicker(
                    initialDate: selected,
                    firstDate: first,
                    lastDate: last,
                    onDateChanged: (value) => selected = value,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            FilledButton(onPressed: submit, child: const Text('Confirmar')),
          ],
        );
      },
    ),
  );
}
