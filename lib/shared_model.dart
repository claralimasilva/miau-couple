import 'dart:math';

// Native decoder also bounds the encrypted journal to 4 MiB. This
// conservative count is only a parsing guard, not a lifetime quota.
const sharedRecordLimit = (4 * 1024 * 1024) ~/ 48;

enum SharedCategory {
  mood, calendar, intimacy, answer, memory, plan, list, gift, dates, name, daily, question;

  // Explicit protocol names avoid the SharedCategory.name enum member
  // shadowing the EnumName.name extension on the enum instance.
  String get wire => switch (this) {
    SharedCategory.mood => 'MOOD',
    SharedCategory.calendar => 'CALENDAR',
    SharedCategory.intimacy => 'INTIMACY',
    SharedCategory.answer => 'ANSWER',
    SharedCategory.memory => 'MEMORY',
    SharedCategory.plan => 'PLAN',
    SharedCategory.list => 'LIST',
    SharedCategory.gift => 'GIFT',
    SharedCategory.dates => 'DATES',
    SharedCategory.name => 'NAME',
    SharedCategory.daily => 'DAILY',
    SharedCategory.question => 'QUESTION',
  };
  static SharedCategory fromWire(Object? value) =>
      values.firstWhere((c) => c.wire == value, orElse: () =>
          throw const FormatException('Categoria compartilhada inválida'));
}

enum SharedMood {
  happy,
  love,
  inLove,
  cherished,
  grateful,
  miss,
  needAffection,
  desire,
  touched,
  calm,
  excited,
  confident,
  playful,
  proud,
  relieved,
  shocked,
  thoughtful,
  neutral,
  confused,
  tired,
  exhausted,
  bored,
  sensitive,
  anxious,
  stressed,
  overwhelmed,
  sad,
  discouraged,
  hurt,
  lonely,
  angry,
  frustrated,
  jealous,
  scared,
  embarrassed,
}

final _uuidPattern = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
final _pinPattern = RegExp(r'^[0-9a-f]{64}$');
final _opaquePattern = RegExp(r'^[A-Za-z0-9._:-]{1,160}$');

String sharedUuid(Object? value) {
  if (value is! String || !_uuidPattern.hasMatch(value)) {
    throw const FormatException('Identidade compartilhada inválida');
  }
  return value;
}

String sharedPin(Object? value) {
  if (value is! String || !_pinPattern.hasMatch(value)) {
    throw const FormatException('Identidade do aparelho inválida');
  }
  return value;
}

String sharedOpaque(Object? value) {
  if (value is! String || !_opaquePattern.hasMatch(value)) {
    throw const FormatException('Identificador de registro inválido');
  }
  return value;
}

Map<String, Object?> sharedExact(Object? raw, Set<String> keys) {
  if (raw is! Map || raw.length != keys.length ||
      raw.keys.any((key) => key is! String || !keys.contains(key))) {
    throw const FormatException('Campos compartilhados inválidos');
  }
  return Map<String, Object?>.from(raw);
}

String sharedText(Map<String, Object?> m, String key, int max) {
  final value = m[key];
  if (value is! String || value.length > max) {
    throw const FormatException('Texto compartilhado inválido');
  }
  return value;
}

bool sharedBool(Map<String, Object?> m, String key) {
  final value = m[key];
  if (value is! bool) throw const FormatException('Estado compartilhado inválido');
  return value;
}

int sharedInt(Map<String, Object?> m, String key, int min, int max) {
  final value = m[key];
  if (value is! int || value < min || value > max) {
    throw const FormatException('Versão compartilhada inválida');
  }
  return value;
}

class SharedScope {
  SharedScope(String epoch, String peer)
      : epoch = sharedUuid(epoch), peer = sharedPin(peer);
  final String epoch;
  final String peer;
  Map<String, Object> get fields => {'epoch': epoch, 'peer': peer};
  bool same(SharedScope other) => epoch == other.epoch && peer == other.peer;
}

