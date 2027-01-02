import 'dart:convert';
import 'event_schedule.dart';
import 'package:flutter/services.dart' show Clipboard;
import 'miau_travel_handoff.dart';
// Keep the existing Material UI on the pinned Flutter 3.50.2 SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'model.dart';
import 'gift_link.dart';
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
    this.isGift = false,
    this.allowTravelImport = false,
    this.schedule,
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
  final EventSchedule? schedule;
  final String? note;
  final bool isGift;
  final bool allowTravelImport;
  final String date;
  final bool withDate;
  final DateTime now;
  final Future<bool> Function(String, String, String) commit;

  @override
  State<RecordEditor> createState() => _RecordEditorState();
}

class _RecordEditorState extends State<RecordEditor> {
  late final text = TextEditingController(text: widget.initial);
  late final gift = widget.isGift ? GiftNote.read(widget.note ?? '') : GiftNote(widget.note ?? '',null);
  late final note = TextEditingController(text: gift.details);
  late final link = TextEditingController(text: gift.url?.toString() ?? '');
  String get giftText => GiftNote(note.text.trim(),giftUri(link.text)).encode();
  bool get invalidLink => widget.isGift && link.text.trim().isNotEmpty && giftUri(link.text)==null;
  bool get giftTooLong => widget.isGift && utf8.encode(giftText).length>4000;
  final textFocus = FocusNode();
  final noteFocus = FocusNode();
  late String date = widget.date;
  bool saving = false;
  bool failed = false;
  bool pastingTravel = false;
  String? travelImportError;
  final retryKey = GlobalKey();

  static const _quickEmojis = [
    '❤️',
    '🥰',
    '😊',
    '✨',
    '🥺',
    '😂',
    '😴',
    '🙏',
    '🎉',
    '🫂',
  ];

  static const _emojiCategories = <(String, List<String>)>[
    (
      'Amor',
      [
        '❤️', '🧡', '💛', '💚', '💙', '💜', '🩷', '🤍', '🖤', '🤎',
        '💖', '💗', '💓', '💞', '💕', '💘', '💝', '❣️', '💌', '💋',
        '🥰', '😍', '😘', '🤗', '🫂', '🫶', '💑', '👩‍❤️‍👨', '🌹', '💐',
      ],
    ),
    (
      'Carinhas',
      [
        '😊', '😁', '😄', '😃', '😀', '😅', '😂', '🤣', '🥹', '🥺',
        '😌', '😉', '😇', '🙂', '🙃', '😋', '😜', '🤪', '🤩', '🥳',
        '😴', '🥱', '😪', '😔', '😕', '😟', '😢', '😭', '😤', '😮‍💨',
        '😰', '😨', '😳', '🤔', '🤭', '🤫', '😬', '🫠', '🫡', '🤒',
      ],
    ),
    (
      'Gestos e gatos',
      [
        '👍', '👎', '🙏', '👏', '🙌', '🤝', '✌️', '🤞', '🫰', '👌',
        '👋', '🤙', '💪', '👀', '🐾', '🐱', '😺', '😸', '😹', '😻',
        '😼', '😽', '🙀', '😿', '😾', '🐈', '🐈‍⬛', '🦋', '🐶', '🐻',
      ],
    ),
    (
      'Momentos e coisas',
      [
        '✨', '⭐', '🌟', '🌙', '☀️', '🌈', '🔥', '💫', '🎉', '🎊',
        '🎂', '🍰', '🍫', '☕', '🍕', '🍔', '🍣', '🍦', '🍷', '🥂',
        '🏠', '🚗', '✈️', '🏖️', '🎬', '🎵', '📸', '🎁', '💍', '📅',
      ],
    ),
  ];

  @override
  void dispose() {
    textFocus.dispose();
    noteFocus.dispose();
    text.dispose();
    note.dispose();
    link.dispose();
    super.dispose();
  }

