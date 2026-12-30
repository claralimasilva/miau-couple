import 'dart:async';
import 'dart:math' as math;

// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'lan_link.dart';
import 'lan_panel.dart';
import 'shared_link.dart';
import 'shared_model.dart';

const sharedCategoryLabels = <SharedCategory,String>{
  SharedCategory.mood: 'Humores',
  SharedCategory.calendar: 'Calendário',
  SharedCategory.intimacy: 'Registros íntimos',
  SharedCategory.answer: 'Respostas',
  SharedCategory.memory: 'Memórias',
  SharedCategory.plan: 'Planos',
  SharedCategory.list: 'Listas',
  SharedCategory.gift: 'Presentes desejados',
  SharedCategory.dates: 'Datas do relacionamento',
  SharedCategory.name: 'Nome exibido',
  SharedCategory.daily: 'Pergunta do dia',
  SharedCategory.question: 'Perguntas personalizadas',
};

/// Real v2 pairing and consent route. Only reachable after the native
/// capability gate is explicitly enabled. QR and confirmation are real;
/// no profile fields or local history are passed to this widget.
class SharedPairPanel extends StatefulWidget {
  const SharedPairPanel({
    super.key,
    required this.link,
    required this.camera,
    required this.current,
    this.launch,
    this.onboarding = false,
  });

  final SharedLink link;
  final LanLink camera;
  final bool Function() current;
  final LanPanelLaunch? launch;
  final bool onboarding;

  @override
  State<SharedPairPanel> createState() => _SharedPairPanelState();
}

class _SharedPairPanelState extends State<SharedPairPanel> {
  final input = TextEditingController();
  SharedConnection? state;
  SharedAutoAnswerState? autoAnswers;
  Timer? poll;
  bool busy = false;
  bool reading = false;
  String? error;
  int revision = 0;