/// Exact selected local question. A caller must construct this from the
/// displayed, locally verified question, never from a received answer/digest.
/// The native core derives the canonical prompt hash independently.
class SharedQuestion {
  SharedQuestion(String authorScope, String stableId, this.prompt)
      : authorScope = authorScope == 'builtin' ? authorScope : sharedPin(authorScope),
        stableId = sharedOpaque(stableId) {
    if (prompt.trim().isEmpty || prompt.length > 1600) {
      throw const FormatException('Pergunta inválida');
    }
  }
  final String authorScope;
  final String stableId;
  final String prompt;
  Map<String, Object> get fields => {
    'authorScope': authorScope, 'questionId': stableId, 'prompt': prompt,
  };
}

sealed class SharedPayload {
  const SharedPayload();
  SharedCategory get category;
  Map<String, Object> get fields;
  static SharedPayload decode(SharedCategory c, Object? raw) {
    switch (c) {
      case SharedCategory.mood:
        if (raw is Map && raw.length == 2) {
          final m = sharedExact(raw, {'day', 'mood'});
          return SharedMoodPayload(sharedText(m,'day',10),
            SharedMood.values.byName(sharedText(m,'mood',24)));
        }
        final m = sharedExact(raw, {'day', 'mood', 'extras', 'note', 'needs'});
        final extrasRaw = sharedText(m, 'extras', 64);
        final needsRaw = sharedText(m, 'needs', 160);
        return SharedMoodPayload(
          sharedText(m, 'day', 10),
          SharedMood.values.byName(sharedText(m, 'mood', 24)),
          extras: extrasRaw.isEmpty
              ? const []
              : extrasRaw.split(',').map(SharedMood.values.byName).take(2).toList(),
          note: sharedText(m, 'note', 500),
          needs: needsRaw.isEmpty ? const [] : needsRaw.split(',').toList(),
        );
      case SharedCategory.calendar:
        final m = sharedExact(raw, {'day','title','note'});
        return SharedCalendarPayload(sharedText(m,'day',10),
          sharedText(m,'title',640),sharedText(m,'note',4000));
      case SharedCategory.intimacy:
        final m = sharedExact(raw, {'day'});
        return SharedIntimacyPayload(sharedText(m,'day',10));
      case SharedCategory.memory || SharedCategory.plan ||
          SharedCategory.list || SharedCategory.gift:
        final m = sharedExact(raw, {'title','note','day','done','listCategory'});
        return SharedEntryPayload(c, sharedText(m,'title',640),sharedText(m,'note',4000),
          sharedText(m,'day',10),sharedBool(m,'done'),sharedText(m,'listCategory',32));
      case SharedCategory.dates:
        final m = sharedExact(raw, {'mode','start','wedding'});
        return SharedDatesPayload(sharedText(m,'mode',16),sharedText(m,'start',10),sharedText(m,'wedding',10));
      case SharedCategory.name:
        final m = sharedExact(raw, {'displayName'});
        return SharedNamePayload(sharedText(m,'displayName',320));
      case SharedCategory.answer:
        final m = sharedExact(raw, {'prompt','response','when'});
        return SharedAnswerPayload(sharedText(m,'prompt',1600),sharedText(m,'response',6000),sharedText(m,'when',40));
      case SharedCategory.question:
        final m=sharedExact(raw,{'questionId','prompt'});
        return SharedQuestionPayload(sharedOpaque(m['questionId']),sharedText(m,'prompt',1600));
      case SharedCategory.daily:
        final m = sharedExact(raw, {'day','questionId','poolDigest'});
        return SharedDailyPayload(sharedText(m,'day',10),sharedOpaque(m['questionId']),sharedPin(m['poolDigest']));
    }
  }
}

