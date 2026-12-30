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

enum WelcomeStep { intro, profile, relationship, connect, complete }

/// The person's own optional self-description, saved only inside the local
/// encrypted vault. This is never passed to LanLink.
class LocalProfile {
  const LocalProfile({
    this.name = '',
    this.pronouns = '',
    this.gender = '',
    this.orientation = '',
  });

  static const maxLength = 80;
  static const maxCodeUnits = 320;
  final String name;
  final String pronouns;
  final String gender;
  final String orientation;

  static bool validField(String value) =>
      value.length <= maxCodeUnits &&
      !value.contains(RegExp(r'[\x00-\x1f\x7f]'));

  bool get isValid => [name, pronouns, gender, orientation].every(validField);

  bool get isEmpty =>
      name.isEmpty && pronouns.isEmpty && gender.isEmpty && orientation.isEmpty;

  Map<String, String> toJson() {
    if (!isValid) throw const FormatException('Perfil local inválido');
    return {
      if (name.isNotEmpty) 'name': name,
      if (pronouns.isNotEmpty) 'pronouns': pronouns,
      if (gender.isNotEmpty) 'gender': gender,
      if (orientation.isNotEmpty) 'orientation': orientation,
    };
  }

  factory LocalProfile.fromJson(Map<String, dynamic> json) {
    String field(String key) {
      final value = json[key];
      if (value == null) return '';
      if (value is! String || !validField(value)) {
        throw const FormatException('Perfil local inválido');
      }
      return value;
    }

    return LocalProfile(
      name: field('name'),
      pronouns: field('pronouns'),
      gender: field('gender'),
      orientation: field('orientation'),
    );
  }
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
  Answer(this.questionId, this.question, this.text, this.when, {this.localId});

  final String questionId;
  final String question;
  final String text;
  final String when;
  // Stable local identity; old encrypted snapshots can omit it. The sharing
  // adapter must require a persisted ID before reserving a network ID.
  final String? localId;

  factory Answer.fromJson(Map<String, dynamic> json) =>
      Answer(json['questionId'], json['question'], json['text'], json['when'], localId: json['localId']);

  Map<String, dynamic> toJson() => {
    'questionId': questionId,
    'question': question,
    'text': text,
    'when': when,
    if (localId != null) 'localId': localId,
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

class CalendarEvent {
  CalendarEvent(this.id, this.day, this.title, this.note) {
    if (!RegExp(r'^local-[0-9]+$').hasMatch(id) ||
        !isCivilDate(day) || title.trim().isEmpty ||
        title.length > 640 || note.length > 4000) {
      throw const FormatException('Evento de calendário inválido');
    }
  }
  final String id, day, title, note;

  factory CalendarEvent.fromJson(Map<String, dynamic> json) =>
      CalendarEvent(json['id'], json['day'], json['title'], json['note']);

  Map<String, String> toJson() => {
    'id': id,
    'day': day,
    'title': title,
    'note': note,
  };
}

class CoupleData {
  RelationshipMode mode = RelationshipMode.dating;
  WelcomeStep welcomeStep = WelcomeStep.complete;
  LocalProfile profile = const LocalProfile();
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
  final calendarEvents = <CalendarEvent>[];

  String newId() => 'local-${nextId++}';

  /// Call inside the existing encrypted Vault.save transaction before
  /// allowing a previously saved answer to be selected for sharing.
  /// No content/ordering/date changes and no automatic network action.
  void assignAnswerIds() {
    final seen = <String>{};
    for (final answer in answers) {
      if (answer.localId case final String id) {
        if (!RegExp(r'^local-[0-9]+$').hasMatch(id) || !seen.add(id)) {
          throw const FormatException('Identidade de resposta inválida');
        }
      }
    }
    for (var index = 0; index < answers.length; index++) {
      final answer = answers[index];
      if (answer.localId != null) continue;
      final id = newId();
      if (!seen.add(id)) {
        throw const FormatException('Identidade de resposta duplicada');
      }
      answers[index] = Answer(
        answer.questionId, answer.question, answer.text, answer.when,
        localId: id,
      );
    }
  }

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
    if (welcomeStep != WelcomeStep.complete) 'welcomeStep': welcomeStep.name,
    if (!profile.isEmpty) 'profile': profile.toJson(),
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
    if (calendarEvents.isNotEmpty)
      'calendarEvents': calendarEvents.map((e) => e.toJson()).toList(),
  });

  factory CoupleData.decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    if (json['version'] != 1)
      throw const FormatException('Versão de dados desconhecida');
    return CoupleData()
      ..mode = RelationshipMode.values.byName(json['mode'])
      // Old encrypted snapshots have no welcome marker: keep them usable.
      ..welcomeStep = json['welcomeStep'] == null
          ? WelcomeStep.complete
          : WelcomeStep.values.byName(json['welcomeStep'])
      ..profile = json['profile'] == null
          ? const LocalProfile()
          : LocalProfile.fromJson(json['profile'] as Map<String, dynamic>)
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
      ..entries.addAll((json['entries'] as List).map((e) => Entry.fromJson(e)))
      ..calendarEvents.addAll(
        (json['calendarEvents'] as List? ?? const []).map((e) => CalendarEvent.fromJson(e)),
      );
  }

  CoupleData();

  CoupleData.fresh() {
    welcomeStep = WelcomeStep.intro;
  }
}
