import 'package:flutter/services.dart';

import 'shared_model.dart';

const inviteQrPrefix = 'miau-duo-v1:';
const inviteLinkPrefix = 'miau-duo://conectar/';

final _inviteQrPattern = RegExp(
  r'miau-duo-v1:([0-9a-fA-F]{64}):([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}):([0-9a-fA-F]{64})',
);
final _inviteLinkPattern = RegExp(
  r'miau-duo://conectar/([0-9a-fA-F]{64})/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/([0-9a-fA-F]{64})',
);

String? inviteLinkFromQr(String raw) {
  final trimmed = raw.trim();
  final qrMatch = _inviteQrPattern.firstMatch(trimmed);
  if (qrMatch != null && qrMatch.start == 0 && qrMatch.end == trimmed.length) {
    return '$inviteLinkPrefix${qrMatch.group(1)!.toLowerCase()}/${qrMatch.group(2)!.toLowerCase()}/${qrMatch.group(3)!.toLowerCase()}';
  }
  final linkMatch = _inviteLinkPattern.firstMatch(trimmed);
  if (linkMatch != null &&
      linkMatch.start == 0 &&
      (linkMatch.end == trimmed.length ||
          (linkMatch.end == trimmed.length - 1 && trimmed.endsWith('/')))) {
    return '$inviteLinkPrefix${linkMatch.group(1)!.toLowerCase()}/${linkMatch.group(2)!.toLowerCase()}/${linkMatch.group(3)!.toLowerCase()}';
  }
  return null;
}

String? normalizeInviteInput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final linkMatch = _inviteLinkPattern.firstMatch(trimmed);
  if (linkMatch != null) {
    return '$inviteLinkPrefix${linkMatch.group(1)!.toLowerCase()}/${linkMatch.group(2)!.toLowerCase()}/${linkMatch.group(3)!.toLowerCase()}';
  }
  final qrMatch = _inviteQrPattern.firstMatch(trimmed);
  if (qrMatch != null) {
    return '$inviteQrPrefix${qrMatch.group(1)!.toLowerCase()}:${qrMatch.group(2)!.toLowerCase()}:${qrMatch.group(3)!.toLowerCase()}';
  }
  return null;
}