class SharedMoodPayload extends SharedPayload {
  const SharedMoodPayload(
    this.day,
    this.mood, {
    this.extras = const [],
    this.note = '',
    this.needs = const [],
  });
  final String day;
  final SharedMood mood;
  final List<SharedMood> extras;
  final String note;
  final List<String> needs;
  List<SharedMood> get allMoods => [mood, ...extras];
  @override SharedCategory get category => SharedCategory.mood;
  @override Map<String,Object> get fields => (extras.isEmpty && note.isEmpty && needs.isEmpty)
      ? {'day': day, 'mood': mood.name}
      : {
          'day': day,
          'mood': mood.name,
          'extras': extras.map((m) => m.name).join(','),
          'note': note,
          'needs': needs.join(','),
        };
}
class SharedCalendarPayload extends SharedPayload {
  const SharedCalendarPayload(this.day,this.title,this.note);
  final String day,title,note;
  @override SharedCategory get category => SharedCategory.calendar;
  @override Map<String,Object> get fields => {'day':day,'title':title,'note':note};
}
class SharedIntimacyPayload extends SharedPayload {
  const SharedIntimacyPayload(this.day);
  final String day;
  @override SharedCategory get category => SharedCategory.intimacy;
  @override Map<String,Object> get fields => {'day':day};
}
class SharedEntryPayload extends SharedPayload {
  SharedEntryPayload(this.category,this.title,this.note,this.day,this.done,this.listCategory) {
    if (!const {SharedCategory.memory,SharedCategory.plan,SharedCategory.list,SharedCategory.gift}.contains(category)) {
      throw const FormatException('Tipo de item inválido');
    }
  }
  @override final SharedCategory category;
  final String title,note,day,listCategory;
  final bool done;
  @override Map<String,Object> get fields => {
    'title':title,'note':note,'day':day,'done':done,'listCategory':listCategory,
  };
}
class SharedDatesPayload extends SharedPayload {
  const SharedDatesPayload(this.mode,this.start,this.wedding);
  final String mode,start,wedding;
  @override SharedCategory get category => SharedCategory.dates;
  @override Map<String,Object> get fields => {'mode':mode,'start':start,'wedding':wedding};
}
class SharedNamePayload extends SharedPayload {
  const SharedNamePayload(this.displayName);
  final String displayName;
  @override SharedCategory get category => SharedCategory.name;
  @override Map<String,Object> get fields => {'displayName':displayName};
}
class SharedAnswerPayload extends SharedPayload {
  const SharedAnswerPayload(this.prompt,this.response,this.when);
  final String prompt,response,when;
  @override SharedCategory get category => SharedCategory.answer;
  @override Map<String,Object> get fields => {'prompt':prompt,'response':response,'when':when};
}
class SharedQuestionPayload extends SharedPayload {
  const SharedQuestionPayload(this.questionId,this.prompt);
  final String questionId,prompt;
  @override SharedCategory get category=>SharedCategory.question;
  @override Map<String,Object> get fields=>{'questionId':questionId,'prompt':prompt};
}
class SharedDailyPayload extends SharedPayload {
  const SharedDailyPayload(this.day,this.questionId,this.poolDigest);
  final String day,questionId,poolDigest;
  @override SharedCategory get category => SharedCategory.daily;
  @override Map<String,Object> get fields => {'day':day,'questionId':questionId,'poolDigest':poolDigest};
}

const memoryReactionTag = 'Duo/Reaction/1/';

class SharedRecord {
  bool get isMemoryReaction {
    final item=payload;
    return item is SharedEntryPayload && item.category==SharedCategory.memory &&
        item.title.startsWith(memoryReactionTag);
  }

  SharedRecord._(this.id,this.author,this.revision,this.subject,this.payload);
  final String id,author,subject;
  final int revision;
  final SharedPayload payload;
  factory SharedRecord.decode(Object? raw,SharedScope scope,SharedCategory expected) {
    final m=sharedExact(raw,{'id','author','category','revision','subject','payload'});
    final author=sharedPin(m['author']),category=SharedCategory.fromWire(m['category']);
    if(author!=scope.peer || category!=expected) {
      throw const FormatException('Registro de outro vínculo/categoria');
    }
    return SharedRecord._(sharedUuid(m['id']),author,
      sharedInt(m,'revision',1,0x7fffffffffffffff),sharedText(m,'subject',300),
      SharedPayload.decode(category,m['payload']));
  }
}

