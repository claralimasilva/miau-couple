import 'dart:convert';
import 'dart:math';

import 'questions.dart';

enum RelationshipMode {
  dating(
    'Namoro',
    'Ideias de encontros e conversas para seguir se conhecendo.',
  ),
  marriage('Casamento', 'Rituais da vida a dois, rotina e planos em comum.'),
  together(
    'Juntos',
    'Estamos em um relacionamento, sem definir como namoro ou casamento.',
  );

  const RelationshipMode(this.label, this.description);
  final String label;
  final String description;
}

enum MoodCategory {
  love('Amor e conexão'),
  energy('Energia e leveza'),
  reflection('Reflexão e cansaço'),
  difficult('Momentos difíceis');

  const MoodCategory(this.label);
  final String label;
}

enum Mood {
  // Amor e conexão (9)
  happy('Feliz', MoodCategory.love),
  love('Com carinho', MoodCategory.love),
  inLove('Apaixonado(a)', MoodCategory.love, 'in_love'),
  cherished('Acolhido(a)', MoodCategory.love),
  grateful('Grato(a)', MoodCategory.love),
  miss('Com saudade', MoodCategory.love),
  needAffection('Precisando de carinho', MoodCategory.love, 'need_affection'),
  desire('Com desejo', MoodCategory.love),
  touched('Emocionado(a)', MoodCategory.love),
  // Energia e leveza (7)
  calm('Tranquilo(a)', MoodCategory.energy),
  excited('Animado(a)', MoodCategory.energy),
  confident('Confiante', MoodCategory.energy),
  playful('Brincalhão(ona)', MoodCategory.energy),
  proud('Orgulhoso(a)', MoodCategory.energy),
  relieved('Aliviado(a)', MoodCategory.energy),
  shocked('De surpresa', MoodCategory.energy),
  // Reflexão e cansaço (7)
  thoughtful('Pensativo(a)', MoodCategory.reflection),
  neutral('Neutro(a)', MoodCategory.reflection),
  confused('Confuso(a)', MoodCategory.reflection),
  tired('Com sono', MoodCategory.reflection),
  exhausted('Exausto(a)', MoodCategory.reflection),
  bored('Entediado(a)', MoodCategory.reflection),
  sensitive('Sensível', MoodCategory.reflection),
  // Momentos difíceis (12)
  anxious('Ansioso(a)', MoodCategory.difficult),
  stressed('Estressado(a)', MoodCategory.difficult),
  overwhelmed('Sobrecarregado(a)', MoodCategory.difficult),
  sad('Triste', MoodCategory.difficult),
  discouraged('Desanimado(a)', MoodCategory.difficult),
  hurt('Magoado(a)', MoodCategory.difficult),
  lonely('Solitário(a)', MoodCategory.difficult),
  angry('Com raiva', MoodCategory.difficult),
  frustrated('Frustrado(a)', MoodCategory.difficult),
  jealous('Com ciúmes', MoodCategory.difficult),
  scared('Com medo', MoodCategory.difficult),
  embarrassed('Com vergonha', MoodCategory.difficult);

  const Mood(this.label, this.category, [this.fileKey]);
  final String label;
  final MoodCategory category;
  final String? fileKey;

  String get asset => 'assets/emotions/emotion_${fileKey ?? name}.png';

  static List<Mood> byCategory(MoodCategory category) =>
      values.where((m) => m.category == category).toList(growable: false);
}

enum MoodNeed {
  hug('Quero um abraço'),
  talk('Preciso conversar'),
  alone('Quero ficar um pouco sozinho(a)'),
  support('Preciso de apoio'),
  qualityTime('Quero passar tempo com você'),
  vent('Preciso desabafar'),
  affection('Quero receber carinho'),
  celebrate('Quero comemorar algo com você'),
  listen('Só quero que você me escute');

  const MoodNeed(this.label);
  final String label;
}

class MoodDetails {
  const MoodDetails({
    this.extras = const [],
    this.note = '',
    this.needs = const [],
  });

  final List<Mood> extras;
  final String note;
  final List<MoodNeed> needs;

  bool get isEmpty => extras.isEmpty && note.isEmpty && needs.isEmpty;

  Map<String, dynamic> toJson() => {
    if (extras.isNotEmpty) 'extras': [for (final m in extras) m.name],
    if (note.isNotEmpty) 'note': note,
    if (needs.isNotEmpty) 'needs': [for (final n in needs) n.name],
  };

  factory MoodDetails.fromJson(Map<String, dynamic> json) => MoodDetails(
    extras: ((json['extras'] as List?) ?? const [])
        .map((e) => Mood.values.byName(e as String))
        .take(2)
        .toList(),
    note: (json['note'] as String?) ?? '',
    needs: ((json['needs'] as List?) ?? const [])
        .map((e) => MoodNeed.values.byName(e as String))
        .toList(),
  );
}