  bool get current => mounted && widget.current();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!current) return;
      await refresh();
      if (!current || state == null || state!.ready ||
          state!.pairingPhase != 'NONE' || state!.scope != null) return;
      if (widget.launch == LanPanelLaunch.invite) {
        await run(() => widget.link.invite(stillCurrent: () => current));
      } else if (widget.launch == LanPanelLaunch.scan) {
        await scan();
      }
    });
    poll = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!busy) unawaited(refresh());
    });
  }

  @override
  void dispose() {
    poll?.cancel();
    input.dispose();
    super.dispose();
  }

  Future<void> refresh({bool afterAction = false}) async {
    if (!current || reading || (busy&&!afterAction)) return;
    reading = true;
    final token = revision;
    try {
      final next = await widget.link.connection();
      SharedAutoAnswerState? choice;
      final scope=next.scope;
      if(next.ready&&scope!=null&&next.grants[SharedCategory.answer]?.mutual==true) {
        try {
          final value=await widget.link.autoAnswerState(scope);
          if(value.matches(next))choice=value;
        } catch (_) { choice=null; }
      }
      if (current && token == revision) setState(() {state=next;autoAnswers=choice;});
    } catch (_) {
      if (current && token == revision) {
        setState(() {
          state = null;
          autoAnswers=null;
          error = 'Conexão indisponível. Confira se o cofre está aberto.';
        });
      }
    } finally {
      reading = false;
    }
  }

  Future<void> run(Future<void> Function() operation) async {
    if (!current || busy) return;
    final token = ++revision;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await operation();
    } catch (_) {
      if (current && token == revision) {
        setState(() => error = 'A ação não foi concluída. Confira o vínculo e confirme novamente.');
      }
    } finally {
      if (current && token == revision) {
        setState(() => busy = false);
        await refresh();
      }
    }
  }

  Future<void> scan() async {
    if (!current || busy) return;
    String? scanned;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (!await widget.camera.requestCamera()) {
        if (current) setState(() => error = 'A câmera está indisponível. Você pode colar o código.');
        return;
      }
      if (!mounted||!current) return;
      scanned = await Navigator.of(context).push<String>(MaterialPageRoute(
        builder: (_) => ScanLanQr(link: widget.camera, prefix: 'miau-couple-lan-v2:'),
      ));
    } catch (_) {
      if (current) setState(() => error = 'Não foi possível ler o QR. Você pode colar o código.');
    } finally {
      if (current) setState(() => busy = false);
    }
    if (scanned != null && current) {
      final value = scanned;
      await run(() => widget.link.connect(value, stillCurrent: () => current));
    }
  }

  Future<void> choose(SharedConnection displayed, SharedCategory category,
      bool allowed) async {
    if (!current || busy) return;
    // Category grant never collects personal history. Sensitive categories
    // get one explicit explanation, then CAS uses the exact rendered revisions.
    if (allowed && {SharedCategory.intimacy,SharedCategory.answer}.contains(category)) {
      final yes = await showDialog<bool>(context: context,builder: (context) =>
        AlertDialog(
          scrollable:true,
          title: Text('Autorizar ${sharedCategoryLabels[category]}?'),
          content: Text(category == SharedCategory.answer
              ? 'Respostas novas serão compartilhadas automaticamente apenas quando os dois autorizarem esta categoria e a versão exata da pergunta. Nada do histórico será enviado automaticamente.'
              : 'Novos registros íntimos feitos após a autorização dos dois poderão ser compartilhados automaticamente. Os registros antigos continuam privados. Você pode pausar ou revogar a categoria.'),
          actions: [
            TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancelar')),
            FilledButton(onPressed:()=>Navigator.pop(context,true),child:const Text('Autorizar')),
          ],
        ));
      if (yes!=true || !current) return;
    }
    await run(() => widget.link.allow(displayed,{category:allowed},
      stillCurrent:()=>current));
  }

  Future<void> chooseAll(SharedConnection displayed, bool allowed) async {
    final scope=displayed.scope;
    if (!current || busy || scope==null || !displayed.ready ||
        displayed.grants.length!=SharedCategory.values.length) return;
    final yes=await showDialog<bool>(context:context,builder:(context)=>AlertDialog(
      scrollable:true,
      title:Text(allowed?'Compartilhar todas as categorias?':'Deixar tudo privado?'),
      content:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[
        Text(allowed
          ?'Os dois precisam autorizar. Novos registros e alterações de itens já compartilhados entram na fila automaticamente. Nenhum histórico privado é enviado. Respostas seguem a escolha separada de revelação automática ou manual abaixo.'
          :'As categorias serão revogadas neste aparelho. Registros pessoais continuam guardados; dados já recebidos pelo seu par não podem ser recolhidos.'),
        if(allowed) ...[
          const SizedBox(height:10),
          for(final category in SharedCategory.values)
            Padding(padding:const EdgeInsets.only(top:3),child:Text('• ${sharedCategoryLabels[category]}')),
        ],
      ]),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancelar')),
        FilledButton(onPressed:()=>Navigator.pop(context,true),
          child:Text(allowed?'Autorizar todas':'Deixar privado')),
      ],
    ));
    if(yes!=true||!current||state?.scope?.same(scope)!=true)return;
    // Use every revision actually shown at confirmation. Native CAS refuses
    // the entire selection if even one local/peer grant changed meanwhile.
    final selected={for(final category in SharedCategory.values)category:allowed};
    await run(()=>widget.link.allow(displayed,selected,stillCurrent:()=>current));
  }

  Future<void> chooseAutoReplies(SharedConnection displayed,SharedAutoAnswerState choice,bool enabled) async {
    if(!current||busy||!choice.matches(displayed))return;
    final yes=await showDialog<bool>(context:context,builder:(context)=>AlertDialog(
      scrollable:true,
      title:Text(enabled?'Revelar novas respostas quando os dois responderem?':'Pausar revelação automática?'),
      content:Text(enabled
        ?'Ao salvar uma nova resposta, ela fica cifrada no seu aparelho. Só enviamos o texto quando seu par também responder à versão exata da pergunta ou autorizar explicitamente sua revelação. Seu par precisa escolher a própria autorização. Rascunhos e respostas antigas ficam privados.'
        :'Respostas ainda aguardando ficam privadas neste aparelho. A autorização automática é revogada; uma autorização manual independente permanece. Dados que o par já recebeu não podem ser recolhidos.'),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancelar')),
        FilledButton(onPressed:()=>Navigator.pop(context,true),child:Text(enabled?'Autorizar novas respostas':'Pausar')),
      ],
    ));
    if(yes!=true||!current)return;
    await run(()=>widget.link.selectAutoAnswers(choice,enabled,stillCurrent:()=>current));
  }

  Future<void> forget(SharedConnection displayed) async {
    final scope = displayed.scope;
    if (!current || busy || scope == null) return;
    final yes = await showDialog<bool>(context:context,builder:(context)=>AlertDialog(
      scrollable:true,
      title:const Text('Remover vínculo?'),
      content:const Text('Os dados recebidos e pendências deste vínculo deixarão de aparecer aqui. Seus registros pessoais ficam no aparelho. Dados já recebidos pelo outro aparelho não podem ser recolhidos.'),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancelar')),
        TextButton(onPressed:()=>Navigator.pop(context,true),
          child:Text('Remover vínculo',style:TextStyle(color:Theme.of(context).colorScheme.error))),
      ],
    ));
    if(yes==true&&current) {
      await run(()=>widget.link.forget(scope,stillCurrent:()=>current));
    }
  }

  Future<void> forgetLegacy(SharedConnection displayed) async {
    final scope=displayed.scope;
    if (!current || busy || scope==null) return;
    final yes=await showDialog<bool>(context:context,builder:(context)=>AlertDialog(
      title:const Text('Trocar o vínculo antigo?'),
      content:const Text('O vínculo anterior compartilhava apenas humor. Para conectar todos os recursos, os dois precisam remover aquele vínculo e confirmar um novo QR. Os registros pessoais ficam salvos; o humor recebido antigo será retirado deste aparelho.'),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancelar')),
        TextButton(onPressed:()=>Navigator.pop(context,true),child:const Text('Remover vínculo antigo')),
      ],
    ));
    if(yes==true&&current) await run(()=>widget.link.forget(scope,stillCurrent:()=>current));
  }

  Widget autoAnswerControl(SharedConnection displayed) {
    final choice=autoAnswers;
    if(choice==null||!choice.matches(displayed))
      return const Padding(padding:EdgeInsets.only(top:8),child:Text('Atualizando a preferência de respostas…'));
    return SwitchListTile(contentPadding:EdgeInsets.zero,value:choice.allowed,
      onChanged:busy?null:(value)=>chooseAutoReplies(displayed,choice,value),
      title:const Text('Revelar novas respostas quando os dois responderem'),
      subtitle:Text(choice.allowed
        ?choice.waiting>0?'${choice.waiting} resposta(s) aguardando seu par':'Somente respostas novas, depois da autorização exata do par'
        :'Respostas ficam privadas até autorização manual'));
  }

  Widget grants(SharedConnection displayed) => Column(
    crossAxisAlignment:CrossAxisAlignment.stretch,
    children:[
      Text('O que compartilhar',style:Theme.of(context).textTheme.titleLarge),
      const SizedBox(height:6),
      const Text('Cada pessoa autoriza aqui. Depois que os dois autorizarem, novos registros e alterações de itens já compartilhados entram automaticamente na fila cifrada. O histórico privado não é enviado. Desative uma categoria para pausar.'),
      if(displayed.grants.values.any((g)=>!g.localAllowed))
        FilledButton.tonalIcon(onPressed:busy?null:()=>chooseAll(displayed,true),
          icon:const Icon(Icons.checklist),label:const Text('Compartilhar todas')),
      if(displayed.grants.values.any((g)=>g.localAllowed))
        TextButton(onPressed:busy?null:()=>chooseAll(displayed,false),child:const Text('Deixar tudo privado')),
      for (final category in SharedCategory.values)
        if (displayed.grants[category] case final SharedGrant grant)
          SwitchListTile(
            contentPadding:EdgeInsets.zero,
            value:grant.localAllowed,
            onChanged:busy?null:(value)=>choose(displayed,category,value),
            title:Text(sharedCategoryLabels[category]!),
            subtitle:Text(
              grant.mutual
                ? (grant.pending>0?'Autorizado pelos dois · ${grant.pending} pendente(s)':'Autorizado pelos dois')
                : grant.localAllowed?'Aguardando seu par'
                : grant.peerAllowed?'Seu par autorizou; falta você'
                : 'Privado',
            ),
          ),
      if(displayed.grants[SharedCategory.answer]?.mutual==true)
        autoAnswerControl(displayed),
      const SizedBox(height:8),
      const Text('Os registros entram na fila automaticamente. Se o par estiver aberto na mesma rede Wi-Fi, o vínculo conhecido tenta reconectar; um novo QR pode ser necessário após mudança de endereço.'),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final displayed=state;
    final colors=Theme.of(context).colorScheme;
    final active=const {'starting','offering','confirm','waiting','connected'}.contains(displayed?.phase);
    final legacy=displayed!=null&&displayed.pairingPhase=='NONE'&&displayed.scope!=null&&!displayed.ready;
    return PopScope(
      canPop:!busy,
      child:Scaffold(
        appBar:AppBar(title:const Text('Conectar meu par',maxLines:1,overflow:TextOverflow.ellipsis)),
        body:SafeArea(child:Center(child:ConstrainedBox(
          constraints:const BoxConstraints(maxWidth:540),
          child:ListView(
            padding:EdgeInsets.fromLTRB(20,12,20,20+MediaQuery.viewInsetsOf(context).bottom),
            children:[
              const Text('Abram e desbloqueiem os dois aparelhos na mesma rede Wi-Fi. A conexão é local e cifrada; não há servidor.'),
              if(displayed!=null&&displayed.message.isNotEmpty) Padding(
                padding:const EdgeInsets.only(top:12),
                child:Semantics(liveRegion:true,child:Text(displayed.message))),
              if(error!=null) Padding(padding:const EdgeInsets.only(top:12),
                child:Semantics(liveRegion:true,child:Text(error!,style:TextStyle(color:colors.error)))),
              if(busy||displayed==null||displayed.phase=='starting') const Padding(
                padding:EdgeInsets.symmetric(vertical:12),child:LinearProgressIndicator()),
              if(displayed!=null&&legacy) ...[
                const SizedBox(height:12),
                const Text('Este aparelho tem um vínculo antigo. Nenhuma migração é feita automaticamente.'),
                OutlinedButton(onPressed:busy?null:()=>forgetLegacy(displayed),child:const Text('Trocar vínculo antigo')),
              ] else if(displayed!=null) ...[
                if(displayed.phase=='offering'&&displayed.matrix.isNotEmpty) ...[
                  const SizedBox(height:16),
                  Text('Mostre este QR',style:Theme.of(context).textTheme.titleLarge,textAlign:TextAlign.center),
                  LayoutBuilder(builder:(context,constraints){
                    final size=math.min(228.0,constraints.maxWidth);
                    return Center(child:SizedBox(width:size,height:size,
                      child:Semantics(label:'QR de conexão válido por dois minutos',image:true,
                        child:CustomPaint(painter:LanQrPainter(displayed.matrix)))));
                  }),
                  TextButton.icon(onPressed:busy?null:() async {
                    await Clipboard.setData(ClipboardData(text:displayed.qr));
                    if(context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Código copiado.')));
                  },icon:const Icon(Icons.copy),label:const Text('Copiar código de conexão')),
                ] else if(displayed.phase=='confirm'||displayed.phase=='waiting') ...[
                  const SizedBox(height:12),
                  Text('Os códigos são iguais?',style:Theme.of(context).textTheme.titleLarge),
                  SelectableText(displayed.code,textAlign:TextAlign.center,
                    style:const TextStyle(fontSize:27,fontWeight:FontWeight.bold)),
                  const Text('Compare com o outro aparelho. Se não forem iguais, cancele nos dois.'),
                  if(displayed.phase=='confirm')
                    FilledButton(onPressed:busy||displayed.displayedProof==null?null:()=>run(
                      ()=>widget.link.confirm(displayed,stillCurrent:()=>current)),
                      child:const Text('Os códigos são iguais')),
                ] else if(!active&&(displayed.pairingPhase=='NONE'||displayed.pairingPhase=='READY'||displayed.pairingPhase=='PENDING')) ...[
                  const SizedBox(height:12),
                  FilledButton.icon(onPressed:busy?null:()=>run(()=>widget.link.invite(stillCurrent:()=>current)),
                    icon:const Icon(Icons.qr_code_2),label:const Text('Mostrar meu QR')),
                  OutlinedButton.icon(onPressed:busy?null:scan,icon:const Icon(Icons.qr_code_scanner),
                    label:const Text('Ler QR do meu par')),
                  TextField(controller:input,maxLength:200,enableSuggestions:false,autocorrect:false,
                    enableIMEPersonalizedLearning:false,
                    decoration:const InputDecoration(labelText:'Ou cole o código de conexão')),
                  OutlinedButton(onPressed:busy?null:()=>run(()=>widget.link.connect(input.text.trim(),stillCurrent:()=>current)),
                    child:const Text('Conectar pelo código')),
                ],
                if(active)
                  OutlinedButton(onPressed:busy?null:()=>run(()=>widget.link.cancel(stillCurrent:()=>current)),
                    child:Text(displayed.phase=='connected'?'Encerrar conexão':'Cancelar conexão')),
                if(displayed.ready) ...[
                  const SizedBox(height:18),
                  grants(displayed),
                  const SizedBox(height:12),
                  SwitchListTile(contentPadding:EdgeInsets.zero,
                    title:const Text('Conexão automática pelo Wi-Fi'),
                    subtitle:Text(displayed.reconnectAvailable
                      ? 'Reconecta ao mesmo aparelho já confirmado. Pode exigir novo QR se a rede ou endereço mudou.'
                      : 'Faça um novo QR uma vez para registrar o endereço local do par.'),
                    value:!displayed.reconnectPaused,
                    onChanged:busy?null:(value)=>run(()=>widget.link.pauseReconnect(displayed,!value,stillCurrent:()=>current)),
                  ),
                ],
                if(displayed.scope!=null&&!legacy)
                  TextButton(onPressed:busy?null:()=>forget(displayed),
                    child:Text('Remover vínculo',style:TextStyle(color:colors.error))),
                if(displayed.pairingPhase=='ORPHAN')
                  const Text('Há um vínculo antigo sem identidade verificável. O aplicativo não apagará esses dados por conta própria.'),
              ],
              const SizedBox(height:16),
              if(widget.onboarding)
                TextButton(onPressed:busy?null:()=>Navigator.pop(context,true),
                  child:Text(displayed?.ready==true?'Continuar':'Conectar depois')),
            ],
          ),
        ))),
      ),
    );
  }
}
