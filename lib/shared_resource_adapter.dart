import 'event_schedule.dart';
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
    final details = data.moodDetails[day];
    return LocalShareSelection._(
      'mood:$day',
      SharedMoodPayload(
        day,
        SharedMood.values.byName(mood.name),
        extras: [
          for (final extra in details?.extras ?? const <Mood>[])
            if (extra != mood) SharedMood.values.byName(extra.name),
        ].take(2).toList(),
        note: details?.note ?? '',
        needs: [for (final n in details?.needs ?? const <MoodNeed>[]) n.name],
      ),
    );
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

  static LocalShareSelection customQuestion(CoupleData data,String id) {
    final question=_one(data.customQuestions.where((q)=>q.id==id));
    return LocalShareSelection._('question:${sharedOpaque(id)}',SharedQuestionPayload(question.id,question.text));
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
      Question displayed, String ownFingerprint,{SharedScope? scope}) {
    final answer = _one(data.answers.where((a) => a.localId == id));
    if (answer.questionId != displayed.id || answer.question != displayed.text) {
      throw const FormatException('Pergunta escolhida não corresponde à resposta');
    }
    String author;
    if(answer.peerQuestion) {
      if(scope==null||answer.questionPeer!=scope.peer||answer.questionEpoch!=scope.epoch) {
        throw const FormatException('Pergunta pertence a outro vínculo');
      }
      author=scope.peer;
    } else {
    final builtIn = builtInQuestions.where((q) =>
      q.id == displayed.id && q.text == displayed.text).toList();
    final custom = data.customQuestions.where((q) =>
      q.id == displayed.id && q.text == displayed.text).toList();
    if (builtIn.length + custom.length != 1) {
      throw const FormatException('Versão da pergunta não encontrada no catálogo local');
    }
    author = builtIn.isNotEmpty ? 'builtin' : sharedPin(ownFingerprint);
    }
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
    {RelationshipMode? mode,Set<String> explicitlySelectedCustom = const {},List<SharedQuestion> confirmedCatalog=const []}) {
  final effectiveMode=mode??data.mode;
  final known = data.customQuestions.map((q) => q.id).toSet();
  if (!known.containsAll(explicitlySelectedCustom) ||
      known.length != data.customQuestions.length) {
    throw const FormatException('Perguntas personalizadas incompatíveis');
  }
  return List.unmodifiable([
    for (final q in builtInQuestions)
      if ((q.theme != 'Namoro' && q.theme != 'Casamento') ||
          (q.theme == 'Namoro' && effectiveMode == RelationshipMode.dating) ||
          (q.theme == 'Casamento' && effectiveMode == RelationshipMode.marriage))
        SharedQuestion('builtin', q.id, q.text),
    for (final q in data.customQuestions)
      if (explicitlySelectedCustom.contains(q.id))
        SharedQuestion(sharedPin(own), q.id, q.text),
    ...confirmedCatalog,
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
      if (rows.length > sharedRecordLimit) throw const FormatException('Limite de registros');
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

/// A single category's read-only, confirmed peer rows. This is a transient
/// presentation cache, never part of CoupleData or a backup. A count, scope
/// or consent revision change invalidates it immediately; periodic reloads
/// also catch edits that keep the same row count.
class SharedVisibleProjection {
  SharedVisibleProjection._(this.scope,this.category,this._grant,this._rows);
  final SharedScope scope;
  final SharedCategory category;
  final SharedGrant _grant;
  final List<SharedRecord> _rows;

  static bool _same(SharedGrant before,SharedGrant? after) =>
    after!=null&&before.category==after.category&&before.mutual&&after.mutual&&
    before.localRevision==after.localRevision&&before.peerRevision==after.peerRevision&&
    before.received==after.received;

  bool matches(SharedConnection? state) =>
    state!=null&&state.ready&&state.scope?.same(scope)==true&&_same(_grant,state.grants[category]);

  List<SharedRecord> visible(SharedConnection? state) =>
    matches(state)?_rows:const <SharedRecord>[];

  static Future<SharedVisibleProjection?> load(SharedLink link,SharedConnection displayed,
      SharedCategory category,{required bool Function() stillUnlocked}) async {
    if(!const {SharedCategory.memory,SharedCategory.plan,SharedCategory.list,
        SharedCategory.gift,SharedCategory.answer}.contains(category)) {
      throw const FormatException('Categoria de apresentação inválida');
    }
    final scope=displayed.scope,grant=displayed.grants[category];
    if(!displayed.ready||scope==null||grant==null||!grant.mutual||!stillUnlocked())return null;
    if(grant.received==0)return SharedVisibleProjection._(scope,category,grant,const []);
    final view=await SharedPeerView.load(link,displayed,category,stillUnlocked:stillUnlocked);
    final latest=await link.connection();
    if(!stillUnlocked()||view.records.length!=grant.received||!latest.ready||
        latest.scope?.same(scope)!=true||!_same(grant,latest.grants[category]))return null;
    return SharedVisibleProjection._(scope,category,grant,List.unmodifiable(view.records));
  }

  /// The native journal binds q2 scope/id/digest to exact prompt bytes before
  /// projection. Never associate a peer answer with another question by text
  /// similarity, ID alone, or a locally stored historical answer.
  List<SharedRecord> answersFor(SharedConnection? state,SharedQuestion question) {
    if(category!=SharedCategory.answer)return const [];
    return visible(state).where((row) {
      final payload=row.payload;
      final parts=row.subject.split('/');
      return payload is SharedAnswerPayload&&payload.prompt==question.prompt&&
        parts.length==4&&parts[0]=='q2'&&parts[1]==question.authorScope&&
        parts[2]==question.stableId&&RegExp(r'^[0-9a-f]{64}$').hasMatch(parts[3]);
    }).toList(growable:false);
  }
}

/// Read-only calendar projection of the confirmed peer. Its category fences
/// are checked again after loading both categories; a failed/obsolete category
/// never substitutes or alters any local record or metric.
class SharedCalendarProjection {
  static List<SharedCalendarPayload> forMonth(Iterable<SharedCalendarPayload> events,DateTime month) {
    return [
      for(final event in events)
        for(final day in EventSchedule.read(event.note).inMonth(event.day,month))
          day==event.day?event:SharedCalendarPayload(day,event.title,event.note),
    ]..sort((a,b)=>a.day.compareTo(b.day));
  }

  SharedCalendarProjection._(this.scope, this._grants, this.events,
      this.intimateDays, this.unavailable);
  final SharedScope scope;
  final Map<SharedCategory,SharedGrant> _grants;
  final List<SharedCalendarPayload> events;
  final Set<String> intimateDays;
  final Set<SharedCategory> unavailable;

  static const categories = [SharedCategory.calendar, SharedCategory.intimacy];

  static bool _sameGrant(SharedGrant? a, SharedGrant? b) =>
      a == null ? b == null : b != null && a.category == b.category &&
          a.localAllowed == b.localAllowed && a.peerAllowed == b.peerAllowed &&
          a.localRevision == b.localRevision && a.peerRevision == b.peerRevision &&
          a.received == b.received;

  bool current(SharedConnection? state, SharedCategory category) =>
      state != null && state.ready && state.scope?.same(scope) == true &&
      state.grants[category]?.mutual == true &&
      _sameGrant(_grants[category], state.grants[category]);

  bool matches(SharedConnection state) => state.ready &&
      state.scope?.same(scope) == true && categories.every(
          (category) => _sameGrant(_grants[category], state.grants[category]));

  List<SharedCalendarPayload> visibleEvents(SharedConnection? state) =>
      current(state, SharedCategory.calendar) ? events : const [];

  Set<String> visibleIntimateDays(SharedConnection? state) =>
      current(state, SharedCategory.intimacy) ? intimateDays : const <String>{};

  static Future<SharedCalendarProjection?> load(SharedLink link,
      SharedConnection displayed,{required bool Function() stillUnlocked}) async {
    final scope=displayed.scope;
    if (!displayed.ready || scope==null || !stillUnlocked()) return null;
    final rows=<SharedCategory,List<SharedRecord>>{};
    final failed=<SharedCategory>{};
    for (final category in categories) {
      if (!stillUnlocked()) return null;
      final grant=displayed.grants[category];
      if (grant==null || !grant.mutual || grant.received==0) continue;
      try {
        final view=await SharedPeerView.load(link,displayed,category,
            stillUnlocked:stillUnlocked);
        rows[category]=view.records;
      } catch (_) { failed.add(category); }
    }
    if (!stillUnlocked()) return null;
    final latest=await link.connection();
    if (!stillUnlocked() || !latest.ready || latest.scope?.same(scope)!=true)
      return null;
    final grants=<SharedCategory,SharedGrant>{};
    for (final category in categories) {
      final grant=latest.grants[category];
      if (grant!=null) grants[category]=grant;
      if (grant?.mutual!=true || !_sameGrant(displayed.grants[category],grant)) {
        rows.remove(category);
        if (grant?.mutual==true) failed.add(category); else failed.remove(category);
      }
    }
    final events=(rows[SharedCategory.calendar]??const <SharedRecord>[])
        .map((row)=>row.payload).whereType<SharedCalendarPayload>().toList()
      ..sort((a,b){final date=a.day.compareTo(b.day);return date!=0?date:a.title.compareTo(b.title);});
    final intimate=(rows[SharedCategory.intimacy]??const <SharedRecord>[])
        .map((row)=>row.payload).whereType<SharedIntimacyPayload>()
        .map((row)=>row.day).toSet();
    return SharedCalendarProjection._(scope,Map.unmodifiable(grants),
        List.unmodifiable(events),Set.unmodifiable(intimate),Set.unmodifiable(failed));
  }
}

/// Read the identity/consent state before a destructive confirmation, then
/// prove it is the same afterwards. An absent reservation is not permission
/// to delete after another action has reserved/published the same source.
/// The caller must additionally hold its single mutation lease across this
/// plan, the native tombstone and the local Vault.save transaction.
class SharedRetirementPlan {
  SharedRetirementPlan._(this.link,this.displayed,this.state,this.binding,this.proof);

  final SharedLink link;
  final LocalShareSelection displayed;
  final SharedConnection state;
  final SharedIdentityBinding? binding;
  final SharedShareProof? proof;

  static bool _sameScope(SharedScope? a,SharedScope? b) =>
      a==null ? b==null : b!=null&&a.same(b);

  static bool _sameGrant(SharedGrant? a,SharedGrant? b) =>
      a==null ? b==null : b!=null&&a.category==b.category&&
      a.localRevision==b.localRevision&&a.peerRevision==b.peerRevision&&
      a.localAllowed==b.localAllowed&&a.peerAllowed==b.peerAllowed;

  static bool _sameBinding(SharedIdentityBinding? a,SharedIdentityBinding? b) =>
      a==null ? b==null : b!=null&&a.scope.same(b.scope)&&
      a.category==b.category&&a.source==b.source&&a.network==b.network&&
      a.retired==b.retired;

  static bool _sameProof(SharedShareProof? a,SharedShareProof? b) =>
      a==null ? b==null : b!=null&&a.scope.same(b.scope)&&
      a.category==b.category&&jsonEncode(a.fields)==jsonEncode(b.fields);

  static Future<SharedIdentityBinding?> _lookup(SharedLink link,
      SharedScope scope,LocalShareSelection displayed) {
    final question=displayed.question;
    return question==null
      ?link.lookupRecord(scope,displayed.category,displayed.source)
      :link.lookupAnswer(scope,displayed.source,question);
  }

  static Future<SharedShareProof?> _proof(SharedLink link,
      SharedConnection state,SharedScope scope,LocalShareSelection displayed,
      SharedIdentityBinding? binding) async {
    if(binding==null||state.grants[displayed.category]?.mutual!=true)return null;
    final question=displayed.question;
    return question==null
      ?link.recordProof(scope,displayed.category)
      :link.answerProof(scope,question);
  }

  static Future<SharedRetirementPlan> prepare(SharedLink link,
      LocalShareSelection displayed,{required bool Function() current}) async {
    if(!current())throw const FormatException('Registro local mudou');
    final state=await link.connection();
    if(!current())throw const FormatException('Registro local mudou');
    final scope=state.scope;
    if(!state.ready||scope==null) {
      if(state.pairingPhase!='NONE')throw const FormatException('Conclua a recuperação do vínculo');
      return SharedRetirementPlan._(link,displayed,state,null,null);
    }
    final binding=await _lookup(link,scope,displayed);
    if(!current())throw const FormatException('Registro local mudou');
    final proof=await _proof(link,state,scope,displayed,binding);
    if(!current())throw const FormatException('Registro local mudou');
    return SharedRetirementPlan._(link,displayed,state,binding,proof);
  }

  Future<void> retireAfterConfirmation({required bool Function() current}) async {
    if(!current())throw const FormatException('Registro local mudou');
    final latest=await link.connection();
    if(!current()||state.ready!=latest.ready||state.pairingPhase!=latest.pairingPhase||
       !_sameScope(state.scope,latest.scope)||
       !_sameGrant(state.grants[displayed.category],latest.grants[displayed.category])) {
      throw const FormatException('Vínculo ou autorização mudou; confirme novamente');
    }
    final scope=latest.scope;
    if(!latest.ready||scope==null)return; // same proven unpaired state
    final now=await _lookup(link,scope,displayed);
    if(!current()||!_sameBinding(binding,now)) {
      throw const FormatException('Identidade do registro mudou; confirme novamente');
    }
    if(now==null)return; // no reservation, still absent under the single UI lease
    final newProof=await _proof(link,latest,scope,displayed,now);
    if(!current()||!_sameProof(proof,newProof)) {
      throw const FormatException('Autorização do registro mudou; confirme novamente');
    }
    // The exact pre-dialog proof is sent, not the fresh one. The synchronized
    // native method checks it again immediately before committing a tombstone.
    final question=displayed.question;
    if(question==null) {
      await link.removeRecord(now,proof:proof,stillCurrent:current);
    } else {
      await link.removeAnswer(now,question,proof:proof,stillCurrent:current);
    }
    if(!current())throw const FormatException('Registro mudou durante a remoção');
  }
}

enum AutomaticKind { create, update, delete, publishMood }

class AutomaticItem {
  const AutomaticItem(this.kind,this.selection);
  final AutomaticKind kind;
  final LocalShareSelection selection;

  Map<String,Object> wire(SharedShareProof proof)=> {
    'kind':kind==AutomaticKind.publishMood?'PUBLISH_MOOD':kind.name.toUpperCase(),
    'category':selection.category.wire,
    'source':selection.source,
    'question':selection.question?.fields??<String,Object>{},
    'payload':kind==AutomaticKind.delete?<String,Object>{}:selection.payload.fields,
    'proof':proof.fields,
  };
  Map<String,Object> waitingWire(SharedAutoAnswerState choice,SharedWaitingProof waiting) => {
    'kind':'WAIT_${kind.name.toUpperCase()}',
    'category':selection.category.wire,'source':selection.source,
    'question':selection.question!.fields,
    'payload':kind==AutomaticKind.delete?<String,Object>{}:selection.payload.fields,
    'proof':{'localConsent':choice.localConsent,'peerConsent':choice.peerConsent,
      'localReveal':0,'peerReveal':0},
    'waitingPolicy':choice.revision,'waitingBinding':waiting.binding,
    'waitingLocalReveal':waiting.localReveal,'waitingPeerReveal':waiting.peerReveal,
  };
}

/// A same-day edit is a new mood event even when the number of received
/// records stays constant. Do not announce an initial/regranted projection.
bool hasChangedPartnerMood(
  SharedConnection? before,
  SharedConnection after,
  SharedMoodPayload? previous,
  SharedMoodPayload? current,
) {
  if (before == null ||
      previous == null ||
      current == null ||
      !before.ready ||
      !after.ready ||
      before.own != after.own ||
      before.scope == null ||
      after.scope?.same(before.scope!) != true)
    return false;
  final oldGrant = before.grants[SharedCategory.mood],
      nextGrant = after.grants[SharedCategory.mood];
  return oldGrant?.mutual == true &&
      nextGrant?.mutual == true &&
      oldGrant!.localRevision == nextGrant!.localRevision &&
      oldGrant.peerRevision == nextGrant.peerRevision &&
      previous.day == current.day &&
      jsonEncode(previous.fields) != jsonEncode(current.fields);
}

/// Only called from the explicit "Salvar humor" action, never from loading,
/// importing, restoring backups, granting consent or an unrelated save.
List<AutomaticItem> explicitMoodPublication(
  CoupleData data,
  SharedConnection state,
  String day,
  DateTime now,
) {
  if (!state.ready ||
      state.scope == null ||
      state.grants[SharedCategory.mood]?.mutual != true ||
      day != dayKey(now) ||
      !data.moods.containsKey(day))
    return const [];
  return [
    AutomaticItem(
      AutomaticKind.publishMood,
      LocalShareSelection.mood(data, day),
    ),
  ];
}

/// Compare only local model incarnations. It never takes a peer projection
/// or imports the history simply because a category became authorized.
List<AutomaticItem> automaticDiff(CoupleData before,CoupleData after,
    SharedConnection state,DateTime now) {
  final result=<AutomaticItem>[];
  if(!state.ready||state.scope==null)return result;
  bool allowed(SharedCategory c)=>state.grants[c]?.mutual==true;

  Map<String,LocalShareSelection> selected(CoupleData data) {
    final rows=<String,LocalShareSelection>{};
    void add(LocalShareSelection row) {
      if(rows.containsKey('${row.category.wire}/${row.source}'))throw const FormatException('Identidade local duplicada');
      rows['${row.category.wire}/${row.source}']=row;
    }
    if(allowed(SharedCategory.mood)) {
      for(final day in data.moods.keys)add(LocalShareSelection.mood(data,day));
    }
    if(allowed(SharedCategory.intimacy)) {
      for(final day in data.intimateDays)add(LocalShareSelection.intimacy(data,day));
    }
    for(final row in data.entries) {
      final c=switch(row.kind) {
        ItemKind.memory=>SharedCategory.memory,ItemKind.goal=>SharedCategory.plan,
        ItemKind.list=>SharedCategory.list,ItemKind.gift=>SharedCategory.gift,
      };
      if(allowed(c))add(LocalShareSelection.entry(data,row.id));
    }
    if(allowed(SharedCategory.memory)) {
      final grant=state.grants[SharedCategory.memory]!;
      final prefix='memory:${state.scope!.epoch}:${grant.localRevision}:${grant.peerRevision}:';
      for(final row in data.reactions.entries){
        if(!row.key.startsWith(prefix))continue;
        final target=row.key.substring(prefix.length);
        if(!RegExp(r'^[0-9a-f-]{36}$').hasMatch(target))continue;
        void feedback(String id,String text,bool like){
          add(LocalShareSelection._('feedback:$target:$id',
            SharedEntryPayload(SharedCategory.memory,'$memoryReactionTag$target',
              text,'',like,'general')));
        }
        if(row.value.liked)feedback('like','',true);
        for(final comment in row.value.comments){
          feedback(comment.id,comment.text,false);
        }
      }
    }
    if(allowed(SharedCategory.question)) {
      for(final row in data.customQuestions)add(LocalShareSelection.customQuestion(data,row.id));
    }
    if(allowed(SharedCategory.calendar)) {
      for(final row in data.calendarEvents)add(LocalShareSelection.calendar(data,row.id));
    }
    if(allowed(SharedCategory.name)&&data.profile.name.trim().isNotEmpty)add(LocalShareSelection.name(data));
    if(allowed(SharedCategory.dates)&&data.start!=null&&validRelationshipDates(data.start,data.wedding,now)) {
      add(LocalShareSelection.dates(data,now));
    }
    if(allowed(SharedCategory.answer)) {
      for(final answer in data.answers) {
        final id=answer.localId;
        if(id==null)continue;
        if(answer.peerQuestion) {
          if(answer.questionPeer!=state.scope?.peer||answer.questionEpoch!=state.scope?.epoch)continue;
          add(LocalShareSelection.answer(data,id,Question(answer.questionId,'Personalizadas',answer.question),state.own,scope:state.scope));
        } else {
          final q=[...builtInQuestions,...data.customQuestions].where((q)=>q.id==answer.questionId&&q.text==answer.question).toList();
          if(q.length!=1)continue; // old/unknown version remains private
          add(LocalShareSelection.answer(data,id,q.single,state.own));
        }
      }
    }
    return rows;
  }

  final old=selected(before),fresh=selected(after);
  // Existence is independent of whether the old catalog recognized the
  // prompt. An old ID that becomes visible is not a newly created answer.
  final priorAnswerSources=before.answers.where((a)=>a.localId!=null)
      .map((a)=>'answer:${a.localId}').toSet();
  final remainingAnswerSources=after.answers.where((a)=>a.localId!=null)
      .map((a)=>'answer:${a.localId}').toSet();
  final migrated=<String>{};
  for(final b in after.answers.where((a)=>a.localId!=null)) {
    if(before.answers.any((a)=>a.localId==null&&a.questionId==b.questionId&&
        a.question==b.question&&a.text==b.text&&a.when==b.when&&
        a.peerQuestion==b.peerQuestion&&a.questionPeer==b.questionPeer&&a.questionEpoch==b.questionEpoch)) {
      migrated.add('answer:${b.localId}');
    }
  }
  for(final e in fresh.entries) {
    final previous=old[e.key];
    final item=e.value;
    if(previous==null) {
      if(item.category!=SharedCategory.answer||
          (!priorAnswerSources.contains(item.source)&&!migrated.contains(item.source))) {
        result.add(AutomaticItem(AutomaticKind.create,item));
      }
    } else if(!previous.same(item)) {
      // A prompt/provenance change is not an edit of the same answer.
      // Native keeps an unshared historical UPDATE private.
      if(item.category==SharedCategory.answer&&
          jsonEncode(previous.question?.fields)!=jsonEncode(item.question?.fields))continue;
      result.add(AutomaticItem(AutomaticKind.update,item));
    }
  }
  for(final e in old.entries) {
    if(fresh.containsKey(e.key))continue;
    // Removing a custom catalog edition must not erase a still-local
    // answer. Its shared permission is retired by the catalog transition.
    if(e.value.category==SharedCategory.answer&&remainingAnswerSources.contains(e.value.source))continue;
    result.add(AutomaticItem(AutomaticKind.delete,e.value));
  }
  if(result.length>64)throw const FormatException('Muitas alterações para um único compartilhamento');
  return List.unmodifiable(result);
}

/// Prepare proofs at the local save boundary. With the explicit automatic
/// answer preference, a proven new response enters encrypted waiting state,
/// not the wire queue until exact mutual reveal. A historical answer never
/// enters waiting from a mere UPDATE. Other grants remain exact CAS.
Future<List<Map<String,Object>>> prepareAutomaticItems(SharedLink link,SharedConnection state,
    List<AutomaticItem> items,{required bool Function() current}) async {
  final scope=state.scope;
  if(scope==null||!state.ready||!current())return const [];
  final changes=<Map<String,Object>>[];
  final categoryProofs=<SharedCategory,SharedShareProof>{};
  SharedAutoAnswerState? autoChoice;
  for(final item in items) {
    if(!current())throw const FormatException('Sessão local mudou');
    final selection=item.selection;
    final q=selection.question;
    SharedShareProof proof;
    SharedAnswerGrant? revealState;
    if(q!=null) {
      final choice=autoChoice??await link.autoAnswerState(scope);
      autoChoice=choice;
      if(!current()||!choice.matches(state))throw const FormatException('Preferência de respostas mudou');
      if(choice.allowed) {
        final waiting=item.kind==AutomaticKind.create
          ?await link.newAnswerEligible(scope,selection.source,q)
          :await link.waitingAnswerSource(scope,selection.source,q);
        if(!current())throw const FormatException('Sessão local mudou');
        if(waiting!=null) {changes.add(item.waitingWire(choice,waiting));continue;}
      }
      final reveal=await link.answerGrant(scope,q);
      if(!reveal.localAllowed||!reveal.peerAllowed)continue;
      revealState=reveal;
      proof=await link.answerProof(scope,q);
    } else {
      proof=categoryProofs[selection.category]??await link.recordProof(scope,selection.category);
      categoryProofs[selection.category]=proof;
    }
    if(!current())throw const FormatException('Sessão local mudou');
    final grant=state.grants[selection.category];
    if(grant==null||proof.fields['localConsent']!=grant.localRevision||proof.fields['peerConsent']!=grant.peerRevision||
      (revealState!=null&&(proof.fields['localReveal']!=revealState.expected['localRevision']||proof.fields['peerReveal']!=revealState.expected['peerRevision']))) {
      throw const FormatException('Autorização automática mudou');
    }
    changes.add(item.wire(proof));
  }
  if(changes.any((item)=>(item['kind'] as String).startsWith('WAIT_'))) {
    final prepared=autoChoice;
    final latest=await link.autoAnswerState(scope);
    if(!current()||prepared==null||!latest.matches(state)||!latest.allowed||
        latest.revision!=prepared.revision)throw const FormatException('Preferência de respostas mudou');
  }
  return List.unmodifiable(changes);
}