class SharedCapabilities {
  const SharedCapabilities(this.enabled,this.resources);
  final bool enabled;
  final Set<SharedCategory> resources;
  factory SharedCapabilities.decode(Object? raw) {
    final m=sharedExact(raw,{'version','enabled','resources'});
    final enabled=sharedBool(m,'enabled');
    if(sharedInt(m,'version',2,2)!=2 || m['resources'] is! List) {
      throw const FormatException('Protocolo compartilhado incompatível');
    }
    final values=(m['resources'] as List).map(SharedCategory.fromWire).toList();
    if(values.toSet().length!=values.length ||
        (!enabled && values.isNotEmpty) || (enabled && values.length!=SharedCategory.values.length)) {
      throw const FormatException('Capacidades compartilhadas inconsistentes');
    }
    return SharedCapabilities(enabled,Set.unmodifiable(values));
  }
}
class SharedGrant {
  const SharedGrant(this.category,this.localAllowed,this.peerAllowed,this.localRevision,this.peerRevision,this.pending,this.received);
  final SharedCategory category;
  final bool localAllowed,peerAllowed;
  final int localRevision,peerRevision,pending,received;
  bool get mutual => localAllowed && peerAllowed;
  factory SharedGrant.decode(Object? raw) {
    final m=sharedExact(raw,{'category','localAllowed','peerAllowed','localRevision','peerRevision','pending','received'});
    return SharedGrant(SharedCategory.fromWire(m['category']),sharedBool(m,'localAllowed'),
      sharedBool(m,'peerAllowed'),sharedInt(m,'localRevision',0,0x7fffffffffffffff),sharedInt(m,'peerRevision',0,0x7fffffffffffffff),
      sharedInt(m,'pending',0,sharedRecordLimit),sharedInt(m,'received',0,sharedRecordLimit));
  }
}
class SharedConnection {
  SharedConnection._({
    required this.phase,required this.message,required this.qr,required this.matrix,
    required this.code,required this.confirmationToken,required this.sharedTransport,
    required this.pairingPhase,required this.ready,required this.scope,required this.own,
    required this.dailyCoordinator,required this.reconnectAvailable,required this.reconnectPaused,required this.grants,
  });
  final String phase,message,qr,matrix,code,confirmationToken,pairingPhase,own;
  final bool sharedTransport,ready,dailyCoordinator,reconnectAvailable,reconnectPaused;
  final SharedScope? scope;
  final Map<SharedCategory,SharedGrant> grants;
  String? get displayedProof => phase=='confirm' && sharedTransport &&
      code.isNotEmpty && confirmationToken.isNotEmpty ? '$confirmationToken:$code' : null;
  factory SharedConnection.decode(Object? raw) {
    final m=sharedExact(raw,{
      'phase','message','qr','matrix','code','confirmationToken','sharedTransport',
      'pairingPhase','ready','epoch','peer','own','dailyCoordinator','reconnectAvailable','reconnectPaused','grants',
    });
    final ready=sharedBool(m,'ready'),epoch=sharedText(m,'epoch',36),peer=sharedText(m,'peer',64);
    final scope=epoch.isEmpty&&peer.isEmpty?null:SharedScope(epoch,peer);
    final own=sharedText(m,'own',64),pairingPhase=sharedText(m,'pairingPhase',16);
    final phase=sharedText(m,'phase',16),code=sharedText(m,'code',11),token=sharedText(m,'confirmationToken',36);
    final matrix=sharedText(m,'matrix',10000), daily=sharedBool(m,'dailyCoordinator');
    final reconnectAvailable=sharedBool(m,'reconnectAvailable'),reconnectPaused=sharedBool(m,'reconnectPaused');
    if(!const {'offline','starting','offering','confirm','waiting','connected','error'}.contains(phase) ||
        !const {'NONE','PENDING','READY','RETIRING','ORPHAN'}.contains(pairingPhase) ||
        (code.isNotEmpty&&!RegExp(r'^[0-9A-F]{5} [0-9A-F]{5}$').hasMatch(code)) ||
        (matrix.isNotEmpty&&!RegExp(r'^[01]+$').hasMatch(matrix)) ||
        (token.isNotEmpty && sharedUuid(token)!=token) ||
        (ready&&(scope==null||pairingPhase!='READY'||sharedPin(own)==scope.peer||daily!=(own.compareTo(scope.peer)<0))) ||
        (!ready&&(own.isNotEmpty||daily||reconnectAvailable||reconnectPaused))) {
      throw const FormatException('Estado de conexão compartilhada inválido');
    }
    final values=m['grants'];
    if(values is! List || values.length!=(ready?SharedCategory.values.length:0)) {
      throw const FormatException('Consentimentos inválidos');
    }
    final grants=<SharedCategory,SharedGrant>{};
    for(final rawGrant in values) {
      final grant=SharedGrant.decode(rawGrant);
      if(grants.containsKey(grant.category)||(grant.localAllowed&&grant.localRevision==0)||(grant.peerAllowed&&grant.peerRevision==0)||(!grant.mutual&&(grant.pending>0||grant.received>0))) {
        throw const FormatException('Consentimento inválido');
      }
      grants[grant.category]=grant;
    }
    return SharedConnection._(phase:phase,message:sharedText(m,'message',1024),
      qr:sharedText(m,'qr',200),matrix:matrix,code:code,confirmationToken:token,
      sharedTransport:sharedBool(m,'sharedTransport'),pairingPhase:pairingPhase,ready:ready,
      scope:scope,own:own,dailyCoordinator:daily,reconnectAvailable:reconnectAvailable,reconnectPaused:reconnectPaused,grants:Map.unmodifiable(grants));
  }
}
/// A content-free foreground notification may be emitted only when the
/// same confirmed pair and the exact same bilateral category grants receive
/// additional records. Opening an existing vault, re-pairing, and re-grant
/// never announce old records. Never expose a prompt, mood or record text.
bool hasNewPartnerNotice(SharedConnection? previous, SharedConnection next) {
  if (previous == null || !previous.ready || !next.ready ||
      previous.own != next.own || previous.scope == null ||
      next.scope?.same(previous.scope!) != true) {
    return false;
  }
  for (final category in [SharedCategory.mood, SharedCategory.answer]) {
    final before = previous.grants[category];
    final after = next.grants[category];
    if (before != null && after != null && before.mutual && after.mutual &&
        before.localRevision == after.localRevision &&
        before.peerRevision == after.peerRevision &&
        after.received > before.received) {
      return true;
    }
  }
  return false;
}

