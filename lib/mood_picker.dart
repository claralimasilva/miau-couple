// Keep the existing Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'model.dart';

class MoodSelectionResult {
  const MoodSelectionResult({
    required this.moods,
    required this.note,
    required this.needs,
  });

  final List<Mood> moods;
  final String note;
  final List<MoodNeed> needs;
}

class MoodPickerSheet extends StatefulWidget {
  const MoodPickerSheet({
    super.key,
    required this.initialMoods,
    required this.initialNote,
    required this.initialNeeds,
  });

  final List<Mood> initialMoods;
  final String initialNote;
  final List<MoodNeed> initialNeeds;

  @override
  State<MoodPickerSheet> createState() => _MoodPickerSheetState();
}

class _MoodPickerSheetState extends State<MoodPickerSheet> {
  late final List<Mood> selectedMoods = List<Mood>.from(widget.initialMoods);
  late final List<MoodNeed> selectedNeeds = List<MoodNeed>.from(
    widget.initialNeeds,
  );
  late final TextEditingController noteController = TextEditingController(
    text: widget.initialNote,
  );
  late MoodCategory activeCategory = widget.initialMoods.isNotEmpty
      ? widget.initialMoods.first.category
      : MoodCategory.love;

  @override
  void dispose() {
    noteController.dispose();
    super.dispose();
  }

  void toggleMood(Mood mood) {
    setState(() {
      if (selectedMoods.contains(mood)) {
        selectedMoods.remove(mood);
      } else if (selectedMoods.length < 3) {
        selectedMoods.add(mood);
      }
    });
  }

  void toggleNeed(MoodNeed need) {
    setState(() {
      if (selectedNeeds.contains(need)) {
        selectedNeeds.remove(need);
      } else {
        selectedNeeds.add(need);
      }
    });
  }

  void save() {
    if (selectedMoods.isEmpty) return;
    Navigator.pop(
      context,
      MoodSelectionResult(
        moods: List<Mood>.unmodifiable(selectedMoods),
        note: noteController.text.trim(),
        needs: List<MoodNeed>.unmodifiable(selectedNeeds),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final categoryMoods = Mood.byCategory(activeCategory);

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.9,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          'Seu humor hoje',
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '${selectedMoods.length}/3',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: colors.onPrimaryContainer,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Escolha até 3 emoções que representam como você está agora.',
                        style: theme.textTheme.bodySmall,
                      ),
                      if (selectedMoods.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final m in selectedMoods)
                              InputChip(
                                avatar: Image.asset(
                                  m.asset,
                                  width: 22,
                                  height: 22,
                                  excludeFromSemantics: true,
                                ),
                                label: Text(m.label),
                                onDeleted: () => toggleMood(m),
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final cat in MoodCategory.values) ...[
                              ChoiceChip(
                                label: Text(cat.label),
                                selected: activeCategory == cat,
                                showCheckmark: false,
                                onSelected: (_) =>
                                    setState(() => activeCategory = cat),
                              ),
                              if (cat != MoodCategory.values.last)
                                const SizedBox(width: 6),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final textScale = MediaQuery.textScalerOf(
                            context,
                          ).scale(14);
                          final cols =
                              constraints.maxWidth >= 340 && textScale < 21
                              ? 3
                              : 2;
                          const spacing = 8.0;
                          final tileWidth =
                              (constraints.maxWidth - spacing * (cols - 1)) /
                              cols;
                          return Wrap(
                            spacing: spacing,
                            runSpacing: spacing,
                            children: [
                              for (final mood in categoryMoods)
                                SizedBox(
                                  width: tileWidth,
                                  child: _MoodTile(
                                    mood: mood,
                                    selected: selectedMoods.contains(mood),
                                    disabled:
                                        !selectedMoods.contains(mood) &&
                                        selectedMoods.length >= 3,
                                    onTap: () => toggleMood(mood),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 18),
                      const Divider(),
                      const SizedBox(height: 10),
                      Text(
                        'Quer explicar o sentimento? (opcional)',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: noteController,
                        maxLength: 500,
                        minLines: 1,
                        maxLines: 3,
                        textCapitalization: TextCapitalization.sentences,
                        enableSuggestions: true,
                        autocorrect: false,
                        enableIMEPersonalizedLearning: false,
                        decoration: const InputDecoration(
                          hintText: 'Conte um pouco do que está sentindo…',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'O que preciso agora?',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Opcional · compartilhável com seu par',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final need in MoodNeed.values)
                            FilterChip(
                              label: Text(need.label),
                              selected: selectedNeeds.contains(need),
                              onSelected: (_) => toggleNeed(need),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancelar'),
                      ),
                      FilledButton(
                        onPressed: selectedMoods.isEmpty ? null : save,
                        child: const Text('Salvar humor'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MoodTile extends StatelessWidget {
  const _MoodTile({
    required this.mood,
    required this.selected,
    required this.disabled,
    required this.onTap,
  });

  final Mood mood;
  final bool selected;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: mood.label,
      child: Opacity(
        opacity: disabled ? 0.45 : 1.0,
        child: Material(
          color: selected ? colors.primaryContainer : colors.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: selected ? colors.primary : colors.outlineVariant,
              width: selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: disabled ? null : onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 88),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Image.asset(
                      mood.asset,
                      width: 44,
                      height: 44,
                      excludeFromSemantics: true,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      mood.label,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: selected
                            ? FontWeight.bold
                            : FontWeight.w600,
                        color: selected ? colors.onPrimaryContainer : null,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
