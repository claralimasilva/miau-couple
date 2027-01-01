import 'event_schedule.dart';
import 'gift_card.dart';
import 'dart:async';
import 'dart:io' show Platform;

// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'page_help.dart';

import 'model.dart';
import 'shared_link.dart';
import 'shared_model.dart';
import 'shared_pair_panel.dart';
import 'shared_resource_adapter.dart';

/// Authored peer projection, separate from the person's own data/history.
/// Only visible inside an unlocked generation; no duplicate local records,
/// editing on behalf of the peer, or silent date conflict overwrite.
class SharedPeerPanel extends StatefulWidget {
  const SharedPeerPanel({super.key,required this.link,required this.scope,
    required this.category,required this.current,this.listCategory,this.recordId});
  final SharedLink link;
  final SharedScope scope;
  final SharedCategory category;
  final bool Function() current;
  final String? listCategory,recordId;

  @override
  State<SharedPeerPanel> createState()=>_SharedPeerPanelState();
}

class _SharedPeerPanelState extends State<SharedPeerPanel> {
  List<SharedRecord>? rows;
  String? error;
  Timer? poll;
  bool loading=false;
  int? stamp;
  bool get current=>mounted&&widget.current();

  @override
  void initState(){
    super.initState();
    unawaited(refresh());
    poll=Timer.periodic(const Duration(seconds:2),(_)=>refresh());
  }

  @override
  void didUpdateWidget(covariant SharedPeerPanel oldWidget){
    super.didUpdateWidget(oldWidget);
    if(oldWidget.category!=widget.category||
       oldWidget.recordId!=widget.recordId||
       oldWidget.listCategory!=widget.listCategory||
       !oldWidget.scope.same(widget.scope)){
      stamp=null;
      rows=null;
      error=null;
      unawaited(refresh());
    }
  }

  @override
  void dispose(){poll?.cancel();rows=null;super.dispose();}

  Future<void> refresh() async {
    if(!current) {
      if(mounted)setState((){rows=null;error='O cofre ou vínculo mudou.';});
      poll?.cancel();
      return;
    }
    if(loading)return;
    loading=true;
    try {
      if(Platform.isAndroid){
        final version=await widget.link.changeVersion();
        if(!current||version!=null&&version==stamp&&rows!=null&&error==null)return;
        stamp=version;
      }
      final status=await widget.link.connection();
      if(!current)return;
      if(!status.ready||status.scope==null||!widget.scope.same(status.scope!)||
        status.grants[widget.category]?.mutual!=true) {
        setState((){rows=null;error='Autorização indisponível neste vínculo.';});
        return;
      }
      final view=await SharedPeerView.load(widget.link,status,widget.category,
        stillUnlocked:()=>current);
      if(!current)return;
      final records=view.records.where((r)=>!r.isMemoryReaction).toList();
      final filter=widget.listCategory;
      setState(() {
        rows=widget.recordId!=null?records.where((row)=>row.id==widget.recordId).toList(growable:false)
          :filter==null?records:records.where((r) {
          final item=r.payload;
          return item is SharedEntryPayload&&item.listCategory==filter;
        }).toList(growable:false);
        error=null;
      });
    } catch (_) {
      if(current)setState((){rows=null;error='Não foi possível atualizar os registros. Confira o vínculo.';});
    } finally {loading=false;}
  }

  String date(String day) {
    if(day.isEmpty)return 'Sem data';
    if(day.length>=10&&isCivilDate(day.substring(0,10))){
      final civil=DateTime.tryParse(day.substring(0,10));
      if(civil!=null)return MaterialLocalizations.of(context).formatShortDate(civil);
    }
    final parsed=DateTime.tryParse(day);
    return parsed==null?'Data indisponível':MaterialLocalizations.of(context).formatShortDate(parsed.toLocal());
  }

  Widget record(SharedRecord row) {
    final payload=row.payload;
    final (title,detail)=switch(payload) {
      SharedMoodPayload p => ('Humor de ${date(p.day)}',Mood.values.byName(p.mood.name).label),
      SharedCalendarPayload p => (p.title,'${date(p.day)}\n${EventSchedule.read(p.note).summary}'),
      SharedIntimacyPayload p => ('Dia registrado pelo meu par',date(p.day)),
      SharedAnswerPayload p => (p.prompt,p.response),
      SharedEntryPayload p => (p.title,'${p.day.isEmpty?'':date(p.day)}${p.done?' · Concluído':''}\n${p.note}'),
      SharedDatesPayload p => ('Datas informadas pelo meu par','Juntos desde: ${date(p.start)}\n${p.wedding.isEmpty?'': 'Casamento: ${date(p.wedding)}'}'),
      SharedNamePayload p => ('Nome exibido',p.displayName),
      SharedDailyPayload _ => ('Pergunta do dia','Consulte a pergunta verificada na tela de Perguntas.'),
      SharedQuestionPayload p => ('Pergunta personalizada',p.prompt),
    };
    return Card(
      child:Padding(
        padding:const EdgeInsets.all(14),
        child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('Meu par',style:Theme.of(context).textTheme.labelMedium),
          Text(title,style:Theme.of(context).textTheme.titleMedium),
          if(payload is SharedEntryPayload && payload.category==SharedCategory.gift)
            GiftDetails(note:payload.note,title:payload.title,fromPeer:true,received:payload.done)
          else if(detail.trim().isNotEmpty) Text(detail.trim()),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context){
    final values=current?rows:null;
    return Scaffold(
      appBar:AppBar(title:Text(sharedCategoryLabels[widget.category]!,maxLines:1,overflow:TextOverflow.ellipsis),
        actions:const [PageHelp('Registros do meu par',['Aqui aparecem os registros compartilhados pelo seu par. Para editar seus próprios registros, volte à página da categoria.','Em Nós, abra Conexão e privacidade para revisar o que cada pessoa autorizou.'])]),
      body:SafeArea(child:Center(child:ConstrainedBox(
        constraints:const BoxConstraints(maxWidth:540),
        child:ListView(padding:const EdgeInsets.all(14),children:[
          Text(widget.recordId==null?'Do meu par':'Atualização do meu par'),
          if(error!=null) Semantics(liveRegion:true,child:Text(error!,style:TextStyle(color:Theme.of(context).colorScheme.error))),
          if(values==null&&error==null) const LinearProgressIndicator(),
          if(values!=null&&values.isEmpty) Padding(
            padding:const EdgeInsets.symmetric(vertical:24),child:Text(widget.recordId==null?'Nenhum registro recebido nesta categoria.':'Esta atualização não está mais disponível.')),
          if(values!=null) for(final row in values) record(row),
          if(error!=null) TextButton.icon(onPressed:loading?null:refresh,icon:const Icon(Icons.refresh),label:const Text('Atualizar')),
        ]),
      ))),
    );
  }
}