class SharedRecordPage {
  const SharedRecordPage(this.token,this.nextOffset,this.records);
  final String token;
  final int nextOffset;
  final List<SharedRecord> records;
  factory SharedRecordPage.decode(Object? raw,SharedScope scope,SharedCategory category,int limit,int offset) {
    final m=sharedExact(raw,{'token','nextOffset','records'});
    final list=m['records'];
    if(list is! List || list.length>limit) throw const FormatException('Página compartilhada inválida');
    final records=[for(final row in list) SharedRecord.decode(row,scope,category)];
    final next=sharedInt(m,'nextOffset',-1,sharedRecordLimit);
    if(records.map((r)=>r.id).toSet().length!=records.length ||
        (next!=-1&&(records.isEmpty||next!=offset+records.length))) {
      throw const FormatException('Página compartilhada inconsistente');
    }
    return SharedRecordPage(sharedPin(m['token']),next,List.unmodifiable(records));
  }
}

class SharedAnswerGrant {
  SharedAnswerGrant._(this.scope,this.question,this.localAllowed,this.peerAllowed,this.expected);
  final SharedScope scope;
  final SharedQuestion question;
  final bool localAllowed,peerAllowed;
  final Map<String,Object> expected;
  factory SharedAnswerGrant.decode(Object? raw,SharedScope scope,SharedQuestion question) {
    final m=sharedExact(raw,{'localConsent','peerConsent','localRevision','peerRevision','localAllowed','peerAllowed'});
    final local=sharedBool(m,'localAllowed'),peer=sharedBool(m,'peerAllowed');
    final a=sharedInt(m,'localConsent',1,0x7fffffffffffffff),b=sharedInt(m,'peerConsent',1,0x7fffffffffffffff);
    final c=sharedInt(m,'localRevision',0,0x7fffffffffffffff),d=sharedInt(m,'peerRevision',0,0x7fffffffffffffff);
    if((local&&c==0)||(peer&&d==0)) throw const FormatException('Consentimento da pergunta inválido');
    return SharedAnswerGrant._(scope,question,local,peer,Map.unmodifiable({
      'localConsent':a,'peerConsent':b,'localRevision':c,'peerRevision':d,
    }));
  }
}

class SharedShareProof {
  SharedShareProof._(this.scope,this.category,this.question,this.fields);
  final SharedScope scope;
  final SharedCategory category;
  final SharedQuestion? question;
  final Map<String,Object> fields;
  factory SharedShareProof.decode(Object? raw,SharedScope scope,
      SharedCategory category,{SharedQuestion? question}) {
    final m=sharedExact(raw,{'localConsent','peerConsent','localReveal','peerReveal'});
    final a=sharedInt(m,'localConsent',1,0x7fffffffffffffff);
    final b=sharedInt(m,'peerConsent',1,0x7fffffffffffffff);
    final c=sharedInt(m,'localReveal',0,0x7fffffffffffffff);
    final d=sharedInt(m,'peerReveal',0,0x7fffffffffffffff);
    if((category==SharedCategory.answer)!=(question!=null)||
        (category==SharedCategory.answer?(c==0||d==0):(c!=0||d!=0))) {
      throw const FormatException('Autorização compartilhada inválida');
    }
    return SharedShareProof._(scope,category,question,Map.unmodifiable({
      'localConsent':a,'peerConsent':b,'localReveal':c,'peerReveal':d,
    }));
  }
  void verify(SharedIdentityBinding binding,{SharedQuestion? displayed}) {
    if(!scope.same(binding.scope)||category!=binding.category||
        question?.authorScope!=displayed?.authorScope||
        question?.stableId!=displayed?.stableId||question?.prompt!=displayed?.prompt) {
      throw const FormatException('Autorização de outro registro/pergunta');
    }
  }
}

