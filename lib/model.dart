import 'dart:convert';

import 'questions.dart';

enum RelationshipMode {
  dating(
    'Namoro',
    'Ideias de encontros e conversas para seguir se conhecendo.',
  ),
  marriage('Casamento', 'Rituais da vida a dois, rotina e planos em comum.'),
  together('Juntos', 'Perguntas sobre a relação, sem definir um rótulo.');

  const RelationshipMode(this.label, this.description);
  final String label;
  final String description;
}

enum Mood {
  happy('Feliz'),
  love('Com carinho'),
  sad('Triste'),
  angry('Com raiva'),
  scared('Com medo'),
  shocked('De surpresa');

  const Mood(this.label);
  final String label;
}

enum ItemKind {
  memory('Memórias', 'memória'),
  goal('Metas', 'meta'),
  list('Listas', 'item da lista'),
  gift('Meus desejos', 'desejo');

  const ItemKind(this.label, this.singular);
  final String label;
  final String singular;
}

enum ListCategory {
  general('Outras listas'),
  films('Filmes e séries'),
  restaurants('Restaurantes'),
  wishes('Lista de desejos');

  const ListCategory(this.label);
  final String label;
}

String dayKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

int daysTogether(String start, DateTime now) => DateTime.parse(
  '${dayKey(now)}T00:00:00Z',
).difference(DateTime.parse('${start}T00:00:00Z')).inDays.clamp(0, 3650000);

bool isCivilDate(String value) {
  final parsed = DateTime.tryParse(value);
  return parsed != null && dayKey(parsed) == value && parsed.year >= 1900;
}

bool validRelationshipDates(String? start, String? wedding, DateTime today) {
  final last = dayKey(today);
  if (start != null && (!isCivilDate(start) || start.compareTo(last) > 0)) {
    return false;
  }
  return wedding == null ||
      (start != null &&
          isCivilDate(wedding) &&
          wedding.compareTo(start) >= 0 &&
          wedding.compareTo(last) <= 0);
}

class Answer {
  Answer(this.questionId, this.question, this.text, this.when);

  final String questionId;
  final String question;
  final String text;
  final String when;

  factory Answer.fromJson(Map<String, dynamic> json) =>
      Answer(json['questionId'], json['question'], json['text'], json['when']);

  Map<String, dynamic> toJson() => {
    'questionId': questionId,
    'question': question,
    'text': text,
    'when': when,
  };
}

class Entry {
  Entry(
    this.id,
    this.kind,
    this.title,
    this.note,
    this.date, {
    this.done = false,
    this.category = ListCategory.general,
  });

  final String id;
  final ItemKind kind;
  final String title;
  final String note;
  final String date;
  final bool done;
  final ListCategory category;

  factory Entry.fromJson(Map<String, dynamic> json) => Entry(
    json['id'],
    ItemKind.values.byName(json['kind']),
    json['title'],
    json['note'],
    json['date'],
    done: json['done'],
    category: json['category'] == null
        ? ListCategory.general
        : ListCategory.values.byName(json['category']),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'title': title,
    'note': note,
    'date': date,
    'done': done,
    if (category != ListCategory.general) 'category': category.name,
  };
}

class CoupleData {
  RelationshipMode mode = RelationshipMode.dating;
  bool dark = false;
  String? start;
  String? wedding;
  String? skippedDailyKey;
  String cats = 'rosa-lilas';
  int nextId = 1;
  final moods = <String, Mood>{};
  final intimateDays = <String>{};
  final customQuestions = <Question>[];
  final answers = <Answer>[];
  final entries = <Entry>[];

  String newId() => 'local-${nextId++}';

  Question daily(DateTime now) {
    final option = mode == RelationshipMode.dating ? 'Namoro' : 'Casamento';
    final offset = DateTime.utc(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime.utc(2020)).inDays;
    final themed = builtInQuestions.where((q) => q.theme == option).toList();
    final common = builtInQuestions
        .where((q) => q.theme != 'Namoro' && q.theme != 'Casamento')
        .toList();
    if (mode == RelationshipMode.together)
      return common[offset % common.length];
    return offset.isEven
        ? themed[(offset ~/ 2) % themed.length]
        : common[(offset ~/ 2) % common.length];
  }

  String encode() => jsonEncode({
    'version': 1,
    'mode': mode.name,
    'dark': dark,
    'start': start,
    'wedding': ?wedding,
    'skippedDailyKey': ?skippedDailyKey,
    'cats': cats,
    'nextId': nextId,
    'moods': moods.map((key, value) => MapEntry(key, value.name)),
    'intimateDays': intimateDays.toList(),
    'questions': [
      for (final q in customQuestions)
        {'id': q.id, 'theme': q.theme, 'text': q.text},
    ],
    'answers': answers.map((e) => e.toJson()).toList(),
    'entries': entries.map((e) => e.toJson()).toList(),
  });

  factory CoupleData.decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    if (json['version'] != 1)
      throw const FormatException('Versão de dados desconhecida');
    return CoupleData()
      ..mode = RelationshipMode.values.byName(json['mode'])
      ..dark = json['dark']
      ..start = json['start']
      ..wedding = json['wedding']
      ..skippedDailyKey = json['skippedDailyKey']
      ..cats = json['cats']
      ..nextId = json['nextId']
      ..moods.addAll(
        (json['moods'] as Map<String, dynamic>).map(
          (key, value) => MapEntry(key, Mood.values.byName(value)),
        ),
      )
      ..intimateDays.addAll((json['intimateDays'] as List).cast<String>())
      ..customQuestions.addAll(
        (json['questions'] as List).map(
          (q) => Question(q['id'], q['theme'], q['text']),
        ),
      )
      ..answers.addAll((json['answers'] as List).map((e) => Answer.fromJson(e)))
      ..entries.addAll((json['entries'] as List).map((e) => Entry.fromJson(e)));
  }

  CoupleData();
}
