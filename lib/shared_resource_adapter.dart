import 'dart:convert';

import 'model.dart';
import 'questions.dart';
import 'shared_link.dart';
import 'shared_model.dart';

/// A single local source selected in the real resource UI. A source key never
/// goes over LAN. No method accepts CoupleData.encode(), a list of entries,
/// a received record, a profile object, or an inferred question author.
class LocalShareSelection {
  LocalShareSelection._(this.source, this.payload, {this.question});

  final String source;
  final SharedPayload payload;
  final SharedQuestion? question;
  SharedCategory get category => payload.category;

  static LocalShareSelection mood(CoupleData data, String day) {
    final mood = data.moods[day];
    if (!isCivilDate(day) || mood == null) {
      throw const FormatException('Humor local não encontrado');
    }
    return LocalShareSelection._('mood:$day',
      SharedMoodPayload(day, SharedMood.values.byName(mood.name)));
  }

  static LocalShareSelection intimacy(CoupleData data, String day) {
    if (!isCivilDate(day) || !data.intimateDays.contains(day)) {
      throw const FormatException('Registro local não encontrado');
    }
    return LocalShareSelection._('intimacy:$day', SharedIntimacyPayload(day));
  }

  static LocalShareSelection calendar(CoupleData data, String id) {
    final event = _one(data.calendarEvents.where((e) => e.id == id));
    return LocalShareSelection._('calendar:${sharedOpaque(id)}',
      SharedCalendarPayload(event.day, event.title, event.note));
  }

  static LocalShareSelection entry(CoupleData data, String id) {
    final entry = _one(data.entries.where((e) => e.id == id));
    final category = switch (entry.kind) {
      ItemKind.memory => SharedCategory.memory,
      ItemKind.goal => SharedCategory.plan,
      ItemKind.list => SharedCategory.list,
      ItemKind.gift => SharedCategory.gift,
    };
    return LocalShareSelection._('entry:${sharedOpaque(id)}',
      SharedEntryPayload(category, entry.title, entry.note, entry.date,
        entry.done, entry.category.name));
  }

  static LocalShareSelection dates(CoupleData data, DateTime now) {
    if (!validRelationshipDates(data.start, data.wedding, now) ||
        data.start == null) {
      throw const FormatException('Datas locais inválidas');
    }
    return LocalShareSelection._('relationship',
      SharedDatesPayload(data.mode.name, data.start!, data.wedding ?? ''));
  }

  static LocalShareSelection name(CoupleData data) {
    final name = data.profile.name;
    if (name.trim().isEmpty || !LocalProfile.validField(name)) {
      throw const FormatException('Nome exibido inválido');
    }
    // Never read, copy or serialize pronouns, gender or orientation.
    return LocalShareSelection._('display-name', SharedNamePayload(name));
  }

  static LocalShareSelection answer(CoupleData data, String id,
      Question displayed, String ownFingerprint) {
    final answer = _one(data.answers.where((a) => a.localId == id));
    if (answer.questionId != displayed.id || answer.question != displayed.text) {
      throw const FormatException('Pergunta escolhida não corresponde à resposta');
    }
    final builtIn = builtInQuestions.where((q) =>
      q.id == displayed.id && q.text == displayed.text).toList();
    final custom = data.customQuestions.where((q) =>
      q.id == displayed.id && q.text == displayed.text).toList();
    if (builtIn.length + custom.length != 1) {
      throw const FormatException('Versão da pergunta não encontrada no catálogo local');
    }
    final author = builtIn.isNotEmpty ? 'builtin' : sharedPin(ownFingerprint);
    final stamp = DateTime.tryParse(answer.when);
    if (stamp == null || !stamp.isUtc || answer.text.trim().isEmpty) {
      throw const FormatException('Resposta local inválida');
    }
    final question = SharedQuestion(author, displayed.id, displayed.text);
    return LocalShareSelection._('answer:${sharedOpaque(id)}',
      SharedAnswerPayload(displayed.text, answer.text, stamp.toIso8601String()),
      question: question);
  }

  static T _one<T>(Iterable<T> rows) {
    final exact = rows.take(2).toList();
    if (exact.length != 1) {
      throw const FormatException('Registro local ausente ou ambíguo');
    }
    return exact.single;
  }

  bool same(LocalShareSelection other) =>
      source == other.source && category == other.category &&
      jsonEncode(payload.fields) == jsonEncode(other.payload.fields) &&
      jsonEncode(question?.fields) == jsonEncode(other.question?.fields);
}

/// Controller for a deliberate share of a saved item, not an auto-export.
/// The caller must pass the exact displayed selection and a fresh read of
/// the local saved model (null while locked). The native journal persists
/// reservation before enqueue and acknowledges only after durable commit.
class LocalResourceSharing {
  const LocalResourceSharing(this.link);
  final SharedLink link;

  /// Capture alongside the display of a confirmation; do not fetch a fresh
  /// proof silently after the person accepted an earlier version.
  Future<SharedShareProof> captureProof(SharedConnection displayedConnection,
      LocalShareSelection displayed) async {
    final scope=displayedConnection.scope;
    if(!displayedConnection.ready||scope==null||
        displayedConnection.grants[displayed.category]?.mutual!=true) {
      throw const FormatException('Aguardando autorização dos dois aparelhos');
    }
    final question=displayed.question;
    return question==null
        ? link.recordProof(scope,displayed.category)
        : link.answerProof(scope,question);
  }

