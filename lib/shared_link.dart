import 'package:flutter/services.dart';

import 'shared_model.dart';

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
  const SharedGrant(this.category,this.localAllowed,this.peerAllowed,this.pending,this.received);
  final SharedCategory category;
  final bool localAllowed,peerAllowed;
  final int pending,received;
  bool get mutual => localAllowed && peerAllowed;
  factory SharedGrant.decode(Object? raw) {
    final m=sharedExact(raw,{'category','localAllowed','peerAllowed','pending','received'});
    return SharedGrant(SharedCategory.fromWire(m['category']),sharedBool(m,'localAllowed'),
      sharedBool(m,'peerAllowed'),sharedInt(m,'pending',0,1024),sharedInt(m,'received',0,1024));
  }
}
class SharedConnection {
  SharedConnection._({
    required this.phase,required this.message,required this.qr,required this.matrix,
    required this.code,required this.confirmationToken,required this.sharedTransport,
    required this.pairingPhase,required this.ready,required this.scope,required this.own,
    required this.dailyCoordinator,required this.grants,
  });
  final String phase,message,qr,matrix,code,confirmationToken,pairingPhase,own;
  final bool sharedTransport,ready,dailyCoordinator;
  final SharedScope? scope;
  final Map<SharedCategory,SharedGrant> grants;
  String? get displayedProof => phase=='confirm' && sharedTransport &&
      code.isNotEmpty && confirmationToken.isNotEmpty ? '$confirmationToken:$code' : null;
  factory SharedConnection.decode(Object? raw) {
    final m=sharedExact(raw,{
      'phase','message','qr','matrix','code','confirmationToken','sharedTransport',
      'pairingPhase','ready','epoch','peer','own','dailyCoordinator','grants',
    });
    final ready=sharedBool(m,'ready'),epoch=sharedText(m,'epoch',36),peer=sharedText(m,'peer',64);
    final scope=epoch.isEmpty&&peer.isEmpty?null:SharedScope(epoch,peer);
    final own=sharedText(m,'own',64),pairingPhase=sharedText(m,'pairingPhase',16);
    final phase=sharedText(m,'phase',16),code=sharedText(m,'code',11),token=sharedText(m,'confirmationToken',36);
    final matrix=sharedText(m,'matrix',10000), daily=sharedBool(m,'dailyCoordinator');
    if(!const {'offline','starting','offering','confirm','waiting','connected','error'}.contains(phase) ||
        !const {'NONE','PENDING','READY','RETIRING','ORPHAN'}.contains(pairingPhase) ||
        (code.isNotEmpty&&!RegExp(r'^[0-9A-F]{5} [0-9A-F]{5}$').hasMatch(code)) ||
        (matrix.isNotEmpty&&!RegExp(r'^[01]+$').hasMatch(matrix)) ||
        (token.isNotEmpty && sharedUuid(token)!=token) ||
        (ready&&(scope==null||pairingPhase!='READY'||sharedPin(own)==scope.peer||daily!=(own.compareTo(scope.peer)<0))) ||
        (!ready&&(own.isNotEmpty||daily))) {
      throw const FormatException('Estado de conexão compartilhada inválido');
    }
    final values=m['grants'];
    if(values is! List || values.length!=(ready?SharedCategory.values.length:0)) {
      throw const FormatException('Consentimentos inválidos');
    }
    final grants=<SharedCategory,SharedGrant>{};
    for(final rawGrant in values) {
      final grant=SharedGrant.decode(rawGrant);
      if(grants.containsKey(grant.category)||(!grant.mutual&&(grant.pending>0||grant.received>0))) {
        throw const FormatException('Consentimento inválido');
      }
      grants[grant.category]=grant;
    }
    return SharedConnection._(phase:phase,message:sharedText(m,'message',1024),
      qr:sharedText(m,'qr',200),matrix:matrix,code:code,confirmationToken:token,
      sharedTransport:sharedBool(m,'sharedTransport'),pairingPhase:pairingPhase,ready:ready,
      scope:scope,own:own,dailyCoordinator:daily,grants:Map.unmodifiable(grants));
  }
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
    final next=sharedInt(m,'nextOffset',-1,1024);
    if(records.map((r)=>r.id).toSet().length!=records.length ||
        (next!=-1&&(records.isEmpty||next!=offset+records.length))) {
      throw const FormatException('Página compartilhada inconsistente');
    }
    return SharedRecordPage(sharedPin(m['token']),next,List.unmodifiable(records));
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

