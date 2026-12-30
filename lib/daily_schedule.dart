import 'dart:math';

import 'shared_model.dart';

/// Candidate coordinator-side schedule. Persist the entire immutable decision
/// before enqueueing the DAILY event. Never generate on the non-coordinator.
/// The digest must be the canonical digest of the eligible pool, computed
/// and verified by the future local catalog adapter (not by a peer claim).
class DailySchedule {
  DailySchedule({Map<String,SharedDailyPayload> assigned=const {},Set<String> cycleUsed=const {}})
      : assigned=Map.unmodifiable(assigned),cycleUsed=Set.unmodifiable(cycleUsed) {
    if(assigned.length>3650||cycleUsed.length>512) {
      throw const FormatException('Limite do histórico de perguntas');
    }
    for(final entry in assigned.entries) {
      _civilDay(entry.key);
      if(entry.key!=entry.value.day) throw const FormatException('Data da pergunta inválida');
      sharedOpaque(entry.value.questionId);
      sharedPin(entry.value.poolDigest);
    }
    for(final id in cycleUsed) { sharedOpaque(id); }
  }
  final Map<String,SharedDailyPayload> assigned;
  final Set<String> cycleUsed;

  SharedDailyPayload? on(String day) => assigned[_civilDay(day)];

  ({DailySchedule next,SharedDailyPayload assignment}) assign({
    required String day,required bool coordinator,required List<String> eligible,
    required String verifiedPoolDigest,int Function(int)? pickIndex,
  }) {
    _civilDay(day);sharedPin(verifiedPoolDigest);
    if(!coordinator) throw const FormatException('Aguardando a pergunta do outro aparelho');
    final existing=assigned[day];
    if(existing!=null) return (next:this,assignment:existing);
    if(assigned.keys.any((previous)=>previous.compareTo(day)>0)) {
      throw const FormatException('Não crie pergunta retroativa');
    }
    if(eligible.isEmpty||eligible.length>512||eligible.toSet().length!=eligible.length) {
      throw const FormatException('Lista de perguntas inválida');
    }
    for(final q in eligible) {sharedOpaque(q);}
    var used=Set<String>.from(cycleUsed);
    var choices=eligible.where((q)=>!used.contains(q)).toList(growable:false);
    if(choices.isEmpty) {
      // Only begin a new cycle after every eligible question has been used.
      // Earlier assignments remain unchanged even across mode/catalog changes.
      used=<String>{};
      choices=List<String>.unmodifiable(eligible);
    }
    final index=pickIndex==null?Random.secure().nextInt(choices.length):pickIndex(choices.length);
    if(index<0||index>=choices.length) throw const FormatException('Sorteio inválido');
    final id=choices[index];
    used.add(id);
    final assignment=SharedDailyPayload(day,id,verifiedPoolDigest);
    final next=DailySchedule(assigned:{...assigned,day:assignment},cycleUsed:used);
    return (next:next,assignment:assignment);
  }

  Map<String,Object> toJson()=>{'assigned':[for(final a in assigned.values)a.fields],'used':cycleUsed.toList()};
  factory DailySchedule.fromJson(Object? raw) {
    final m=sharedExact(raw,{'assigned','used'});
    final values=m['assigned'],used=m['used'];
    if(values is! List||values.length>3650||used is! List||used.length>512) {
      throw const FormatException('Histórico de perguntas inválido');
    }
    final assignments=<String,SharedDailyPayload>{};
    for(final rawEntry in values) {
      final a=SharedPayload.decode(SharedCategory.daily,rawEntry) as SharedDailyPayload;
      if(assignments.containsKey(a.day)) throw const FormatException('Dia duplicado');
      assignments[a.day]=a;
    }
    final ids=used.map(sharedOpaque).toSet();
    if(ids.length!=used.length) throw const FormatException('Ciclo inválido');
    return DailySchedule(assigned:assignments,cycleUsed:ids);
  }
}

String _civilDay(String day) {
  if(!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)) throw const FormatException('Data inválida');
  final date=DateTime.tryParse('${day}T00:00:00Z');
  if(date==null || date.year<1900 || date.toIso8601String().substring(0,10)!=day) {
    throw const FormatException('Data inválida');
  }
  return day;
}