/// Detached identity model: plan the durable local source-to-network ID
/// reservation before any native enqueue. No constructor reads the app's vault,
/// and this class is not a second outbox. It MUST be persisted transactionally
/// by the future resource adapter; not wired into CoupleData or exported backup.
class SharedIdentityBinding {
  SharedIdentityBinding(this.scope,this.category,String source,String network,{this.retired=false})
      : source=sharedOpaque(source),network=sharedUuid(network);
  final SharedScope scope;
  final SharedCategory category;
  final String source,network;
  final bool retired;
  Map<String,Object> toJson()=>{...scope.fields,'category':category.wire,'source':source,'network':network,'retired':retired};
  factory SharedIdentityBinding.fromJson(Object? raw) {
    final m=sharedExact(raw,{'epoch','peer','category','source','network','retired'});
    return SharedIdentityBinding(SharedScope(sharedUuid(m['epoch']),sharedPin(m['peer'])),
      SharedCategory.fromWire(m['category']),sharedOpaque(m['source']),sharedUuid(m['network']),
      retired:sharedBool(m,'retired'));
  }
}

class SharedIdentityLedger {
  SharedIdentityLedger([Iterable<SharedIdentityBinding> initial=const []])
      : bindings=List.unmodifiable(initial) {
    if(bindings.length>sharedRecordLimit) throw const FormatException('Limite de vínculos locais');
    final ids=<String>{},live=<String>{};
    for(final b in bindings) {
      if(!ids.add(b.network) || (!b.retired && !live.add('${b.scope.epoch}/${b.scope.peer}/${b.category.wire}/${b.source}'))) {
        throw const FormatException('Identidade duplicada');
      }
    }
  }
  final List<SharedIdentityBinding> bindings;
  SharedIdentityBinding? find(SharedScope scope,SharedCategory category,String source) {
    for(final b in bindings) {
      if(!b.retired && b.scope.same(scope) && b.category==category && b.source==source) return b;
    }
    return null;
  }
  ({SharedIdentityLedger next,SharedIdentityBinding binding}) reserve(
      SharedScope scope,SharedCategory category,String source,{String Function()? createId}) {
    sharedOpaque(source);
    final previous=find(scope,category,source);
    if(previous!=null) return (next:this,binding:previous);
    final b=SharedIdentityBinding(scope,category,source,(createId??_uuidV4)());
    return (next:SharedIdentityLedger([...bindings,b]),binding:b);
  }
  SharedIdentityLedger retire(SharedIdentityBinding binding) {
    final active=find(binding.scope,binding.category,binding.source);
    if(active==null || active.network!=binding.network) throw const FormatException('Vínculo local mudou');
    return SharedIdentityLedger([
      for(final b in bindings)
        if(b.network==binding.network) SharedIdentityBinding(b.scope,b.category,b.source,b.network,retired:true) else b,
    ]);
  }
  List<Map<String,Object>> toJson()=>[for(final b in bindings)b.toJson()];
  factory SharedIdentityLedger.fromJson(Object? raw) {
    if(raw is! List || raw.length>sharedRecordLimit) throw const FormatException('Mapa local inválido');
    return SharedIdentityLedger(raw.map(SharedIdentityBinding.fromJson));
  }
}
String _uuidV4() {
  final random=Random.secure();
  final b=List<int>.generate(16,(_)=>random.nextInt(256));
  b[6]=(b[6]&0x0f)|0x40;b[8]=(b[8]&0x3f)|0x80;
  final hex=b.map((v)=>v.toRadixString(16).padLeft(2,'0')).join();
  return '${hex.substring(0,8)}-${hex.substring(8,12)}-${hex.substring(12,16)}-${hex.substring(16,20)}-${hex.substring(20)}';
}

/// A fresh local write-ahead transaction identity, not a peer record ID.
String newSharedBatchId()=>_uuidV4();
