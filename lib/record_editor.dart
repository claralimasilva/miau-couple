// Keep the existing Material UI on the pinned Flutter 3.50.2 SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'model.dart';
import 'civil_date_picker.dart';

class RecordEditor extends StatefulWidget {
  const RecordEditor({
    super.key,
    required this.heading,
    required this.label,
    required this.limit,
    required this.action,
    this.introduction,
    required this.initial,
    this.note,
    required this.date,
    required this.withDate,
    required this.now,
    required this.commit,
  });

  final String heading;
  final String label;
  final int limit;
  final String action;
  final String? introduction;
  final String initial;
  final String? note;
  final String date;
  final bool withDate;
  final DateTime now;
  final Future<bool> Function(String, String, String) commit;

  @override
  State<RecordEditor> createState() => _RecordEditorState();
}

class _RecordEditorState extends State<RecordEditor> {
  late final text = TextEditingController(text: widget.initial);
  late final note = TextEditingController(text: widget.note ?? '');
  late String date = widget.date;
  bool saving = false;
  bool failed = false;
  final retryKey = GlobalKey();

  @override
  void dispose() {
    text.dispose();
    note.dispose();
    super.dispose();
  }

  Future<void> pickDate() async {
    final selected = await pickCivilDate(
      context: context,
      initialDate: date.isEmpty ? widget.now : DateTime.parse(date),
      firstDate: DateTime(1900),
      lastDate: DateTime(widget.now.year + 20),
    );
    if (selected != null && mounted) setState(() => date = dayKey(selected));
  }

  Future<void> submit() async {
    if (saving || text.text.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      saving = true;
      failed = false;
    });
    final ok = await widget.commit(text.text.trim(), note.text.trim(), date);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        saving = false;
        failed = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = retryKey.currentContext;
        if (target != null) Scrollable.ensureVisible(target, alignment: 0.5);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = MaterialLocalizations.of(context);
    return PopScope(
      canPop: !saving,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: AutofillGroup(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    widget.heading,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(height: 16),
                if (widget.introduction case final String value) ...[
                  Text(value),
                  const SizedBox(height: 10),
                ],
                TextField(
                  controller: text,
                  enabled: !saving,
                  maxLength: widget.limit,
                  minLines: 1,
                  maxLines: widget.note == null ? 5 : 2,
                  decoration: InputDecoration(labelText: widget.label),
                  textCapitalization: TextCapitalization.sentences,
                  enableSuggestions: false,
                  autocorrect: false,
                  autofillHints: null,
                  enableIMEPersonalizedLearning: false,
                  onChanged: (_) => setState(() {}),
                ),
                if (widget.note != null)
                  TextField(
                    controller: note,
                    enabled: !saving,
                    maxLength: 2500,
                    maxLines: 3,
                    minLines: 1,
                    decoration: const InputDecoration(
                      labelText: 'Detalhes (opcional)',
                    ),
                    enableSuggestions: false,
                    autocorrect: false,
                    autofillHints: null,
                    enableIMEPersonalizedLearning: false,
                  ),
                if (widget.withDate) ...[
                  TextButton.icon(
                    onPressed: saving ? null : pickDate,
                    icon: const Icon(Icons.event_outlined),
                    label: Text(
                      date.isEmpty
                          ? 'Escolher data'
                          : locale.formatCompactDate(DateTime.parse(date)),
                    ),
                  ),
                  if (date.isNotEmpty)
                    TextButton(
                      onPressed: saving
                          ? null
                          : () => setState(() => date = ''),
                      child: const Text('Limpar data'),
                    ),
                ],
                if (failed)
                  Semantics(
                    liveRegion: true,
                    key: retryKey,
                    child: Text(
                      'O texto continua aqui. Tente salvar novamente.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      TextButton(
                        onPressed: saving
                            ? null
                            : () => Navigator.pop(context, false),
                        child: const Text('Cancelar'),
                      ),
                      FilledButton(
                        onPressed: saving || text.text.trim().isEmpty
                            ? null
                            : submit,
                        child: Text(saving ? 'Salvando…' : widget.action),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
