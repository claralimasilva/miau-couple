import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/model.dart';
import 'package:miau_couple/questions.dart';

void main() {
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
}
