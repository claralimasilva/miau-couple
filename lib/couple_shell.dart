import 'dart:math' as math;

// Keep the existing Material UI on the pinned Flutter 3.50.2 SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'model.dart';
import 'questions.dart';
import 'record_editor.dart';
import 'vault.dart';

const _catChoices = {
  'rosa-lilas': 'Rosa e lilás',
  'lilas-rosa': 'Lilás e rosa',
  'rosa-rosa': 'Dois rosas',
  'lilas-lilas': 'Dois lilases',
};

class Cats extends StatelessWidget {
  const Cats(this.variant, {super.key, required this.width});
  final String variant;
  final double width;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/cats/$variant.png',
    width: width,
    height: width * .82,
    fit: BoxFit.contain,
    excludeFromSemantics: true,
    cacheWidth: (width * MediaQuery.devicePixelRatioOf(context)).ceil(),
  );
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.color});
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: color ?? scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(14), child: child),
    );
  }
}

class Section extends StatelessWidget {
  const Section(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 19, bottom: 8),
    child: Semantics(
      header: true,
      child: Text(label, style: Theme.of(context).textTheme.titleLarge),
    ),
  );
}

typedef SaveData = Future<bool> Function(void Function(CoupleData));

class CoupleShell extends StatefulWidget {
  const CoupleShell({
    super.key,
    required this.data,
    required this.saving,
    required this.save,
    required this.lock,
    required this.vault,
    required this.notify,
    required this.clock,
  });
  final CoupleData data;
  final bool saving;
  final SaveData save;
  final Future<void> Function() lock;
  final Vault vault;
  final void Function(String) notify;
  final DateTime Function() clock;

  @override
  State<CoupleShell> createState() => _CoupleShellState();
}

class _CoupleShellState extends State<CoupleShell> {
  static const _tabs = [
    ('Início', Icons.favorite_border),
    ('Calendário', Icons.calendar_month_outlined),
    ('Perguntas', Icons.forum_outlined),
    ('Memórias', Icons.photo_album_outlined),
    ('Nós', Icons.people_outline),
  ];
  int tab = 0;
  String? theme;
  String query = '';
  bool history = false;
  late DateTime selectedDay;
  late DateTime month;

  CoupleData get data => widget.data;
  DateTime get now => widget.clock();
  ColorScheme get colors => Theme.of(context).colorScheme;

  @override
  void initState() {
    super.initState();
    selectedDay = now;
    month = DateTime(now.year, now.month);
  }

  void go(int value) => setState(() => tab = value);