  Future<Object?> _enabled(String method,[Object? args]) async {
    if(!(await capabilities()).enabled) {
      throw PlatformException(code:'SHARED_DISABLED',message:'Compartilhamento em preparação.');
    }
    return _channel.invokeMethod<Object?>(method,args);
  }
  Future<SharedConnection> connection() async =>
      SharedConnection.decode(await _enabled('connection'));
  Future<void> invite() async { await _enabled('invite'); }
  Future<void> connect(String qr) async { await _enabled('connect',{'qr':qr}); }
  Future<void> confirm(SharedConnection displayed) async {
    final proof=displayed.displayedProof;
    if(proof==null) throw const FormatException('Confirme o código exibido');
    await _enabled('confirm',{'proof':proof});
  }
  Future<void> cancel() async { await _enabled('cancel'); }
  Future<void> forget(SharedScope scope) async { await _enabled('forget',scope.fields); }
  Future<void> allow(SharedScope scope,Map<SharedCategory,bool> selected) async {
    if(selected.isEmpty) throw const FormatException('Escolha categorias');
    await _enabled('allow',{...scope.fields,'selection':{for(final e in selected.entries)e.key.wire:e.value}});
  }
  Future<void> allowAnswer(SharedScope scope,SharedQuestion displayed,bool enabled) async {
    await _enabled('allowAnswer',{...scope.fields,...displayed.fields,'enabled':enabled});
  }
  Future<void> queueRecord(SharedScope scope,String recordId,SharedPayload payload) async {
    if(payload.category==SharedCategory.answer||payload.category==SharedCategory.daily) {
      throw const FormatException('Use ação específica da pergunta');
    }
    await _enabled('queueRecord',{...scope.fields,'id':sharedUuid(recordId),
      'category':payload.category.wire,'deleted':false,'payload':payload.fields});
  }
  Future<void> removeRecord(SharedScope scope,String recordId,SharedCategory category) async {
    if(category==SharedCategory.answer||category==SharedCategory.daily) {
      throw const FormatException('Use ação específica da pergunta');
    }
    await _enabled('queueRecord',{...scope.fields,'id':sharedUuid(recordId),
      'category':category.wire,'deleted':true,'payload':<String,Object>{}});
  }
  Future<void> queueAnswer(SharedScope scope,String recordId,SharedQuestion displayed,
      String response,DateTime when) async {
    await _enabled('queueAnswer',{...scope.fields,'id':sharedUuid(recordId),...displayed.fields,
      'response':response,'when':when.toUtc().toIso8601String(),'deleted':false});
  }
  Future<void> removeAnswer(SharedScope scope,String recordId,SharedQuestion displayed) async {
    await _enabled('queueAnswer',{...scope.fields,'id':sharedUuid(recordId),...displayed.fields,
      'response':'','when':'','deleted':true});
  }
  Future<SharedPool> dailyPool(SharedScope scope,List<SharedQuestion> locallyVerifiedPool) async {
    return SharedPool.decode(await _enabled('dailyPool',{...scope.fields,
      'pool':[for(final q in locallyVerifiedPool)q.fields]}));
  }
  Future<void> queueDaily(SharedScope scope,SharedDailyPayload assignment,List<SharedQuestion> locallyVerifiedPool) async {
    await _enabled('queueDaily',{...scope.fields,...assignment.fields,
      'pool':[for(final q in locallyVerifiedPool)q.fields]});
  }
  Future<SharedRecordPage> records(SharedScope scope,SharedCategory category,
      {int offset=0,int limit=16,String token=''}) async {
    if(offset<0||offset>1024||limit<1||limit>32||(offset>0&&token.isEmpty)) {
      throw const FormatException('Página inválida');
    }
    if(token.isNotEmpty) sharedPin(token);
    return SharedRecordPage.decode(await _enabled('records',{...scope.fields,
      'category':category.wire,'offset':offset,'limit':limit,'token':token}),scope,category,limit,offset);
  }
}
