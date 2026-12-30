import 'dart:async';
import 'dart:math' as math;

// Keep the existing Material UI on the pinned Flutter 3.50.2 SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'model.dart';
import 'lan_link.dart';
import 'lan_panel.dart';
import 'questions.dart';
import 'record_editor.dart';
import 'vault.dart';
import 'welcome.dart';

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
  const Panel({super.key, required this.child, this.color, this.inset = 14});
  final Widget child;
  final Color? color;
  final double inset;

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
      child: Padding(padding: EdgeInsets.all(inset), child: child),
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

typedef SaveData =
    Future<bool> Function(void Function(CoupleData), {bool inlineError});

class CoupleShell extends StatefulWidget {
  const CoupleShell({
    super.key,
    required this.data,
    required this.saving,
    required this.save,
    required this.lock,
    required this.vault,
    this.lan,
    required this.notify,
    required this.clock,
  });
  final CoupleData data;
  final bool saving;
  final SaveData save;
  final Future<void> Function() lock;
  final Vault vault;
  final LanLink? lan;
  final void Function(String) notify;
  final DateTime Function() clock;

  @override
  State<CoupleShell> createState() => _CoupleShellState();
}

class _CoupleShellState extends State<CoupleShell> {
  static const _tabs = [
    ('Início', Icons.home_outlined),
    ('Calendário', Icons.calendar_month_outlined),
    ('Perguntas', Icons.forum_outlined),
    ('Memórias', Icons.photo_album_outlined),
    ('Nós', Icons.favorite_border),
  ];
  int tab = 0;
  String? theme;
  String query = '';
  bool history = false;
  bool showQuestionLibrary = false;
  bool returnHome = false;
  late DateTime selectedDay;
  late DateTime month;
  final lanStatus = ValueNotifier<LanStatus>(emptyLanStatus);
  Timer? lanPoll;
  bool lanBusy = false;
  bool lanPanelOpen = false;
  bool lanReading = false;
  bool hasLanStatus = false;
  int lanRevision = 0;

  CoupleData get data => widget.data;
  DateTime get now => widget.clock();
  ColorScheme get colors => Theme.of(context).colorScheme;

  @override
  void initState() {
    super.initState();
    selectedDay = now;
    month = DateTime(now.year, now.month);
    if (widget.lan != null) {
      unawaited(refreshLan());
      lanPoll = Timer.periodic(const Duration(seconds: 1), (_) => refreshLan());
    }
  }

  @override
  void dispose() {
    lanPoll?.cancel();
    lanStatus.dispose();
    super.dispose();
  }

  Future<void> refreshLan({bool afterAction = false}) async {
    final link = widget.lan;
    if (link == null || !mounted || (!afterAction && (lanBusy || lanReading)))
      return;
    final revision = lanRevision;
    lanReading = true;
    try {
      final next = await link.status();
      if (!mounted || revision != lanRevision) return;
      final previous = lanStatus.value;
      lanStatus.value = next;
      if (hasLanStatus && next.receivedSequence > previous.receivedSequence) {
        widget.notify('Seu par compartilhou um humor.');
      }
      hasLanStatus = true;
    } catch (_) {
      if (mounted && revision == lanRevision) {
        // A suspended/locked native session is never portrayed as connected.
        lanStatus.value = unavailableLanStatus;
        hasLanStatus = false;
      }
    } finally {
      if (mounted && revision == lanRevision) lanReading = false;
    }
  }

  Future<bool> lanAction(String method, [String? value]) async {
    final link = widget.lan;
    if (link == null || lanBusy || !mounted) return false;
    setState(() => lanBusy = true);
    lanRevision++;
    try {
      await link.action(method, value);
      if (!mounted) return false;
      await refreshLan(afterAction: true);
      return mounted;
    } catch (_) {
      if (mounted) await refreshLan(afterAction: true);
      return false;
    } finally {
      if (mounted) setState(() => lanBusy = false);
      lanReading = false;
    }
  }