  Widget page(List<Widget> children) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 540),
      child: ListView(
        key: PageStorageKey(tab),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
        children: children,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tab == 0 ? 'Miau Couple' : _tabs[tab].$1),
        actions: [
          IconButton(
            tooltip: data.dark ? 'Ativar tema claro' : 'Ativar tema escuro',
            onPressed: widget.saving
                ? null
                : () => widget.save((d) => d.dark = !d.dark),
            icon: Icon(
              data.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            ),
          ),
          Tooltip(
            message: 'Bloquear cantinho',
            excludeFromSemantics: true,
            child: IconButton(
              onPressed: widget.lock,
              icon: const Icon(
                Icons.lock_outline,
                semanticLabel: 'Bloquear cantinho',
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (widget.saving)
            const LinearProgressIndicator(
              semanticsLabel: 'Salvando no aparelho',
            ),
          Expanded(
            child: switch (tab) {
              0 => home(),
              1 => calendar(),
              2 => questions(),
              3 => page([entryGroup(ItemKind.memory)]),
              _ => relationship(),
            },
          ),
        ],
      ),
      bottomNavigationBar: Material(
        color: colors.surface,
        child: SafeArea(
          top: false,
          child: Row(
            children: [
              for (final (index, item) in _tabs.indexed)
                Expanded(
                  child: Semantics(
                    selected: tab == index,
                    button: true,
                    label: item.$1,
                    excludeSemantics: true,
                    onTap: () => go(index),
                    child: InkWell(
                      onTap: () => go(index),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 62),
                        margin: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 3,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: tab == index ? colors.primaryContainer : null,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              item.$2,
                              size: 22,
                              color: tab == index
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            ),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                item.$1,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget home() {
    final start = data.start;
    final mood = data.moods[dayKey(now)];
    final daily = data.daily(now);
    return page([
      Panel(
        color: colors.primaryContainer,
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      data.mode.label,
                      style: TextStyle(
                        color: colors.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (start != null) ...[
                      Text(
                        '${daysTogether(start, now)}',
                        style: const TextStyle(
                          fontFamily: 'Quicksand',
                          fontSize: 38,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Text('dias juntos'),
                    ] else
                      TextButton(
                        onPressed: pickStart,
                        child: const Text('Definir data de início'),
                      ),
                  ],
                ),
              ),
              Cats(data.cats, width: math.min(144, constraints.maxWidth * .41)),
            ],
          ),
        ),
      ),
      const Section('Como você está hoje?'),
      Panel(
        color: colors.secondaryContainer,
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: mood == null
              ? const Icon(Icons.sentiment_satisfied_alt)
              : moodIcon(mood),
          title: Text(mood?.label ?? 'Registrar humor'),
          subtitle: mood == null ? null : const Text('Seu registro de hoje'),
          trailing: const Icon(Icons.chevron_right),
          onTap: selectMood,
        ),
      ),
      const Section('Pergunta do dia'),
      Panel(
        color: colors.primaryContainer,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(daily.theme, style: TextStyle(color: colors.onSurfaceVariant)),
            const SizedBox(height: 6),
            Text(daily.text, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () => answer(daily),
              child: const Text('Responder'),
            ),
          ],
        ),
      ),
      const Section('Nosso cantinho'),
      Panel(
        child: Column(
          children: [
            shortcut(
              'Calendário privado',
              Icons.calendar_month_outlined,
              () => go(1),
            ),
            shortcut('Memórias', Icons.photo_album_outlined, () => go(3)),
            shortcut(
              'Planos e listas',
              Icons.checklist,
              () => openEntries(ItemKind.goal, includeLists: true),
            ),
            shortcut(
              'Presentes desejados',
              Icons.card_giftcard_outlined,
              () => openEntries(ItemKind.gift),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget shortcut(String label, IconData icon, VoidCallback open) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon),
    title: Text(label),
    trailing: const Icon(Icons.chevron_right),
    onTap: open,
  );

  Widget moodIcon(Mood mood) => Image.asset(
    'assets/emotions/emotion_${mood.name}.png',
    width: 44,
    height: 44,
    excludeFromSemantics: true,
  );

  Future<void> selectMood() async {
    final day = dayKey(now);
    final selected = await showModalBottomSheet<Mood>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          shrinkWrap: true,
          children: [
            const Section('Seu humor hoje'),
            for (final value in Mood.values)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: moodIcon(value),
                title: Text(value.label),
                selected: data.moods[day] == value,
                trailing: data.moods[day] == value
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, value),
              ),
          ],
        ),
      ),
    );
    if (selected != null &&
        mounted &&
        await widget.save((d) => d.moods[day] = selected) &&
        mounted) {
      widget.notify('Humor salvo neste aparelho.');
    }
  }

  Future<void> pickStart() async {
    final first = DateTime(1900);
    final today = now;
    final date = await showDatePicker(
      context: context,
      initialDate: data.start == null ? today : DateTime.parse(data.start!),
      firstDate: first,
      lastDate: today,
      helpText: 'Desde quando vocês estão juntos?',
    );
    if (date != null && mounted)
      await widget.save((d) => d.start = dayKey(date));
  }

  Widget calendar() {
    final locale = MaterialLocalizations.of(context);
    final currentMonth = DateTime(now.year, now.month);
    final firstMonth = DateTime(1900);
    final offset = (month.weekday % 7 - locale.firstDayOfWeekIndex + 7) % 7;
    final days = DateUtils.getDaysInMonth(month.year, month.month);
    final dateKey = dayKey(selectedDay);
    final registered = data.intimateDays.contains(dateKey);
    final visibleRecords = data.intimateDays
        .where((date) => date.startsWith(dayKey(month).substring(0, 7)))
        .length;
    return page([
      const Text(
        'Calendário privado',
        style: TextStyle(
          fontFamily: 'Quicksand',
          fontSize: 23,
          fontWeight: FontWeight.bold,
        ),
      ),
      const SizedBox(height: 5),
      const Text(
        'Seu registro de intimidade. Os dias marcados ficam neste aparelho.',
      ),
      const SizedBox(height: 14),
      Row(
        children: [
          IconButton(
            tooltip: 'Mês anterior',
            onPressed: month.isAfter(firstMonth)
                ? () => setState(
                    () => month = DateTime(month.year, month.month - 1),
                  )
                : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Expanded(
            child: Text(
              locale.formatMonthYear(month),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          IconButton(
            tooltip: 'Próximo mês',
            onPressed: month.isBefore(currentMonth)
                ? () => setState(
                    () => month = DateTime(month.year, month.month + 1),
                  )
                : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
      GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: 7 + ((offset + days + 6) ~/ 7) * 7,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 7,
          mainAxisExtent: 48,
        ),
        itemBuilder: (context, index) {
          if (index < 7) {
            return Center(
              child: ExcludeSemantics(
                child: Text(
                  locale.narrowWeekdays[(index + locale.firstDayOfWeekIndex) %
                      7],
                ),
              ),
            );
          }
          final day = index - 7 - offset + 1;
          if (day < 1 || day > days) return const SizedBox.shrink();
          final date = DateTime(month.year, month.month, day);
          final allowed = !date.isAfter(now);
          final marked = data.intimateDays.contains(dayKey(date));
          final chosen = DateUtils.isSameDay(selectedDay, date);
          return Semantics(
            label:
                '${locale.formatFullDate(date)}${marked ? ', registrado' : ''}',
            selected: chosen,
            button: true,
            enabled: allowed,
            child: InkWell(
              onTap: allowed ? () => setState(() => selectedDay = date) : null,
              borderRadius: BorderRadius.circular(11),
              child: Container(
                margin: const EdgeInsets.all(1),
                decoration: BoxDecoration(
                  color: marked ? colors.primaryContainer : null,
                  borderRadius: BorderRadius.circular(11),
                  border: chosen
                      ? Border.all(color: colors.primary, width: 2)
                      : null,
                ),
                child: ExcludeSemantics(
                  child: Center(
                    child: FittedBox(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$day',
                            style: TextStyle(
                              color: allowed ? null : colors.onSurfaceVariant,
                            ),
                          ),
                          if (marked)
                            Icon(
                              Icons.favorite,
                              size: 10,
                              color: colors.primary,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
      const SizedBox(height: 10),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              locale.formatFullDate(selectedDay),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(registered ? 'Dia registrado' : 'Dia sem registro'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton(
                  onPressed: widget.saving
                      ? null
                      : () async {
                          if (registered &&
                              !await confirm('Remover registro deste dia?'))
                            return;
                          if (!mounted) return;
                          await widget.save((d) {
                            if (registered) {
                              d.intimateDays.remove(dateKey);
                            } else {
                              d.intimateDays.add(dateKey);
                            }
                          });
                        },
                  child: Text(
                    registered ? 'Remover registro' : 'Registrar dia',
                  ),
                ),
                TextButton.icon(
                  onPressed: selectCalendarDate,
                  icon: const Icon(Icons.event_outlined),
                  label: const Text('Escolher data'),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      Text(
        visibleRecords == 1
            ? '1 dia registrado neste mês'
            : '$visibleRecords dias registrados neste mês',
      ),
    ]);
  }

  Future<void> selectCalendarDate() async {
    final choice = await showDatePicker(
      context: context,
      initialDate: selectedDay,
      firstDate: DateTime(1900),
      lastDate: now,
      helpText: 'Escolher dia do calendário',
    );
    if (choice != null && mounted)
      setState(() {
        selectedDay = choice;
        month = DateTime(choice.year, choice.month);
      });
  }

  Widget questions() {
    final results = searchQuestions(
      [...builtInQuestions, ...data.customQuestions],
      query: query,
      theme: theme,
    ).toList();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: CustomScrollView(
          key: const PageStorageKey('questions'),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
              sliver: SliverList.list(
                children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Biblioteca'),
                        selected: !history,
                        onSelected: (_) => setState(() => history = false),
                      ),
                      ChoiceChip(
                        label: const Text('Meu histórico'),
                        selected: history,
                        onSelected: (_) => setState(() => history = true),
                      ),
                    ],
                  ),
                  if (!history) ...[
                    const SizedBox(height: 10),
                    TextFormField(
                      key: const ValueKey('questions-search'),
                      initialValue: query,
                      onChanged: (value) => setState(() => query = value),
                      decoration: const InputDecoration(
                        labelText: 'Buscar pergunta',
                        prefixIcon: Icon(Icons.search),
                      ),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: theme ?? '',
                      decoration: const InputDecoration(labelText: 'Tema'),
                      isExpanded: true,
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('Todos os temas'),
                        ),
                        for (final name in [...topics.keys, 'Personalizadas'])
                          DropdownMenuItem(value: name, child: Text(name)),
                      ],
                      onChanged: (value) =>
                          setState(() => theme = value == '' ? null : value),
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        onPressed: createQuestion,
                        icon: const Icon(Icons.add),
                        label: const Text('Criar pergunta'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        results.isEmpty
                            ? 'Nenhuma pergunta encontrada.'
                            : '${results.length} perguntas',
                      ),
                    ),
                  ] else ...[
                    const SizedBox(height: 8),
                    const Text(
                      'Suas respostas ficam neste aparelho. A revelação conjunta está indisponível.',
                    ),
                    if (data.answers.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text('Você ainda não respondeu a uma pergunta.'),
                      ),
                  ],
                ],
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
              sliver: SliverList.builder(
                itemCount: history ? data.answers.length : results.length,
                itemBuilder: (context, i) {
                  if (history) {
                    final entry = data.answers.reversed.elementAt(i);
                    final when = DateTime.parse(entry.when).toLocal();
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Panel(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              MaterialLocalizations.of(
                                context,
                              ).formatShortDate(when),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              entry.question,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 5),
                            Text(entry.text),
                          ],
                        ),
                      ),
                    );
                  }
                  final q = results[i];
                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    title: Text(q.text),
                    subtitle: Text(q.theme),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => answer(q),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> createQuestion() async {
    await edit(
      heading: 'Criar pergunta',
      label: 'Sua pergunta',
      limit: 240,
      action: 'Salvar pergunta',
      commit: (text, _, _) => widget.save(
        (d) =>
            d.customQuestions.add(Question(d.newId(), 'Personalizadas', text)),
      ),
    );
  }

  Future<void> answer(Question q) async {
    await edit(
      heading: 'Responder pergunta',
      introduction: q.text,
      label: 'Sua resposta',
      limit: 4000,
      action: 'Salvar resposta',
      commit: (text, _, _) => widget.save(
        (d) => d.answers.add(
          Answer(q.id, q.text, text, now.toUtc().toIso8601String()),
        ),
      ),
    );
  }

  ItemKind? openKind;
  bool showLists = false;

  void openEntries(ItemKind kind, {bool includeLists = false}) => setState(() {
    tab = 4;
    openKind = kind;
    showLists = includeLists;
  });

  Widget relationship() {
    final localizations = MaterialLocalizations.of(context);
    final start = data.start;
    final planDates =
        data.entries
            .where(
              (e) =>
                  e.kind == ItemKind.goal &&
                  !e.done &&
                  e.date.isNotEmpty &&
                  e.date.compareTo(dayKey(now)) >= 0,
            )
            .toList()
          ..sort((a, b) => a.date.compareTo(b.date));
    final shown = openKind;
    if (shown != null) {
      return page([
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => openKind = null),
            icon: const Icon(Icons.arrow_back),
            label: const Text('Voltar para Nós'),
          ),
        ),
        const SizedBox(height: 5),
        entryGroup(shown),
        if (showLists) ...[
          const SizedBox(height: 16),
          entryGroup(ItemKind.list),
        ],
      ]);
    }
    return page([
      const Section('Nosso relacionamento'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final mode in RelationshipMode.values)
                  ChoiceChip(
                    label: Text(mode.label),
                    selected: data.mode == mode,
                    onSelected: widget.saving
                        ? null
                        : (_) => widget.save((d) => d.mode = mode),
                  ),
              ],
            ),
            Text(data.mode.description),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: pickStart,
              icon: const Icon(Icons.event_outlined),
              label: Text(
                start == null
                    ? 'Definir data de início'
                    : 'Juntos desde ${localizations.formatCompactDate(DateTime.parse(start))}',
              ),
            ),
            TextButton(
              onPressed: chooseCats,
              child: const Text('Personalizar gatinhos'),
            ),
          ],
        ),
      ),
      const Section('Planos e listas'),
      Panel(
        child: Column(
          children: [
            if (planDates.isNotEmpty)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Próxima data · ${localizations.formatShortDate(DateTime.parse(planDates.first.date))}',
                ),
                subtitle: Text(planDates.first.title),
              ),
            shortcut(
              'Metas e listas',
              Icons.checklist,
              () => openEntries(ItemKind.goal, includeLists: true),
            ),
            shortcut(
              'Presentes desejados',
              Icons.card_giftcard,
              () => openEntries(ItemKind.gift),
            ),
          ],
        ),
      ),
      const Section('Aparelhos'),
      const Panel(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.phonelink_off),
          title: Text('Modo individual'),
          subtitle: Text(
            'Pareamento por QR Code, segundo aparelho, revelação conjunta e avisos remotos indisponíveis.',
          ),
        ),
      ),
      const Section('Seus dados'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Dados criptografados neste aparelho. O backup automático do Android está desativado.',
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: widget.saving ? null : exportBackup,
              icon: const Icon(Icons.file_download_outlined),
              label: const Text('Exportar cópia criptografada'),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget entryGroup(ItemKind kind) {
    final entries = data.entries.where((e) => e.kind == kind).toList().reversed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Section(kind.label),
        if (kind == ItemKind.gift)
          const Text(
            'Sua lista fica neste aparelho. A lista do seu par está indisponível.',
          ),
        if (entries.isEmpty) const Text('Nenhum registro por enquanto.'),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: () => editEntry(kind),
          icon: const Icon(Icons.add),
          label: Text('Adicionar ${kind.singular}'),
        ),
        for (final entry in entries)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (kind == ItemKind.goal || kind == ItemKind.list)
                        Checkbox(
                          value: entry.done,
                          semanticLabel: 'Concluído: ${entry.title}',
                          onChanged: widget.saving
                              ? null
                              : (checked) => widget.save((d) {
                                  final index = d.entries.indexWhere(
                                    (e) => e.id == entry.id,
                                  );
                                  if (index != -1)
                                    d.entries[index] = Entry(
                                      entry.id,
                                      kind,
                                      entry.title,
                                      entry.note,
                                      entry.date,
                                      done: checked ?? false,
                                    );
                                }),
                        ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            entry.title,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Opções de ${entry.title}',
                        onSelected: (value) async {
                          if (value == 'edit') {
                            await editEntry(kind, entry);
                          } else if (await confirm('Remover este registro?') &&
                              mounted) {
                            await widget.save(
                              (d) => d.entries.removeWhere(
                                (e) => e.id == entry.id,
                              ),
                            );
                          }
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(value: 'edit', child: Text('Editar')),
                          PopupMenuItem(
                            value: 'remove',
                            child: Text('Remover'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (entry.date.isNotEmpty)
                    Text(
                      MaterialLocalizations.of(
                        context,
                      ).formatShortDate(DateTime.parse(entry.date)),
                    ),
                  if (entry.note.isNotEmpty) Text(entry.note),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Future<void> editEntry(ItemKind kind, [Entry? entry]) async {
    await edit(
      heading: '${entry == null ? 'Adicionar' : 'Editar'} ${kind.singular}',
      label: kind == ItemKind.gift ? 'Presente desejado' : 'Título',
      limit: 160,
      action: 'Salvar',
      initial: entry?.title ?? '',
      note: entry?.note ?? '',
      date: entry?.date ?? (kind == ItemKind.memory ? dayKey(now) : ''),
      withDate: kind == ItemKind.goal || kind == ItemKind.memory,
      commit: (title, note, date) => widget.save((d) {
        final item = Entry(
          entry?.id ?? d.newId(),
          kind,
          title,
          note,
          date,
          done: entry?.done ?? false,
        );
        final index = d.entries.indexWhere((e) => e.id == item.id);
        if (index == -1) {
          d.entries.add(item);
        } else {
          d.entries[index] = item;
        }
      }),
    );
  }

  Future<void> chooseCats() async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          shrinkWrap: true,
          children: [
            const Section('Nossos gatinhos'),
            for (final choice in _catChoices.entries)
              ListTile(
                leading: Cats(choice.key, width: 64),
                title: Text(choice.value),
                selected: data.cats == choice.key,
                trailing: data.cats == choice.key
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, choice.key),
              ),
          ],
        ),
      ),
    );
    if (chosen != null && mounted) await widget.save((d) => d.cats = chosen);
  }

  Future<bool> confirm(String title) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remover'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> exportBackup() async {
    final vault = widget.vault;
    final notify = widget.notify;
    try {
      final code = await vault.recoveryCode();
      if (!mounted) return;
      bool recorded = false;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Código da cópia'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Guarde este código em um lugar seguro, separado do ZIP. Você precisará dele para abrir a cópia.',
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    code,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: recorded,
                    onChanged: (value) =>
                        setDialogState(() => recorded = value ?? false),
                    title: const Text('Guardei o código'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: recorded ? () => Navigator.pop(context, true) : null,
                child: const Text('Escolher onde salvar'),
              ),
            ],
          ),
        ),
      );
      if (approved != true || !mounted) return;
      if (await vault.export(code)) notify('Cópia criptografada salva.');
    } on PlatformException catch (error) {
      notify(error.message ?? 'Não foi possível exportar a cópia.');
    } catch (_) {
      notify('Não foi possível exportar a cópia.');
    }
  }

  Future<void> edit({
    required String heading,
    required String label,
    required int limit,
    required String action,
    required Future<bool> Function(String, String, String) commit,
    String? introduction,
    String initial = '',
    String? note,
    String date = '',
    bool withDate = false,
  }) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => RecordEditor(
        heading: heading,
        label: label,
        limit: limit,
        action: action,
        introduction: introduction,
        initial: initial,
        note: note,
        date: date,
        withDate: withDate,
        now: now,
        commit: commit,
      ),
    );
    if (saved == true && mounted) widget.notify('Salvo neste aparelho.');
  }
}