class SharedProfileSeedGrant {
  const SharedProfileSeedGrant(this.seeded,this.localConsent,this.peerConsent);
  final bool seeded;
  final int localConsent,peerConsent;
  factory SharedProfileSeedGrant.decode(Object? raw) {
    final m=sharedExact(raw,{'seeded','localConsent','peerConsent'});
    return SharedProfileSeedGrant(sharedBool(m,'seeded'),sharedInt(m,'localConsent',0,0x7fffffffffffffff),
      sharedInt(m,'peerConsent',0,0x7fffffffffffffff));
  }
}
class SharedProfileSeedState {
  SharedProfileSeedState(this.scope,this.grants);
  final SharedScope scope;
  final Map<SharedCategory,SharedProfileSeedGrant> grants;
  factory SharedProfileSeedState.decode(Object? raw,SharedScope scope) {
    final m=sharedExact(raw,{'NAME','DATES'});
    return SharedProfileSeedState(scope,Map.unmodifiable({
      SharedCategory.name:SharedProfileSeedGrant.decode(m['NAME']),
      SharedCategory.dates:SharedProfileSeedGrant.decode(m['DATES']),
    }));
  }
  bool? seeded(SharedConnection displayed,SharedCategory category) {
    final native=grants[category],visible=displayed.grants[category];
    if(!displayed.ready||displayed.scope?.same(scope)!=true||native==null||visible==null||
        !visible.mutual||native.localConsent!=visible.localRevision||native.peerConsent!=visible.peerRevision)return null;
    return native.seeded;
  }
}

class SharedWaitingProof {
  const SharedWaitingProof(this.binding,this.localReveal,this.peerReveal);
  final String binding;
  final int localReveal,peerReveal;
  static SharedWaitingProof? decode(Object? raw,String flag,{required bool existing}) {
    if(raw is Map&&raw[flag]==false) {
      sharedExact(raw,{flag});return null;
    }
    final m=sharedExact(raw,{flag,'binding','localReveal','peerReveal'});
    if(!sharedBool(m,flag))throw const FormatException('Espera de resposta inválida');
    final binding=sharedText(m,'binding',36);
    final local=sharedInt(m,'localReveal',0,0x7fffffffffffffff);
    final peer=sharedInt(m,'peerReveal',0,0x7fffffffffffffff);
    if(binding.isNotEmpty)sharedUuid(binding);
    if(existing&&(binding.isEmpty||local==0))throw const FormatException('Reserva de resposta inválida');
    return SharedWaitingProof(binding,local,peer);
  }
}

class SharedAutoAnswerState {
  const SharedAutoAnswerState(this.scope,this.allowed,this.revision,
      this.localConsent,this.peerConsent,this.waiting);
  final SharedScope scope;
  final bool allowed;
  final int revision,localConsent,peerConsent,waiting;
  bool matches(SharedConnection displayed) {
    final grant=displayed.grants[SharedCategory.answer];
    return displayed.ready&&displayed.scope?.same(scope)==true&&
      grant!=null&&grant.mutual&&grant.localRevision==localConsent&&grant.peerRevision==peerConsent;
  }
  factory SharedAutoAnswerState.decode(Object? raw,SharedScope scope) {
    final m=sharedExact(raw,{'allowed','revision','localConsent','peerConsent','waiting'});
    final allowed=sharedBool(m,'allowed');
    final revision=sharedInt(m,'revision',0,0x7fffffffffffffff);
    final local=sharedInt(m,'localConsent',0,0x7fffffffffffffff);
    final peer=sharedInt(m,'peerConsent',0,0x7fffffffffffffff);
    final waiting=sharedInt(m,'waiting',0,256);
    if((allowed&&(revision==0||local==0||peer==0))||(!allowed&&waiting!=0))
      throw const FormatException('Preferência de respostas inválida');
    return SharedAutoAnswerState(scope,allowed,revision,local,peer,waiting);
  }
}