  Future<void> showLanPanel({LanPanelLaunch? launch}) async {
    final link = widget.lan;
    if (link == null || lanBusy || lanPanelOpen) return;
    final onboarding = data.welcomeStep == WelcomeStep.connect;
    setState(() => lanPanelOpen = true);
    try {
      bool? skipAfterCancel;
      if (onboarding) {
        skipAfterCancel = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (context) => Scaffold(
              body: LanPairPanel(
                link: link,
                status: lanStatus,
                action: lanAction,
                onboarding: true,
                launch: launch,
                onSkip: () => Navigator.pop(context, true),
              ),
            ),
          ),
        );
      } else {
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          isDismissible: false,
          enableDrag: false,
          builder: (_) =>
              LanPairPanel(link: link, status: lanStatus, action: lanAction),
        );
      }
      if (!mounted) return;
      await refreshLan(afterAction: true);
      if (!mounted) return;
      // Closing an unfinished invitation revokes it. Retain only a connection
      // that the native bridge actually reports as mutually confirmed.
      final connected = lanStatus.value.phase == 'connected';
      final canceled = connected ? false : await lanAction('cancel');
      if (mounted && skipAfterCancel == true && !connected) {
        if (canceled && data.welcomeStep == WelcomeStep.connect) {
          await widget.save((d) => d.welcomeStep = WelcomeStep.complete);
        } else if (!canceled) {
          widget.notify(
            'Não foi possível encerrar o convite. Tente novamente.',
          );
        }
      }
    } finally {
      if (mounted) setState(() => lanPanelOpen = false);
    }
  }

  Future<void> editLocalProfile() async {
    if (widget.saving) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => EditLocalProfile(
        profile: data.profile,
        save: (profile) =>
            widget.save((d) => d.profile = profile, inlineError: true),
      ),
    );
  }

  Widget moodCard(
    String title,
    Mood? mood,
    String detail, {
    VoidCallback? action,
    bool local = false,
  }) => Panel(
    color: local ? colors.secondaryContainer : null,
    inset: 0,
    child: InkWell(
      onTap: action,
      child: Container(
        constraints: const BoxConstraints(minHeight: 128),
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            if (mood != null)
              moodIcon(mood)
            else
              const Icon(Icons.sentiment_satisfied_alt, size: 44),
            const SizedBox(height: 6),
            Text(
              mood?.label ?? (local ? 'Registrar humor' : 'Sem humor recebido'),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(detail, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    ),
  );

  Widget moodPair(Mood? local) => ValueListenableBuilder<LanStatus>(
    valueListenable: lanStatus,
    builder: (context, status, _) {
      final last = status.receivedAt > 0
          ? DateTime.fromMillisecondsSinceEpoch(status.receivedAt).toLocal()
          : null;
      final locale = MaterialLocalizations.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          responsivePair(
            moodCard(
              'Meu humor',
              local,
              local == null ? 'Toque para registrar' : 'Toque para alterar',
              action: widget.saving ? null : selectMood,
              local: true,
            ),
            moodCard(
              'Meu par',
              status.peerMood,
              last == null
                  ? (status.phase == 'unavailable'
                        ? 'Conexão indisponível'
                        : status.paired
                        ? 'Aguardando compartilhamento'
                        : 'Conecte seu par')
                  : 'Recebido em ${locale.formatShortDate(last)} às ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(last))}',
              action: widget.lan == null ? null : showLanPanel,
            ),
          ),
          if (widget.lan != null)
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton.icon(
                  onPressed: lanBusy ? null : showLanPanel,
                  icon: Icon(
                    status.phase == 'connected' ? Icons.wifi : Icons.qr_code_2,
                  ),
                  label: Text(
                    status.phase == 'connected'
                        ? 'Conectado'
                        : status.paired
                        ? 'Reconectar'
                        : 'Vincular meu par',
                  ),
                ),
                if (status.paired && local != null)
                  TextButton.icon(
                    icon: const Icon(Icons.send_outlined),
                    label: const Text('Compartilhar meu humor'),
                    onPressed: lanBusy
                        ? null
                        : () async {
                            final ok = await lanAction('shareMood', local.name);
                            if (mounted)
                              widget.notify(
                                ok
                                    ? 'Humor salvo para envio pelo Wi-Fi.'
                                    : 'Não foi possível compartilhar. Seu registro local foi preservado.',
                              );
                          },
                  ),
              ],
            ),
          if (status.pending)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'Humor pendente de envio. Abra a conexão Wi-Fi com seu par.',
              ),
            ),
        ],
      );
    },
  );

  void go(int value) => setState(() {
    tab = value;
    if (value == 4) {
      openKind = null;
      returnHome = false;
    }
  });

  Widget page(List<Widget> children) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 540),
      child: ListView(
        key: PageStorageKey((tab, tab == 4 ? openKind : null)),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
        children: children,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (data.welcomeStep != WelcomeStep.complete) {
      return WelcomeFlow(
        data: data,
        saving: widget.saving,
        save: widget.save,
        clock: widget.clock,
        lock: widget.lock,
        lanAvailable: widget.lan != null,
        lanBusy: lanBusy || lanPanelOpen,
        lanStatus: lanStatus,
        openLan: (launch) => showLanPanel(launch: launch),
      );
    }
    final large = MediaQuery.textScalerOf(context).scale(14) > 20;
    final nested =
        (tab == 4 && openKind != null) || (tab == 2 && showQuestionLibrary);
    return PopScope(
      canPop: !nested,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && nested) {
          if (tab == 4) {
            closeEntries();
          } else {
            setState(() => showQuestionLibrary = false);
          }
        }
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 64,
          centerTitle: false,
          title: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text.rich(
              TextSpan(
                text: 'Miau ',
                children: [
                  TextSpan(
                    text: 'Couple',
                    style: TextStyle(color: colors.primary),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            IconButton.outlined(
              tooltip: data.dark ? 'Ativar tema claro' : 'Ativar tema escuro',
              onPressed: widget.saving
                  ? null
                  : () => widget.save((d) => d.dark = !d.dark),
              icon: Icon(
                data.dark
                    ? Icons.light_mode_outlined
                    : Icons.dark_mode_outlined,
              ),
            ),
            Tooltip(
              message: 'Bloquear cantinho',
              excludeFromSemantics: true,
              child: IconButton.outlined(
                onPressed: widget.lock,
                icon: const Icon(
                  Icons.lock_outline,
                  semanticLabel: 'Bloquear cantinho',
                ),
              ),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: Column(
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
                      child: Tooltip(
                        message: item.$1,
                        excludeFromSemantics: true,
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
                              color: tab == index
                                  ? colors.primaryContainer
                                  : null,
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
                                    style: TextStyle(
                                      color: tab == index
                                          ? colors.primary
                                          : colors.onSurfaceVariant,
                                      fontSize: large ? 13 : 11,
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
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget responsivePair(Widget first, Widget second) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 250 ||
          MediaQuery.textScalerOf(context).scale(14) > 20) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, const SizedBox(height: 8), second],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: first),
          const SizedBox(width: 8),
          Expanded(child: second),
        ],
      );
    },
  );

  String get dailyKey => '${dayKey(now)}:${data.daily(now).id}';

  bool dailyAnswered(Question q) => data.answers.any(
    (answer) =>
        answer.questionId == q.id &&
        dayKey(DateTime.parse(answer.when).toLocal()) == dayKey(now),
  );

  Widget home() {
    final start = data.start;
    final wedding = data.wedding;
    final mood = data.moods[dayKey(now)];
    final daily = data.daily(now);
    return page([
      if (data.profile.name.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'Olá, ${data.profile.name}!',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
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
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${daysTogether(start, now)}',
                          style: const TextStyle(
                            fontFamily: 'Quicksand',
                            fontSize: 38,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      Text(
                        daysTogether(start, now) == 1
                            ? 'dia de relação'
                            : 'dias juntos',
                      ),
                    ] else
                      TextButton(
                        onPressed: pickStart,
                        child: const Text('Definir data de início'),
                      ),
                    if (data.mode == RelationshipMode.marriage && start != null)
                      if (wedding != null)
                        Text(
                          daysTogether(wedding, now) == 1
                              ? '1 dia de casamento'
                              : '${daysTogether(wedding, now)} dias de casamento',
                        )
                      else
                        TextButton(
                          onPressed: pickWedding,
                          child: const Text('Definir data de casamento'),
                        ),
                    if (start == null)
                      const Text('Escolha a data para começar a contagem.'),
                  ],
                ),
              ),
              Cats(
                data.cats,
                width: math.min(
                  144,
                  constraints.maxWidth *
                      (MediaQuery.textScalerOf(context).scale(14) > 20
                          ? 0.25
                          : 0.39),
                ),
              ),
            ],
          ),
        ),
      ),
      const Section('Como vocês estão hoje?'),
      moodPair(mood),
      const Section('Pergunta do dia'),
      Panel(
        color: colors.primaryContainer,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Chip(
                label: Text(
                  dailyAnswered(daily)
                      ? 'Respondida'
                      : data.skippedDailyKey == dailyKey
                      ? 'Pausada'
                      : 'Em aberto',
                ),
                visualDensity: VisualDensity.compact,
              ),
            ),
            const SizedBox(height: 6),
            Text(daily.text, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () => setState(() {
                tab = 2;
                showQuestionLibrary = false;
                history = false;
              }),
              child: Text(dailyAnswered(daily) ? 'Ver pergunta' : 'Responder'),
            ),
          ],
        ),
      ),
      const Section('Meu cantinho'),
      responsivePair(
        shortcutCard(
          'Planos e listas',
          Icons.checklist,
          () => openEntries(ItemKind.goal, includeLists: true, fromHome: true),
        ),
        shortcutCard(
          'Presentes desejados',
          Icons.card_giftcard_outlined,
          () => openEntries(ItemKind.gift, fromHome: true),
        ),
      ),
    ]);
  }

  Widget shortcutCard(String label, IconData icon, VoidCallback open) => Panel(
    inset: 0,
    child: InkWell(
      onTap: open,
      child: Container(
        constraints: const BoxConstraints(minHeight: 72),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(icon, size: 20, color: colors.onSecondaryContainer),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(label, style: Theme.of(context).textTheme.labelLarge),
            ),
          ],
        ),
      ),
    ),
  );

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
    final today = DateUtils.dateOnly(now);
    final wedding = data.wedding;
    final limit = wedding == null ? today : DateTime.parse(wedding);
    final latest = limit.isAfter(today) ? today : limit;
    final stored = data.start == null ? latest : DateTime.parse(data.start!);
    final date = await showDatePicker(
      context: context,
      initialDate: stored.isAfter(latest) ? latest : stored,
      firstDate: DateTime(1900),
      lastDate: latest,
      helpText: 'Desde quando vocês estão juntos?',
    );
    if (date != null &&
        mounted &&
        validRelationshipDates(dayKey(date), data.wedding, now)) {
      await widget.save((d) => d.start = dayKey(date));
    }
  }

  Future<void> pickWedding() async {
    final start = data.start;
    if (start == null) {
      widget.notify('Defina primeiro a data em que ficaram juntos.');
      return;
    }
    final today = DateUtils.dateOnly(now);
    final first = DateTime.parse(start);
    if (first.isAfter(today)) {
      widget.notify('Confira a data do aparelho e a data de início.');
      return;
    }
    final stored = data.wedding == null ? today : DateTime.parse(data.wedding!);
    final initial = stored.isAfter(today)
        ? today
        : (stored.isBefore(first) ? first : stored);
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: today,
      helpText: 'Em que data vocês se casaram?',
    );
    if (date != null &&
        mounted &&
        validRelationshipDates(data.start, dayKey(date), now)) {
      await widget.save((d) => d.wedding = dayKey(date));
    }
  }

  void changeMonth(int delta) => setState(() {
    month = DateTime(month.year, month.month + delta);
    final last = DateUtils.getDaysInMonth(month.year, month.month);
    final proposed = DateTime(
      month.year,
      month.month,
      math.min(selectedDay.day, last),
    );
    selectedDay = proposed.isAfter(now) ? DateUtils.dateOnly(now) : proposed;
  });

  Widget calendar() {
    final locale = MaterialLocalizations.of(context);
    final currentMonth = DateTime(now.year, now.month);
    final firstMonth = DateTime(1900);
    final offset = (month.weekday % 7 - locale.firstDayOfWeekIndex + 7) % 7;
    final days = DateUtils.getDaysInMonth(month.year, month.month);
    final dateKey = dayKey(selectedDay);
    final registered = data.intimateDays.contains(dateKey);
    final monthRecords =
        data.intimateDays
            .where((date) => date.startsWith(dayKey(month).substring(0, 7)))
            .toList()
          ..sort();
    final visibleRecords = monthRecords.length;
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
      const SizedBox(height: 10),
      Panel(
        inset: 8,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Mês anterior',
                  onPressed: month.isAfter(firstMonth)
                      ? () => changeMonth(-1)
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
                      ? () => changeMonth(1)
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
                        locale.narrowWeekdays[(index +
                                locale.firstDayOfWeekIndex) %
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
                    onTap: allowed
                        ? () => setState(() => selectedDay = date)
                        : null,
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
                            fit: BoxFit.scaleDown,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '$day',
                                  style: TextStyle(
                                    color: allowed
                                        ? null
                                        : colors.onSurfaceVariant,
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
            const Divider(),
            Text(
              locale.formatFullDate(selectedDay),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Semantics(
              liveRegion: true,
              child: Text(registered ? 'Dia registrado' : 'Dia sem registro'),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton(
                  style: registered ? removeStyle : null,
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
            const SizedBox(height: 10),
            responsivePair(
              metricCard(
                '$visibleRecords',
                visibleRecords == 1
                    ? 'dia registrado no mês'
                    : 'dias registrados no mês',
              ),
              metricCard(
                monthRecords.isEmpty
                    ? 'Nenhum'
                    : locale.formatShortDate(DateTime.parse(monthRecords.last)),
                'Último registro no mês',
              ),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget metricCard(String value, String label) => Panel(
    inset: 10,
    color: colors.secondaryContainer,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: Theme.of(context).textTheme.titleMedium),
        Text(label, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );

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

  Widget dailyQuestionPage() {
    final daily = data.daily(now);
    final skipped = data.skippedDailyKey == dailyKey;
    final answered = dailyAnswered(daily);
    return page([
      const Section('Perguntas a dois'),
      const Text('Respostas ficam neste aparelho.'),
      const SizedBox(height: 12),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  daily.theme,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(daily.text, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 10),
            if (answered) const Text('Respondida hoje.'),
            if (skipped && !answered) const Text('Pergunta pausada por hoje.'),
            if (!answered && !skipped) ...[
              const Text('Escolha uma opção ou escreva sua resposta.'),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () =>
                    answer(daily, initial: 'Quero conversar pessoalmente.'),
                child: const Text('Quero conversar pessoalmente'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => answer(daily, initial: 'Ainda não sei.'),
                child: const Text('Ainda não sei'),
              ),
            ],
            const SizedBox(height: 8),
            FilledButton(
              onPressed: () => answer(daily),
              child: Text(
                answered ? 'Escrever outra resposta' : 'Escrever resposta',
              ),
            ),
            if (!answered && !skipped)
              TextButton(
                onPressed: widget.saving
                    ? null
                    : () => widget.save((d) => d.skippedDailyKey = dailyKey),
                child: const Text('Pular pergunta'),
              ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      responsivePair(
        OutlinedButton(
          onPressed: () => setState(() {
            showQuestionLibrary = true;
            history = false;
          }),
          child: const Text('100 perguntas'),
        ),
        OutlinedButton(
          onPressed: createQuestion,
          child: const Text('Criar pergunta'),
        ),
      ),
      const SizedBox(height: 6),
      TextButton(
        onPressed: () => setState(() {
          showQuestionLibrary = true;
          history = true;
        }),
        child: const Text('Meu histórico'),
      ),
    ]);
  }

  Widget questions() {
    if (!showQuestionLibrary) return dailyQuestionPage();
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
                  TextButton.icon(
                    onPressed: () =>
                        setState(() => showQuestionLibrary = false),
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('Pergunta do dia'),
                  ),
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
                            ? 'Tente outro termo ou selecione Todos os temas.'
                            : '${results.length} perguntas',
                      ),
                    ),
                  ] else ...[
                    const SizedBox(height: 8),
                    const Text('Respostas salvas neste aparelho.'),
                    if (data.answers.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          'Responda à pergunta do dia para começar seu histórico.',
                        ),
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
        inlineError: true,
      ),
    );
  }

  Future<void> answer(Question q, {String initial = ''}) async {
    await edit(
      heading: 'Responder pergunta',
      initial: initial,
      introduction: q.text,
      label: 'Sua resposta',
      limit: 4000,
      action: 'Salvar resposta',
      commit: (text, _, _) => widget.save(
        (d) => d.answers.add(
          Answer(q.id, q.text, text, now.toUtc().toIso8601String(), localId: d.newId()),
        ),
        inlineError: true,
      ),
    );
  }

  ItemKind? openKind;
  bool showLists = false;

  void openEntries(
    ItemKind kind, {
    bool includeLists = false,
    bool fromHome = false,
  }) => setState(() {
    tab = 4;
    openKind = kind;
    showLists = includeLists;
    returnHome = fromHome;
  });

  void closeEntries() => setState(() {
    openKind = null;
    if (returnHome) tab = 0;
    returnHome = false;
  });

  Widget relationship() {
    final localizations = MaterialLocalizations.of(context);
    final start = data.start;
    final wedding = data.wedding;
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
    final remaining = planDates.isEmpty
        ? null
        : daysTogether(dayKey(now), DateTime.parse(planDates.first.date));
    final shown = openKind;
    if (shown != null) {
      return page([
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: closeEntries,
            icon: const Icon(Icons.arrow_back),
            label: Text(returnHome ? 'Voltar para Início' : 'Voltar para Nós'),
          ),
        ),
        const SizedBox(height: 5),
        entryGroup(shown),
        if (showLists)
          for (final category in ListCategory.values) ...[
            const SizedBox(height: 16),
            entryGroup(ItemKind.list, category: category),
          ],
      ]);
    }
    return page([
      const Section('Nosso relacionamento'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final mode in RelationshipMode.values)
                  ChoiceChip(
                    label: Text(mode.label),
                    selected: data.mode == mode,
                    onSelected: widget.saving
                        ? null
                        : (selected) {
                            if (selected) widget.save((d) => d.mode = mode);
                          },
                  ),
              ],
            ),
            const SizedBox(height: 8),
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
            if (data.mode == RelationshipMode.marriage && start != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: pickWedding,
                icon: const Icon(Icons.favorite_border),
                label: Text(
                  wedding == null
                      ? 'Definir data de casamento'
                      : 'Casamento desde ${localizations.formatCompactDate(DateTime.parse(wedding))}',
                ),
              ),
            ],
            const SizedBox(height: 8),
            FilledButton.tonal(
              onPressed: chooseCats,
              child: const Text('Personalizar gatinhos'),
            ),
          ],
        ),
      ),
      if (planDates.isNotEmpty) const Section('Planos a dois'),
      if (planDates.isNotEmpty)
        Panel(
          child: Row(
            children: [
              Flexible(
                fit: FlexFit.loose,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    remaining == 0 ? 'Hoje' : '$remaining',
                    style: Theme.of(
                      context,
                    ).textTheme.titleLarge?.copyWith(color: colors.primary),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (remaining != 0)
                      Text(
                        remaining == 1
                            ? 'dia para a próxima data'
                            : 'dias para a próxima data',
                      ),
                    Text(
                      '${localizations.formatShortDate(DateTime.parse(planDates.first.date))} · ${planDates.first.title}',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      const Section('Listas e desejos'),
      Panel(
        child: Column(
          children: [
            shortcut(
              'Planos e listas',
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
      const Section('Seus dados'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Dados criptografados neste aparelho. O backup automático do Android está desativado.',
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: widget.saving ? null : editLocalProfile,
              icon: const Icon(Icons.person_outline),
              label: const Text('Editar meu perfil'),
            ),
            if (widget.lan != null)
              TextButton.icon(
                onPressed: lanBusy || lanPanelOpen ? null : showLanPanel,
                icon: const Icon(Icons.qr_code_2),
                label: const Text('Meu par · Rede Wi-Fi'),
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

  Widget entryGroup(ItemKind kind, {ListCategory? category}) {
    final entries = data.entries
        .where(
          (e) => e.kind == kind && (category == null || e.category == category),
        )
        .toList()
        .reversed;
    return Column(
      key: ValueKey('entry-group:${kind.name}:${category?.name ?? ''}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Section(
          category?.label ??
              (kind == ItemKind.gift
                  ? 'Presentes desejados'
                  : kind == ItemKind.goal
                  ? 'Metas em comum'
                  : kind.label),
        ),

        if (entries.isEmpty && category == null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(switch (kind) {
              ItemKind.memory =>
                'Guarde uma lembrança com uma data e os detalhes do dia.',
              ItemKind.goal =>
                'Adicione um plano com uma data para acompanhar a contagem em Nós.',
              ItemKind.gift =>
                'Anote o que gostaria de ganhar e inclua detalhes para lembrar depois.',
              ItemKind.list => '',
            }),
          ),
        if (kind == ItemKind.memory)
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => editEntry(kind),
              icon: const Icon(Icons.add),
              label: const Text('Adicionar memória'),
            ),
          )
        else
          FilledButton.tonalIcon(
            onPressed: () => editEntry(kind, category: category),
            icon: const Icon(Icons.add),
            label: Text('Adicionar ${kind.singular}'),
          ),
        for (final entry in entries)
          Padding(
            key: ValueKey('entry:${entry.id}'),
            padding: const EdgeInsets.only(top: 8),
            child: Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (kind == ItemKind.memory)
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: colors.secondaryContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Center(child: Cats(data.cats, width: 112)),
                    ),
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
                                      category: entry.category,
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
                            await editEntry(kind, entry: entry);
                          } else if (await confirm(
                                'Remover “${entry.title}”?',
                              ) &&
                              mounted) {
                            await widget.save(
                              (d) => d.entries.removeWhere(
                                (e) => e.id == entry.id,
                              ),
                            );
                          }
                        },
                        itemBuilder: (context) => [
                          const PopupMenuItem(
                            value: 'edit',
                            child: Text('Editar'),
                          ),
                          PopupMenuItem(
                            value: 'remove',
                            child: Text(
                              'Remover',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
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
                  if (entry.note.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(entry.note),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Future<void> editEntry(
    ItemKind kind, {
    Entry? entry,
    ListCategory? category,
  }) async {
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
          category: entry?.category ?? category ?? ListCategory.general,
        );
        final index = d.entries.indexWhere((e) => e.id == item.id);
        if (index == -1) {
          d.entries.add(item);
        } else {
          d.entries[index] = item;
        }
      }, inlineError: true),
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
            Center(child: Cats(data.cats, width: 168)),
            const Text('Escolham cores que combinem com vocês.'),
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

  ButtonStyle get removeStyle => FilledButton.styleFrom(
    backgroundColor: colors.error,
    foregroundColor: colors.onError,
  );

  Future<bool> confirm(String title) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(title),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              style: removeStyle,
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
      final exported = await vault.export(code);
      notify(exported ? 'Cópia criptografada salva.' : 'Exportação cancelada.');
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
    ScaffoldMessenger.of(context).clearSnackBars();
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