  Future<SharedIdentityBinding> shareSelected({
    required SharedConnection displayedConnection,
    required LocalShareSelection displayed,
    required SharedShareProof displayedProof,
    required LocalShareSelection? Function() currentSelection,
    required bool Function() stillUnlocked,
  }) async {
    final scope = displayedConnection.scope;
    if (!displayedConnection.ready || scope == null ||
        !scope.same(displayedProof.scope) || displayedProof.category!=displayed.category ||
        displayedConnection.grants[displayed.category]?.mutual != true) {
      throw const FormatException('Aguardando autorização dos dois aparelhos');
    }
    bool current() {
      if (!stillUnlocked()) return false;
      try {
        final now = currentSelection();
        return now != null && displayed.same(now);
      } on FormatException {
        return false;
      }
    }
    if (!current()) throw const FormatException('O registro local mudou');
    final question = displayed.question;
    final binding = question == null
        ? await link.reserveRecord(scope, displayed.category, displayed.source,
            stillCurrent: current)
        : await link.reserveAnswer(scope, displayed.source, question,
            stillCurrent: current);
    if (!current()) throw const FormatException('O registro local mudou');
    if (question == null) {
      await link.queueRecord(binding, displayed.payload, proof: displayedProof, stillCurrent: current);
    } else {
      final response = displayed.payload as SharedAnswerPayload;
      await link.queueAnswer(binding, question, response.response,
        DateTime.parse(response.when), proof: displayedProof, stillCurrent: current);
    }
    return binding;
  }
}

/// Only local, explicitly selected custom questions enter the shared eligible
/// pool. Built-in IDs and exact prompts are stable until an intentional edit.
/// Peer custom questions require a distinct future accepted-catalog UI; they
/// must not be inferred from an incoming answer or a daily ID.
List<SharedQuestion> sharedDailyQuestions(CoupleData data, String own,
    {Set<String> explicitlySelectedCustom = const {}}) {
  final known = data.customQuestions.map((q) => q.id).toSet();
  if (!known.containsAll(explicitlySelectedCustom) ||
      known.length != data.customQuestions.length) {
    throw const FormatException('Perguntas personalizadas incompatíveis');
  }
  return List.unmodifiable([
    for (final q in builtInQuestions)
      if ((q.theme != 'Namoro' && q.theme != 'Casamento') ||
          (q.theme == 'Namoro' && data.mode == RelationshipMode.dating) ||
          (q.theme == 'Casamento' && data.mode == RelationshipMode.marriage))
        SharedQuestion('builtin', q.id, q.text),
    for (final q in data.customQuestions)
      if (explicitlySelectedCustom.contains(q.id))
        SharedQuestion(sharedPin(own), q.id, q.text),
  ]);
}

/// Resolve only if the current exact pool digest and qualified ID match.
/// Non-coordinator, offline and mismatched catalogs must show a pending
/// state, not a different question or an answer from another prompt.
Future<SharedQuestion?> resolveSharedDaily(SharedLink link, SharedScope scope,
    SharedDailyPayload assignment, List<SharedQuestion> localQuestions,
    {required bool Function() stillCurrent}) async {
  if (!stillCurrent()) return null;
  final exact = List<SharedQuestion>.unmodifiable(localQuestions);
  final verifiedPool = await link.dailyPool(scope, exact);
  if (!stillCurrent() || assignment.poolDigest != verifiedPool.digest ||
      !verifiedPool.ids.contains(assignment.questionId)) return null;
  final matches = exact.where((q) =>
    '${q.authorScope}:${q.stableId}' == assignment.questionId).take(2).toList();
  return matches.length == 1 ? matches.single : null;
}

/// Peer data is an authored view. Never append it to CoupleData (which is
/// personal history, exported separately) or silently overwrite conflicting
/// dates/local entries. Each category uses an exact native snapshot token.
class SharedPeerView {
  SharedPeerView._(this.scope, this.category, this.records);
  final SharedScope scope;
  final SharedCategory category;
  final List<SharedRecord> records;

  static Future<SharedPeerView> load(SharedLink link,
      SharedConnection displayed, SharedCategory category,
      {required bool Function() stillUnlocked}) async {
    final scope = displayed.scope;
    if (!displayed.ready || scope == null || !stillUnlocked() ||
        displayed.grants[category]?.mutual != true) {
      throw const FormatException('Categoria não compartilhada');
    }
    final rows = <SharedRecord>[];
    final ids = <String>{};
    var offset = 0;
    var token = '';
    do {
      if (!stillUnlocked()) throw const FormatException('Cofre bloqueado');
      final page = await link.records(scope, category, offset: offset,
        limit: 32, token: token);
      if (!stillUnlocked() || (token.isNotEmpty && page.token != token)) {
        throw const FormatException('A projeção mudou');
      }
      token = page.token;
      for (final record in page.records) {
        if (!ids.add(record.id)) throw const FormatException('Registro repetido');
        rows.add(record);
      }
      if (rows.length > 1024) throw const FormatException('Limite de registros');
      offset = page.nextOffset;
    } while (offset != -1);
    final latest = await link.connection();
    if (!stillUnlocked() || !latest.ready || latest.scope == null ||
        !scope.same(latest.scope!) || latest.grants[category]?.mutual != true) {
      throw const FormatException('O vínculo mudou');
    }
    // Check the revision token again, not only the grant boolean.
    final check = await link.records(scope, category, offset: 0, limit: 1, token: token);
    if (!stillUnlocked() || check.token != token) {
      throw const FormatException('A projeção mudou');
    }
    return SharedPeerView._(scope, category, List.unmodifiable(rows));
  }
}