class SharedPool {
  const SharedPool(this.digest,this.ids);
  final String digest;
  final List<String> ids;
  factory SharedPool.decode(Object? raw) {
    final m=sharedExact(raw,{'digest','ids'});
    final values=m['ids'];
    if(values is! List||values.isEmpty||values.length>512) {
      throw const FormatException('Lista de perguntas inválida');
    }
    final ids=values.map(sharedOpaque).toList();
    if(ids.toSet().length!=ids.length) throw const FormatException('Pergunta repetida');
    return SharedPool(sharedPin(m['digest']),List.unmodifiable(ids));
  }
}

/// Typed service, not used by active screens until native flag + UI gates pass.
/// The native encrypted journal is the only source of projection/pending state.
class SharedLink {
  const SharedLink({MethodChannel channel=const MethodChannel('br.com.miauapps.miau_couple/shared-v2')})
      : _channel=channel;
  final MethodChannel _channel;
  Future<SharedCapabilities> capabilities() async =>
      SharedCapabilities.decode(await _channel.invokeMethod<Object?>('capabilities'));

  Future<Object?> _enabled(String method,[Object? args,bool Function()? stillCurrent]) async {
    if(!(await capabilities()).enabled) {
      throw PlatformException(code:'SHARED_DISABLED',message:'Compartilhamento em preparação.');
    }
    if(stillCurrent!=null&&!stillCurrent()) {
      throw PlatformException(code:'LOCAL_CHANGED',message:'O registro local mudou. Confirme novamente.');
    }
    return _channel.invokeMethod<Object?>(method,args);
  }
  Future<bool> saveAutomatic(SharedConnection state,String batchId,String expected,String personal,
      List<Map<String,Object>> changes,{required bool Function() stillCurrent}) async {
    final scope=state.scope;
    if(!state.ready||scope==null||changes.isEmpty||changes.length>64)throw const FormatException('Alteração compartilhada inválida');
    final m=sharedExact(await _enabled('saveAutomatic',{
      ...scope.fields,'own':state.own,'batchId':sharedUuid(batchId),'expected':expected,
      'personal':personal,'changes':changes,
    },stillCurrent),{'saved','pendingIntent'});
    if(!sharedBool(m,'saved'))throw const FormatException('Registro pessoal não salvo');
    return sharedBool(m,'pendingIntent');
  }

  Future<void> refreshInbox()async{
    try{
      await _channel.invokeMethod<void>('refreshInbox');
    }on MissingPluginException{
      // Older transports use the regular polling interval.
    }on PlatformException{
      // A lock can race navigation. The next unlock drains the inbox.
    }
  }
  Future<int?> changeVersion()=>_channel.invokeMethod<int>('version');