  void insertEmoji(String emoji) {
    final targetNote = widget.note != null && noteFocus.hasFocus;
    final controller = targetNote ? note : text;
    final maxLen = targetNote ? 2500 : widget.limit;
    final value = controller.value;
    final sel = value.selection;
    final start = sel.isValid ? sel.start : value.text.length;
    final end = sel.isValid ? sel.end : value.text.length;
    final next = value.text.replaceRange(start, end, emoji);
    if (next.characters.length > maxLen) return;
    controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + emoji.length),
    );
    setState(() {});
  }

  Future<void> openEmojiPicker() async {
    if (saving) return;
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _EmojiPickerSheet(categories: _emojiCategories),
    );
    if (selected != null && mounted) insertEmoji(selected);
  }

  Future<void> pasteTravelPlan() async {
    if (!widget.allowTravelImport || saving || pastingTravel) return;
    final previousTitle = text.text;
    final previousNote = note.text;
    final previousDate = date;
    setState(() { pastingTravel = true; travelImportError = null; });
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final handoff = TravelHandoff.decode(data?.text ?? '', TravelHandoffAction.duo);
      final importedTitle = handoff.fields['title']!;
      final importedDay = handoff.fields['start']!;
      final end = handoff.fields['end']!;
      if (DateTime.parse(importedDay).year > widget.now.year + 20 ||
          importedTitle.characters.length > widget.limit) {
        throw const FormatException('Plano fora dos limites do editor.');
      }
      final details = [
        if (handoff.fields['destination'] case final destination?) 'Destino: $destination',
        'Fim da viagem: $end',
      ].join('\n');
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: const Text('Conferir plano do Miau Viagens'),
          content: Text('Título: $importedTitle\nInício: $importedDay\n$details\n\n'
            'Somente preenche este novo plano. Se Planos estiver autorizado '
            'para os dois, salvar poderá compartilhá-lo automaticamente com seu par. '
            'O texto copiado não comprova a origem.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Preencher plano')),
          ],
        ),
      );
      if (!mounted || approved != true) return;
      if (text.text != previousTitle || note.text != previousNote || date != previousDate) {
        setState(() => travelImportError = 'O formulário mudou. Cole novamente se desejar.');
        return;
      }
      setState(() {
        text.text = importedTitle;
        note.text = details;
        date = importedDay;
      });
    } catch (_) {
      if (mounted) setState(() => travelImportError = 'Não há um plano compatível do Miau Viagens na área de transferência.');
    } finally {
      if (mounted) setState(() => pastingTravel = false);
    }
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

  Widget eventOptions(EventSchedule s) {
    Future<void> pick(bool start) async {
      final value = (start ? s.start : s.end).split(':');
      final t = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(
          hour: int.parse(value.first),
          minute: int.parse(value.last),
        ),
      );
      if (!mounted || t == null) return;
      String two(int n) => n.toString().padLeft(2, '0');
      final next = '${two(t.hour)}:${two(t.minute)}';
      setState(() {
        if (start) {
          s.start = next;
        } else {
          s.end = next;
        }
      });
    }

    return AbsorbPointer(
      absorbing: saving,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Dia inteiro'),
            value: s.start.isEmpty,
            onChanged: (full) => setState(() {
              s.start = full ? '' : '09:00';
              s.end = full ? '' : '10:00';
            }),
          ),
          if (s.start.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: () => pick(true),
                  child: Text('Início · ${s.start}'),
                ),
                OutlinedButton(
                  onPressed: () => pick(false),
                  child: Text('Término · ${s.end}'),
                ),
              ],
            ),
            if (!s.valid)
              Text(
                'O término deve ser depois do início no mesmo dia.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
          TextFormField(
            initialValue: s.place,
            onChanged: (v) => setState(() => s.place = v),
            maxLength: 200,
            enabled: !saving,
            enableIMEPersonalizedLearning: false,
            decoration: const InputDecoration(
              labelText: 'Local (opcional)',
              prefixIcon: Icon(Icons.place_outlined),
            ),
          ),
          DropdownButtonFormField<String>(
            initialValue: s.repeat,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Repetição'),
            items: [
              for (final entry in EventSchedule.frequencies.entries)
                DropdownMenuItem(value: entry.key, child: Text(entry.value)),
            ],
            onChanged: (v) => setState(() => s.repeat = v!),
          ),
          const SizedBox(height: 12),
          if (!s.google) ...[
          const Text('O Duo avisa 1 dia e 3 horas antes. Para eventos de dia inteiro, o início é à meia-noite.'),
          const SizedBox(height:8),
          const Text('Avisos extras na Agenda Google (até 5)'),
          Wrap(
            spacing: 6,
            children: [
              for (final entry in EventSchedule.reminders.entries)
                FilterChip(
                  label: Text(entry.value),
                  selected: s.alerts.contains(entry.key),
                  onSelected: s.alerts.length >= 5 && !s.alerts.contains(entry.key) ? null : (on) => setState(() {
                    if (on) {
                      s.alerts.add(entry.key);
                    } else {
                      s.alerts.remove(entry.key);
                    }
                  }),
                ),
            ],
          ),
          const Text(
            'Os avisos são enviados pela Agenda Google quando o evento é salvo nela.',
          ),
          ],
        ],
      ),
    );
  }

  bool get tooLong => widget.schedule != null &&
      utf8.encode(widget.schedule!.encode(note.text.trim())).length > 4000;
  bool get canSave => !saving && !pastingTravel && text.text.trim().isNotEmpty &&
      widget.schedule?.valid != false && !tooLong && !invalidLink && !giftTooLong;

  Future<void> submit() async {
    if (!canSave) return;
    FocusScope.of(context).unfocus();
    setState(() {
      saving = true;
      failed = false;
    });
    final raw = widget.isGift ? giftText : widget.schedule?.encode(note.text.trim()) ?? note.text.trim();
    final ok = await widget.commit(text.text.trim(), raw, date);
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
      canPop: !saving && !pastingTravel,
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
                if (widget.allowTravelImport) ...[
                  OutlinedButton.icon(
                    onPressed: saving || pastingTravel ? null : pasteTravelPlan,
                    icon: const Icon(Icons.content_paste),
                    label: const Text('Colar do Miau Viagens'),
                  ),
                  if (travelImportError != null)
                    Text(travelImportError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: text,
                  focusNode: textFocus,
                  enabled: !saving,
                  maxLength: widget.limit,
                  minLines: 1,
                  maxLines: widget.note == null ? 5 : 2,
                  decoration: InputDecoration(labelText: widget.label),
                  textCapitalization: TextCapitalization.sentences,
                  enableSuggestions: true,
                  autocorrect: false,
                  autofillHints: null,
                  enableIMEPersonalizedLearning: false,
                  onChanged: (_) => setState(() {}),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 4),
                  child: Wrap(
                    spacing: 2,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final emoji in _quickEmojis)
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: saving ? null : () => insertEmoji(emoji),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            child: Text(
                              emoji,
                              style: const TextStyle(fontSize: 20),
                            ),
                          ),
                        ),
                      IconButton(
                        tooltip: 'Mais emojis',
                        onPressed: saving ? null : openEmojiPicker,
                        icon: const Icon(Icons.emoji_emotions_outlined),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                ),
                if(widget.isGift)...[
                  TextField(
                    controller:link, enabled:!saving, keyboardType:TextInputType.url,
                    autocorrect:false, enableSuggestions:false, enableIMEPersonalizedLearning:false,
                    onChanged:(_)=>setState((){}),
                    decoration:InputDecoration(
                      labelText:'Link (opcional)',hintText:'https://…',
                      prefixIcon:const Icon(Icons.link_rounded),
                      suffixIcon:link.text.isEmpty?null:IconButton(
                        tooltip:'Remover link',icon:const Icon(Icons.close),
                        onPressed:saving?null:()=>setState(link.clear)),
                      errorMaxLines:3,
                      errorText:invalidLink?'Informe um endereço de site válido.':null,
                    ),
                  ),
                  if(giftTooLong)Text('Encurte o link ou os detalhes para salvar.',style:TextStyle(color:Theme.of(context).colorScheme.error)),
                  const SizedBox(height:12),
                ],
                if (widget.note != null)
                  TextField(
                    controller: note,
                    onChanged: widget.schedule == null && !widget.isGift
                        ? null
                        : (_) => setState(() {}),
                    focusNode: noteFocus,
                    enabled: !saving,
                    maxLength: 2500,
                    maxLines: 3,
                    minLines: 1,
                    decoration: const InputDecoration(
                      labelText: 'Detalhes (opcional)',
                    ),
                    enableSuggestions: true,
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
                  if (widget.schedule == null && date.isNotEmpty)
                    TextButton(
                      onPressed: saving
                          ? null
                          : () => setState(() => date = ''),
                      child: const Text('Limpar data'),
                    ),
                ],
                if (widget.schedule case final s?) ...[
                  eventOptions(s),
                  if (tooLong)
                    const Text('Encurte o local ou os detalhes para salvar.'),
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
                        onPressed: saving || pastingTravel
                            ? null
                            : () => Navigator.pop(context, false),
                        child: const Text('Cancelar'),
                      ),
                      FilledButton(
                        onPressed: canSave ? submit : null,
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

class _EmojiPickerSheet extends StatelessWidget {
  const _EmojiPickerSheet({required this.categories});

  final List<(String, List<String>)> categories;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.65,
        ),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text('Escolher emoji', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Você também pode tocar no botão de emoji do seu teclado para usar qualquer emoji do celular.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            for (final (title, emojis) in categories) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 6),
                child: Text(title, style: theme.textTheme.labelLarge),
              ),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final emoji in emojis)
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => Navigator.pop(context, emoji),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Text(
                          emoji,
                          style: const TextStyle(fontSize: 24),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
