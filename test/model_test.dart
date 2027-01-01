import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/model.dart';
import 'package:miau_couple/questions.dart';

void main() {
  test('welcome marker migrates legacy snapshots without re-onboarding', () {
    final legacy = jsonDecode(CoupleData().encode()) as Map<String, dynamic>;
    expect(legacy.containsKey('welcomeStep'), isFalse);
    expect(legacy.containsKey('profile'), isFalse);
    expect(
      CoupleData.decode(jsonEncode(legacy)).welcomeStep,
      WelcomeStep.complete,
    );
    final data = CoupleData.fresh();
    expect(data.welcomeStep, WelcomeStep.intro);
    data.welcomeStep = WelcomeStep.relationship;
    data.profile = const LocalProfile(
      name: 'Nome de fixture',
      pronouns: 'elu/delu',
      gender: 'identidade autodescrita',
      orientation: 'orientação autodescrita',
    );
    data.mode = RelationshipMode.marriage;
    data.start = '2024-02-29';
    data.wedding = '2024-03-01';
    final restored = CoupleData.decode(data.encode());
    expect(restored.welcomeStep, WelcomeStep.relationship);
    expect(restored.profile.toJson(), data.profile.toJson());
    expect(restored.mode, RelationshipMode.marriage);
    expect(restored.start, '2024-02-29');
    expect(restored.wedding, '2024-03-01');
    restored.welcomeStep = WelcomeStep.complete;
    restored.profile = const LocalProfile();
    expect(CoupleData.decode(restored.encode()).profile.isEmpty, isTrue);
    expect(
      CoupleData.decode(restored.encode()).welcomeStep,
      WelcomeStep.complete,
    );
    expect(const LocalProfile(gender: 'x\n').isValid, isFalse);
    expect(LocalProfile(name: List.filled(321, 'a').join()).isValid, isFalse);
  });

  test('100 perguntas neste aparelho, agrupadas e pesquisáveis', () {
    expect(builtInQuestions, hasLength(100));
    expect(builtInQuestions.map((q) => q.id).toSet(), hasLength(100));
    expect(builtInQuestions.map((q) => q.text).toSet(), hasLength(100));
    expect(topics.values, everyElement(hasLength(10)));
    expect(
      searchQuestions(builtInQuestions, query: 'corpo inexistente'),
      isEmpty,
    );
    expect(searchQuestions(builtInQuestions, query: 'almoco'), isEmpty);
    expect(
      searchQuestions(builtInQuestions, query: 'CORRIDA', theme: 'Carinho'),
      hasLength(1),
    );
    expect(
      searchQuestions(
        builtInQuestions,
        query: 'intimidade confianca',
        theme: 'Intimidade e confiança',
      ),
      hasLength(10),
    );
  });

  test('dias juntos são civis e escolha de modo muda a seleção temática', () {
    expect(daysTogether('2024-02-28', DateTime(2024, 3, 1, 23)), 2);
    expect(daysTogether('2026-12-31', DateTime(2026, 12, 30)), 0);
    final data = CoupleData();
    final date = DateTime(2020, 1, 3);
    expect(data.daily(date).theme, 'Namoro');
    data.mode = RelationshipMode.marriage;
    expect(data.daily(date).theme, 'Casamento');
  });

  test(
    'snapshot reabre todos os registros pessoais e rejeita versão desconhecida',
    () {
      final data = CoupleData()
        ..start = '2024-02-29'
        ..dark = true
        ..cats = 'lilas-rosa'
        ..mode = RelationshipMode.marriage
        ..intimateDays.add('2024-03-01')
        ..moods['2024-03-02'] = Mood.love;
      final question = Question(
        data.newId(),
        'Personalizadas',
        'Pergunta sintética 🐾',
      );
      data.customQuestions.add(question);
      data.answers.add(
        Answer(
          question.id,
          question.text,
          'Resposta sintética ç',
          '2024-03-03T10:00:00Z',
        ),
      );
      for (final kind in ItemKind.values) {
        data.entries.add(
          Entry(
            data.newId(),
            kind,
            'Item ${kind.name}',
            'Detalhe',
            '2024-03-04',
            done: true,
          ),
        );
      }
      final restored = CoupleData.decode(data.encode());
      expect(restored.encode(), data.encode());
      expect(restored.newId(), 'local-6');
      expect(() => CoupleData.decode('{"version":2}'), throwsFormatException);
    },
  );
  test('legacy dates are preserved without inventing a wedding', () {
    final legacy = CoupleData()..start = '2024-02-29';
    final restored = CoupleData.decode(legacy.encode());
    expect(restored.start, '2024-02-29');
    expect(restored.wedding, isNull);
    expect(
      validRelationshipDates(restored.start, null, DateTime(2026, 1, 1)),
      isTrue,
    );
    expect(
      validRelationshipDates('2024-02-29', '2024-03-01', DateTime(2026, 1, 1)),
      isTrue,
    );
    expect(
      validRelationshipDates('2024-02-29', '2024-02-28', DateTime(2026, 1, 1)),
      isFalse,
    );
    expect(
      validRelationshipDates('2024-02-29', '2026-01-02', DateTime(2026, 1, 1)),
      isFalse,
    );
    expect(
      validRelationshipDates('2024-02-30', null, DateTime(2026, 1, 1)),
      isFalse,
    );
    expect(
      validRelationshipDates(null, '2024-03-01', DateTime(2026, 1, 1)),
      isFalse,
    );
    restored.wedding = '2024-03-01';
    expect(CoupleData.decode(restored.encode()).wedding, '2024-03-01');
    final data = CoupleData()
      ..entries.add(Entry('old', ItemKind.list, 'Legacy', '', ''));
    data.entries.add(
      Entry('new', ItemKind.list, 'Film', '', '', category: ListCategory.films),
    );
    final roundtrip = CoupleData.decode(data.encode());
    expect(roundtrip.entries.first.category, ListCategory.general);
    expect(roundtrip.entries.last.category, ListCategory.films);
    expect(roundtrip.entries.map((e) => e.id), ['old', 'new']);
  });
  test('themeMode defaults to system and preserves legacy dark snapshots', () {
    final fresh = CoupleData.fresh();
    expect(fresh.themeMode, ThemePreference.system);
    expect(fresh.dark, isFalse);
    expect(CoupleData.decode(fresh.encode()).themeMode, ThemePreference.system);
    fresh.themeMode = ThemePreference.dark;
    expect(fresh.dark, isTrue);
    expect(CoupleData.decode(fresh.encode()).themeMode, ThemePreference.dark);
    final rawLegacy =
        fresh.encode().replaceAll('"themeMode":"dark",', '');
    expect(CoupleData.decode(rawLegacy).themeMode, ThemePreference.dark);
    final rawLegacyLight =
        rawLegacy.replaceAll('"dark":true', '"dark":false');
    expect(CoupleData.decode(rawLegacyLight).themeMode, ThemePreference.light);
    expect(ThemePreference.light.next, ThemePreference.dark);
    expect(ThemePreference.dark.next, ThemePreference.system);
    expect(ThemePreference.system.next, ThemePreference.light);
  });
  test('new moods and emoji reactions/comments round-trip in CoupleData', () {
    final data = CoupleData()
      ..moods['2026-12-31'] = Mood.miss
      ..moods['2026-12-30'] = Mood.calm
      ..moods['2026-12-29'] = Mood.tired
      ..moods['2026-12-28'] = Mood.anxious
      ..reactions['memory:abc'] = RecordReaction(
        liked: true,
        comments: [const RecordComment('local-1', 'Amei esse dia ❤️🥰', '2026-12-31T12:00:00Z')],
      );
    final restored = CoupleData.decode(data.encode());
    expect(restored.moods['2026-12-31'], Mood.miss);
    expect(restored.moods['2026-12-30'], Mood.calm);
    expect(restored.moods['2026-12-29'], Mood.tired);
    expect(restored.moods['2026-12-28'], Mood.anxious);
    expect(restored.reactions['memory:abc']?.liked, isTrue);
    expect(
      restored.reactions['memory:abc']?.comments.single.text,
      'Amei esse dia ❤️🥰',
    );
  });
  test('all 35 moods, categories, 3-mood selection, note and needs round-trip', () {
    expect(Mood.values.length, 35);
    final categorizedCount = MoodCategory.values
        .expand(Mood.byCategory)
        .toSet()
        .length;
    expect(categorizedCount, 35);
    expect(Mood.thoughtful.label, 'Pensativo(a)');
    expect(Mood.inLove.asset, 'assets/emotions/emotion_in_love.png');
    expect(Mood.needAffection.asset, 'assets/emotions/emotion_need_affection.png');

    final data = CoupleData()
      ..setMoodEntry(
        '2027-01-01',
        [Mood.miss, Mood.happy, Mood.anxious, Mood.thoughtful],
        note: 'Dia corrido mas pensando em você ❤️',
        needs: [MoodNeed.hug, MoodNeed.listen, MoodNeed.hug],
      );
    final restored = CoupleData.decode(data.encode());
    expect(restored.moodsFor('2027-01-01'), [Mood.miss, Mood.happy, Mood.anxious]);
    expect(restored.moodDetails['2027-01-01']?.note, 'Dia corrido mas pensando em você ❤️');
    expect(restored.moodDetails['2027-01-01']?.needs, [MoodNeed.hug, MoodNeed.listen]);
  });
}