  Future<SharedConnection> connection() async =>
      SharedConnection.decode(await _enabled('connection'));
  Future<void> pauseReconnect(SharedConnection displayed,bool paused,{bool Function()? stillCurrent}) async {
    final scope=displayed.scope;
    if(!displayed.ready||scope==null)throw const FormatException('Vínculo indisponível');
    await _enabled('pauseReconnect',{...scope.fields,'expected':displayed.reconnectPaused,'paused':paused},stillCurrent);
  }
  Future<void> invite({bool Function()? stillCurrent}) async { await _enabled('invite',null,stillCurrent); }
  Future<void> connect(String qr,{bool Function()? stillCurrent}) async { await _enabled('connect',{'qr':qr},stillCurrent); }
  Future<String?> takePendingInvite() async {
    try{
      final raw=await _channel.invokeMethod<String>('takePendingInvite');
      return raw==null?null:normalizeInviteInput(raw);
    }on MissingPluginException{
      return null;
    }on PlatformException{
      return null;
    }
  }
  Future<bool> shareInviteLink(String link) async {
    final normalized=inviteLinkFromQr(link);
    if(normalized==null)return false;
    try{
      return await _channel.invokeMethod<bool>('shareInviteLink',{'link':normalized})==true;
    }on MissingPluginException{
      return false;
    }on PlatformException{
      return false;
    }
  }
  Future<void> confirm(SharedConnection displayed,{bool Function()? stillCurrent}) async {
    final proof=displayed.displayedProof;
    if(proof==null) throw const FormatException('Confirme o código exibido');
    await _enabled('confirm',{'proof':proof},stillCurrent);
  }
  Future<void> cancel({bool Function()? stillCurrent}) async { await _enabled('cancel',null,stillCurrent); }
  Future<void> forget(SharedScope scope,{bool Function()? stillCurrent}) async { await _enabled('forget',scope.fields,stillCurrent); }
  Future<void> allow(SharedConnection displayed,Map<SharedCategory,bool> selected,{bool Function()? stillCurrent}) async {
    final scope=displayed.scope;
    if(!displayed.ready||scope==null||selected.isEmpty||
        selected.keys.any((key)=>!displayed.grants.containsKey(key))) {
      throw const FormatException('Escolha categorias no vínculo atual');
    }
    await _enabled('allow',{...scope.fields,'selection':{
      for(final e in selected.entries)e.key.wire:{
        'allowed':e.value,
        'localRevision':displayed.grants[e.key]!.localRevision,
        'peerRevision':displayed.grants[e.key]!.peerRevision,
      },
    }},stillCurrent);
  }
  Future<SharedProfileSeedState> profileSeedStatus(SharedScope scope) async =>
      SharedProfileSeedState.decode(await _enabled('profileSeedStatus',scope.fields),scope);
  Future<void> seedCurrentProfile(SharedConnection displayed,Map<SharedCategory,SharedPayload> selected,
      {bool Function()? stillCurrent}) async {
    final scope=displayed.scope;
    if(!displayed.ready||scope==null||selected.isEmpty||selected.length>2||
        selected.entries.any((e)=>!const {SharedCategory.name,SharedCategory.dates}.contains(e.key)||
            e.value.category!=e.key||displayed.grants[e.key]?.mutual!=true))
      throw const FormatException('Escolha nome e datas no vínculo atual');
    await _enabled('seedCurrentProfile',{...scope.fields,'selection':{
      for(final e in selected.entries)e.key.wire:{
        'payload':e.value.fields,'proof':{
          'localConsent':displayed.grants[e.key]!.localRevision,
          'peerConsent':displayed.grants[e.key]!.peerRevision,'localReveal':0,'peerReveal':0,
        },
      },
    }},stillCurrent);
  }
  Future<SharedAutoAnswerState> autoAnswerState(SharedScope scope) async =>
      SharedAutoAnswerState.decode(await _enabled('autoAnswerState',scope.fields),scope);
  Future<void> selectAutoAnswers(SharedAutoAnswerState displayed,bool enabled,
      {bool Function()? stillCurrent}) async {
    await _enabled('selectAutoAnswers',{...displayed.scope.fields,'expectedAllowed':displayed.allowed,
      'expectedRevision':displayed.revision,'localConsent':displayed.localConsent,
      'peerConsent':displayed.peerConsent,'enabled':enabled},stillCurrent);
  }
  Future<SharedWaitingProof?> waitingAnswerSource(SharedScope scope,String source,SharedQuestion displayed) async =>
      SharedWaitingProof.decode(await _enabled('waitingAnswerSource',{...scope.fields,
        'source':sharedOpaque(source),...displayed.fields}),'waiting',existing:true);
  Future<SharedWaitingProof?> newAnswerEligible(SharedScope scope,String source,SharedQuestion displayed) async =>
      SharedWaitingProof.decode(await _enabled('newAnswerEligible',{...scope.fields,
        'source':sharedOpaque(source),...displayed.fields}),'eligible',existing:false);
  Future<SharedAnswerGrant> answerGrant(SharedScope scope,SharedQuestion displayed) async =>
      SharedAnswerGrant.decode(await _enabled('answerGrant',{...scope.fields,...displayed.fields}),scope,displayed);
  Future<void> allowAnswer(SharedAnswerGrant displayed,bool enabled,{bool Function()? stillCurrent}) async {
    await _enabled('allowAnswer',{...displayed.scope.fields,...displayed.question.fields,
      'enabled':enabled,'expected':displayed.expected},stillCurrent);
  }
  SharedIdentityBinding? _decodeLookup(Object? raw,SharedScope scope,SharedCategory category,String source) {
    if(raw is Map&&raw['found']==false) {
      sharedExact(raw,{'found'});return null;
    }
    final m=sharedExact(raw,{'found','id','category','source'});
    if(m['found']!=true||m['category']!=category.wire||m['source']!=source) {
      throw const FormatException('Reserva incompatível');
    }
    return SharedIdentityBinding(scope,category,source,sharedUuid(m['id']));
  }
  Future<SharedIdentityBinding?> lookupRecord(SharedScope scope,SharedCategory category,String source) async {
    if(category==SharedCategory.answer||category==SharedCategory.daily) throw const FormatException('Use ação específica da pergunta');
    return _decodeLookup(await _enabled('lookupRecord',{...scope.fields,'category':category.wire,
      'source':sharedOpaque(source)}),scope,category,source);
  }
  Future<SharedIdentityBinding?> lookupAnswer(SharedScope scope,String source,SharedQuestion displayed) async =>
      _decodeLookup(await _enabled('lookupAnswer',{...scope.fields,'source':sharedOpaque(source),
        ...displayed.fields}),scope,SharedCategory.answer,source);