enum WelcomeStep { intro, profile, relationship, connect, complete }

enum ThemePreference {
  light('Tema claro'),
  dark('Tema escuro'),
  system('Tema automático');

  const ThemePreference(this.label);
  final String label;

  ThemePreference get next => switch (this) {
    ThemePreference.light => ThemePreference.dark,
    ThemePreference.dark => ThemePreference.system,
    ThemePreference.system => ThemePreference.light,
  };
}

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
  restaurants('Lugares que quero visitar'),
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
  Answer(this.questionId, this.question, this.text, this.when, {this.localId,this.peerQuestion=false,this.questionPeer,this.questionEpoch});

  final String questionId;
  final String question;
  final String text;
  final String when;
  // Stable local identity; old encrypted snapshots can omit it. The sharing
  // adapter must require a persisted ID before reserving a network ID.
  final String? localId;
  /// Peer-authored prompt provenance. The transport identifiers stay in the
  /// encrypted local vault and are stripped from personal backup exports.
  /// Restored older peer answers without identity remain local-only.
  final bool peerQuestion;
  final String? questionPeer,questionEpoch;

  factory Answer.fromJson(Map<String, dynamic> json) =>
      Answer(json['questionId'], json['question'], json['text'], json['when'], localId: json['localId'],
        peerQuestion:json['peerQuestion']==true,questionPeer:json['questionPeer'],questionEpoch:json['questionEpoch']);

  Map<String, dynamic> toJson() => {
    'questionId': questionId,
    'question': question,
    'text': text,
    'when': when,
    if (localId != null) 'localId': localId,
    if(peerQuestion)'peerQuestion':true,
    if(peerQuestion&&questionPeer!=null)'questionPeer':questionPeer,
    if(peerQuestion&&questionEpoch!=null)'questionEpoch':questionEpoch,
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

  factory Entry.fromJson(Map<String, dynamic> json) {
    final done = json['done'];
    if (done is! bool) throw const FormatException('Estado do item inválido');
    return Entry(
      json['id'],
      ItemKind.values.byName(json['kind']),
      json['title'],
      json['note'],
      json['date'],
      done: done,
      category: json['category'] == null
          ? ListCategory.general
          : ListCategory.values.byName(json['category']),
    );
  }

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

class SoloDailyAssignment {
  const SoloDailyAssignment(this.day,this.question);
  final String day;
  final Question question;
  Map<String,Object> toJson()=>{'day':day,'id':question.id,'theme':question.theme,'text':question.text};
  factory SoloDailyAssignment.fromJson(Map<String,dynamic> row) {
    final day=row['day'],id=row['id'],theme=row['theme'],text=row['text'];
    if(day is! String||!isCivilDate(day)||id is! String||id.isEmpty||id.length>160||
       theme is! String||theme.isEmpty||theme.length>120||text is! String||text.trim().isEmpty||text.length>1600) {
      throw const FormatException('Histórico de pergunta inválido');
    }
    return SoloDailyAssignment(day,Question(id,theme,text));
  }
}

class RecordComment {
  const RecordComment(this.id, this.text, this.when);
  final String id;
  final String text;
  final String when;

  Map<String, String> toJson() => {'id': id, 'text': text, 'when': when};

  factory RecordComment.fromJson(Map<String, dynamic> json) => RecordComment(
    json['id'] as String,
    json['text'] as String,
    json['when'] as String,
  );
}

class RecordReaction {
  RecordReaction({this.liked = false, List<RecordComment>? comments})
    : comments = comments ?? [];
  bool liked;
  final List<RecordComment> comments;

  bool get isEmpty => !liked && comments.isEmpty;

  Map<String, Object> toJson() => {
    if (liked) 'liked': true,
    if (comments.isNotEmpty)
      'comments': comments.map((c) => c.toJson()).toList(),
  };

  factory RecordReaction.fromJson(Map<String, dynamic> json) => RecordReaction(
    liked: json['liked'] == true,
    comments: (json['comments'] as List? ?? const [])
        .map((e) => RecordComment.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(),
  );
}

class CoupleData {
  RelationshipMode mode = RelationshipMode.dating;
  WelcomeStep welcomeStep = WelcomeStep.complete;
  LocalProfile profile = const LocalProfile();
  ThemePreference themeMode = ThemePreference.system;
  bool get dark => themeMode == ThemePreference.dark;
  set dark(bool value) =>
      themeMode = value ? ThemePreference.dark : ThemePreference.light;
  String? start;
  String? wedding;
  String? skippedDailyKey;
  String cats = 'rosa-lilas';
  int nextId = 1;
  final moods = <String, Mood>{};
  final moodDetails = <String, MoodDetails>{};

  List<Mood> moodsFor(String day) {
    final primary = moods[day];
    if (primary == null) return const [];
    final extras = moodDetails[day]?.extras ?? const [];
    return [primary, for (final m in extras) if (m != primary) m].take(3).toList();
  }

  void setMoodEntry(
    String day,
    List<Mood> selected, {
    String note = '',
    List<MoodNeed> needs = const [],
  }) {
    if (selected.isEmpty) {
      moods.remove(day);
      moodDetails.remove(day);
      return;
    }
    final unique = <Mood>[];
    for (final m in selected) {
      if (!unique.contains(m) && unique.length < 3) unique.add(m);
    }
    moods[day] = unique.first;
    final cleanNote = note.trim();
    final uniqueNeeds = <MoodNeed>[];
    for (final n in needs) {
      if (!uniqueNeeds.contains(n)) uniqueNeeds.add(n);
    }
    final details = MoodDetails(
      extras: unique.skip(1).toList(),
      note: cleanNote.length > 500 ? cleanNote.substring(0, 500) : cleanNote,
      needs: uniqueNeeds,
    );
    if (details.isEmpty) {
      moodDetails.remove(day);
    } else {
      moodDetails[day] = details;
    }
  }
  final intimateDays = <String>{};
  final customQuestions = <Question>[];
  final answers = <Answer>[];
  final entries = <Entry>[];
  final calendarEvents = <CalendarEvent>[];
  final soloQuestions = <String,SoloDailyAssignment>{};
  final soloCycleUsed = <String>{};
  final reactions = <String, RecordReaction>{};
  String? soloCycleStart;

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
        localId: id,peerQuestion:answer.peerQuestion,questionPeer:answer.questionPeer,questionEpoch:answer.questionEpoch,
      );
    }
  }

  /// Local-only random schedule. Save the candidate in the encrypted
  /// personal vault before showing the question. Paired DAILY has its own
  /// authoritative native schedule; never upload this history.
  Question ensureSoloDaily(DateTime now,{int Function(int)? choose}) {
    final day=dayKey(now);
    final existing=soloQuestions[day];
    if(existing!=null)return existing.question;
    if(soloQuestions.keys.any((d)=>d.compareTo(day)>0)) {
      final latest=soloQuestions.keys.reduce((a,b)=>a.compareTo(b)>=0?a:b);
      return soloQuestions[latest]!.question;
    }
    if(soloQuestions.length>=3650) {
      throw const FormatException('Histórico de perguntas indisponível para esta data');
    }
    final eligible=[
      for(final q in builtInQuestions)
        if((q.theme!='Namoro'&&q.theme!='Casamento')||
            (q.theme=='Namoro'&&mode==RelationshipMode.dating)||
            (q.theme=='Casamento'&&mode==RelationshipMode.marriage))q,
      ...customQuestions,
    ];
    if(eligible.isEmpty||eligible.length>512||
       eligible.map((q)=>q.id).toSet().length!=eligible.length) {
      throw const FormatException('Lista de perguntas inválida');
    }
    var choices=eligible.where((q)=>!soloCycleUsed.contains(q.id)).toList();
    final reset=choices.isEmpty;
    if(reset)choices=eligible;
    // On first upgrade preserve a question already answered/paused today.
    final previous=daily(now);
    final keep=soloQuestions.isEmpty&&(
      skippedDailyKey=='$day:${previous.id}'||
      answers.any((a)=>a.questionId==previous.id&&a.question==previous.text&&
        dayKey(DateTime.parse(a.when).toLocal())==day));
    Question selected;
    if(keep&&choices.any((q)=>q.id==previous.id&&q.text==previous.text)) {
      selected=previous;
    } else {
      final index=(choose??Random.secure().nextInt)(choices.length);
      if(index<0||index>=choices.length)throw const FormatException('Sorteio inválido');
      selected=choices[index];
    }
    if(!reset&&soloCycleUsed.length>=4096)throw const FormatException('Limite do ciclo de perguntas');
    if(reset||soloCycleStart==null){soloCycleUsed.clear();soloCycleStart=day;}
    soloCycleUsed.add(selected.id);
    soloQuestions[day]=SoloDailyAssignment(day,selected);
    return selected;
  }

  void _readSolo(Object? raw) {
    if(raw==null)return;
    if(raw is! Map||raw.keys.toSet().length!=3||!raw.containsKey('assigned')||
        !raw.containsKey('used')||!raw.containsKey('cycleStart')) {
      throw const FormatException('Agenda local inválida');
    }
    final assigned=raw['assigned'],used=raw['used'],start=raw['cycleStart'];
    if(assigned is! List||assigned.isEmpty||assigned.length>3650||used is! List||
        used.length>4096||start is! String||!isCivilDate(start)) {
      throw const FormatException('Agenda local inválida');
    }
    for(final row in assigned) {
      final item=SoloDailyAssignment.fromJson(Map<String,dynamic>.from(row as Map));
      if(soloQuestions.containsKey(item.day))throw const FormatException('Dia repetido');
      soloQuestions[item.day]=item;
    }
    if(!soloQuestions.containsKey(start))throw const FormatException('Ciclo local inválido');
    soloCycleStart=start;
    for(final id in used) {
      if(id is! String||id.isEmpty||id.length>160||!soloCycleUsed.add(id)) {
        throw const FormatException('Ciclo local inválido');
      }
    }
    final expected=<String>{};
    for(final item in soloQuestions.values.where((a)=>a.day.compareTo(start)>=0)) {
      if(!expected.add(item.question.id))throw const FormatException('Pergunta repetida no ciclo');
    }
    if(expected.length!=soloCycleUsed.length||!expected.containsAll(soloCycleUsed)) {
      throw const FormatException('Ciclo local divergente');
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
    'themeMode': themeMode.name,
    'start': start,
    'wedding': ?wedding,
    'skippedDailyKey': ?skippedDailyKey,
    'cats': cats,
    'nextId': nextId,
    'moods': moods.map((key, value) => MapEntry(key, value.name)),
    if (moodDetails.values.any((d) => !d.isEmpty))
      'moodDetails': {
        for (final entry in moodDetails.entries)
          if (!entry.value.isEmpty) entry.key: entry.value.toJson(),
      },
    'intimateDays': intimateDays.toList(),
    'questions': [
      for (final q in customQuestions)
        {'id': q.id, 'theme': q.theme, 'text': q.text},
    ],
    'answers': answers.map((e) => e.toJson()).toList(),
    'entries': entries.map((e) => e.toJson()).toList(),
    if (calendarEvents.isNotEmpty)
      'calendarEvents': calendarEvents.map((e) => e.toJson()).toList(),
    if(soloQuestions.isNotEmpty) 'soloDaily':{
      'assigned':soloQuestions.values.map((e)=>e.toJson()).toList(),
      'used':soloCycleUsed.toList(),
      'cycleStart':soloCycleStart,
    },
    if (reactions.values.any((r) => !r.isEmpty))
      'reactions': {
        for (final entry in reactions.entries)
          if (!entry.value.isEmpty) entry.key: entry.value.toJson(),
      },
  });

  factory CoupleData.decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    if (json['version'] != 1)
      throw const FormatException('Versão de dados desconhecida');
    if (json['dark'] is! bool) {
      throw const FormatException('Tema salvo inválido');
    }
    final rawThemeMode = json['themeMode'];
    final ThemePreference decodedTheme;
    if (rawThemeMode == null) {
      decodedTheme =
          (json['dark'] as bool) ? ThemePreference.dark : ThemePreference.light;
    } else if (rawThemeMode is String) {
      decodedTheme = ThemePreference.values.byName(rawThemeMode);
    } else {
      throw const FormatException('Tema salvo inválido');
    }
    final nextId = json['nextId'];
    if (nextId is! int || nextId < 1) {
      throw const FormatException('Identificador local inválido');
    }
    return CoupleData()
      ..mode = RelationshipMode.values.byName(json['mode'])
      // Old encrypted snapshots have no welcome marker: keep them usable.
      ..welcomeStep = json['welcomeStep'] == null
          ? WelcomeStep.complete
          : WelcomeStep.values.byName(json['welcomeStep'])
      ..profile = json['profile'] == null
          ? const LocalProfile()
          : LocalProfile.fromJson(json['profile'] as Map<String, dynamic>)
      ..themeMode = decodedTheme
      ..start = json['start']
      ..wedding = json['wedding']
      ..skippedDailyKey = json['skippedDailyKey']
      ..cats = json['cats']
      ..nextId = nextId
      ..moods.addAll(
        (json['moods'] as Map<String, dynamic>).map(
          (key, value) => MapEntry(key, Mood.values.byName(value)),
        ),
      )
      ..moodDetails.addAll(
        ((json['moodDetails'] as Map<String, dynamic>?) ?? const {}).map(
          (key, value) => MapEntry(
            key,
            MoodDetails.fromJson(Map<String, dynamic>.from(value as Map)),
          ),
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
      )
      ..reactions.addAll(
        ((json['reactions'] as Map<String, dynamic>?) ?? const {}).map(
          (key, value) => MapEntry(
            key,
            RecordReaction.fromJson(Map<String, dynamic>.from(value as Map)),
          ),
        ),
      )
      .._readSolo(json['soloDaily']);
  }

  CoupleData();

  CoupleData.fresh() {
    welcomeStep = WelcomeStep.intro;
  }
}