  Future<SharedIdentityBinding> reserveRecord(
      SharedScope scope,SharedCategory category,String source,{bool Function()? stillCurrent}) async {
    if(category==SharedCategory.answer||category==SharedCategory.daily) {
      throw const FormatException('Use ação específica da pergunta');
    }
    final m=sharedExact(await _enabled('reserveRecord',{...scope.fields,
      'category':category.wire,'source':sharedOpaque(source)},stillCurrent),{'id','category','source'});
    if(m['category']!=category.wire||m['source']!=source) {
      throw const FormatException('Reserva compartilhada incompatível');
    }
    return SharedIdentityBinding(scope,category,source,sharedUuid(m['id']));
  }
  Future<SharedIdentityBinding> reserveAnswer(
      SharedScope scope,String source,SharedQuestion displayed,{bool Function()? stillCurrent}) async {
    final m=sharedExact(await _enabled('reserveAnswer',{...scope.fields,
      'source':sharedOpaque(source),...displayed.fields},stillCurrent),{'id','category','source'});
    if(m['category']!=SharedCategory.answer.wire||m['source']!=source) {
      throw const FormatException('Reserva compartilhada incompatível');
    }
    return SharedIdentityBinding(scope,SharedCategory.answer,source,sharedUuid(m['id']));
  }
  Future<SharedShareProof> recordProof(SharedScope scope,SharedCategory category) async {
    if(category==SharedCategory.answer||category==SharedCategory.daily) {
      throw const FormatException('Use ação específica da pergunta');
    }
    return SharedShareProof.decode(await _enabled('recordProof',{
      ...scope.fields,'category':category.wire,
    }),scope,category);
  }
  Future<SharedShareProof> answerProof(SharedScope scope,SharedQuestion displayed) async =>
      SharedShareProof.decode(await _enabled('answerProof',{
        ...scope.fields,...displayed.fields,
      }),scope,SharedCategory.answer,question:displayed);
  void _verifyBinding(SharedIdentityBinding binding,SharedCategory category) {
    if(binding.category!=category||binding.retired) {
      throw const FormatException('Identidade compartilhada incompatível');
    }
  }
  Future<void> queueRecord(SharedIdentityBinding binding,SharedPayload payload,{required SharedShareProof proof,bool Function()? stillCurrent}) async {
    if(payload.category==SharedCategory.answer||payload.category==SharedCategory.daily) {
      throw const FormatException('Use ação específica da pergunta');
    }
    _verifyBinding(binding,payload.category);
    proof.verify(binding);
    await _enabled('queueRecord',{...binding.scope.fields,'source':binding.source,'id':binding.network,
      'category':binding.category.wire,'deleted':false,'payload':payload.fields,'proof':proof.fields},stillCurrent);
  }
  Future<void> removeRecord(SharedIdentityBinding binding,{SharedShareProof? proof,bool Function()? stillCurrent}) async {
    if(binding.category==SharedCategory.answer||binding.category==SharedCategory.daily) {
      throw const FormatException('Use ação específica da pergunta');
    }
    _verifyBinding(binding,binding.category);
    proof?.verify(binding);
    await _enabled('queueRecord',{...binding.scope.fields,'source':binding.source,'id':binding.network,
      'category':binding.category.wire,'deleted':true,'payload':<String,Object>{},'proof':proof?.fields??<String,Object>{}},stillCurrent);
  }
  Future<void> queueAnswer(SharedIdentityBinding binding,SharedQuestion displayed,
      String response,DateTime when,{required SharedShareProof proof,bool Function()? stillCurrent}) async {
    _verifyBinding(binding,SharedCategory.answer);
    proof.verify(binding,displayed:displayed);
    await _enabled('queueAnswer',{...binding.scope.fields,'source':binding.source,'id':binding.network,
      ...displayed.fields,'response':response,'when':when.toUtc().toIso8601String(),'deleted':false,'proof':proof.fields},stillCurrent);
  }
  Future<void> removeAnswer(SharedIdentityBinding binding,SharedQuestion displayed,{SharedShareProof? proof,bool Function()? stillCurrent}) async {
    _verifyBinding(binding,SharedCategory.answer);
    proof?.verify(binding,displayed:displayed);
    await _enabled('queueAnswer',{...binding.scope.fields,'source':binding.source,'id':binding.network,
      ...displayed.fields,'response':'','when':'','deleted':true,'proof':proof?.fields??<String,Object>{}},stillCurrent);
  }
  Future<List<SharedQuestion>> questionCatalog(SharedScope scope) async {
    final raw=await _enabled('questionCatalog',scope.fields);
    if(raw is! List||raw.length>512)throw const FormatException('Catálogo compartilhado inválido');
    final result=<SharedQuestion>[];
    final ids=<String>{};
    for(final row in raw) {
      final m=sharedExact(row,{'authorScope','questionId','prompt'});
      final author=sharedPin(m['authorScope']);
      final q=SharedQuestion(author,sharedOpaque(m['questionId']),sharedText(m,'prompt',1600));
      if(!ids.add('${q.authorScope}:${q.stableId}'))throw const FormatException('Catálogo compartilhado ambíguo');
      result.add(q);
    }
    return List.unmodifiable(result);
  }
  Future<SharedPool> dailyPool(SharedScope scope,List<SharedQuestion> locallyVerifiedPool) async {
    return SharedPool.decode(await _enabled('dailyPool',{...scope.fields,
      'pool':[for(final q in locallyVerifiedPool)q.fields]}));
  }
  Future<SharedDailyPayload> assignDaily(SharedScope scope,String day,
      List<SharedQuestion> locallyVerifiedPool,SharedPool verifiedPool,{bool Function()? stillCurrent}) async {
    final result=SharedPayload.decode(SharedCategory.daily,await _enabled('assignDaily',{
      ...scope.fields,'day':day,'poolDigest':verifiedPool.digest,
      'pool':[for(final q in locallyVerifiedPool)q.fields],
    },stillCurrent)) as SharedDailyPayload;
    // A past assignment can have an older digest, but never invent a new
    // prompt. Caller must resolve against the exact local pool before display.
    if(result.day!=day) throw const FormatException('Dia compartilhado incompatível');
    return result;
  }
  Future<SharedRecordPage> records(SharedScope scope,SharedCategory category,
      {int offset=0,int limit=16,String token=''}) async {
    if(offset<0||offset>sharedRecordLimit||limit<1||limit>32||(offset>0&&token.isEmpty)) {
      throw const FormatException('Página inválida');
    }
    if(token.isNotEmpty) sharedPin(token);
    return SharedRecordPage.decode(await _enabled('records',{...scope.fields,
      'category':category.wire,'offset':offset,'limit':limit,'token':token}),scope,category,limit,offset);
  }
}
