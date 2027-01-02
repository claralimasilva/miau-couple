import 'dart:async';
import 'dart:math' as math;

// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'page_help.dart';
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
    this.initialInvite,
    this.onboarding = false,
    this.currentProfile,
  });

  final SharedLink link;
  final LanLink camera;
  final bool Function() current;
  final LanPanelLaunch? launch;
  final String? initialInvite;
  final bool onboarding;
  // Typed local singleton values only, never a CoupleData/profile object.
  final Map<SharedCategory,SharedPayload> Function()? currentProfile;

  @override
  State<SharedPairPanel> createState() => _SharedPairPanelState();
}

class _SharedPairPanelState extends State<SharedPairPanel> {

  SharedConnection? state;
  SharedAutoAnswerState? autoAnswers;
  SharedProfileSeedState? profileSeed;
  Timer? poll;
  bool busy = false;
  bool reading = false;
  bool connecting = false;
  bool leavingScanner=false;
  String? pairingError;
  final scroll=ScrollController();
  String? error;
  int revision = 0;
  static const background = MethodChannel('br.com.miauapps.miau_couple/background');
  String? transport;
  bool starting = false;
  bool linkCopied = false;
  String? transportError;

  Future<void> changeTransport(SharedConnection displayed, bool active) async {
    final scope=displayed.scope;
    if(scope==null||busy)return;
    String? host;
    if(!active){
      host=await showDialog<String>(context:context,builder:(context)=>AlertDialog(
        scrollable:true,
        title:const Text('Como sincronizar?'),
        content:Text(transport=='localOnly'
          ? 'Gere um novo QR com os dois celulares atualizados e conectados à internet.'
          : 'Pela internet, vocês podem usar redes diferentes. Ativem uma vez em cada celular. O Supabase guarda mensagens cifradas até a entrega ou por até 48 horas. Só os aparelhos podem ler o conteúdo.'),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Cancelar')),
          if(displayed.reconnectAvailable)TextButton(onPressed:()=>Navigator.pop(context,''),child:const Text('Só neste Wi-Fi')),
          if(transport!='localOnly')
            FilledButton(onPressed:()=>Navigator.pop(context,'internet'),child:const Text('Usar internet')),
        ],
      ));
      if(host==null||!current||state?.scope?.epoch!=scope.epoch)return;
    }
    await run(()async{
      setState((){transportError=null;starting=!active;});
      try{
        if(active){
          await background.invokeMethod<String>('stop',scope.fields);
          return;
        }
        final granted=await background.invokeMethod<bool>('permission',scope.fields);
        if(!current)return;
        if(granted!=true){
          setState(()=>transportError='Sem permissão, você só verá novidades ao abrir o app.');
        }
        await background.invokeMethod<bool>('start',{...scope.fields,'host':host});
      }catch(_){
        if(current)setState(()=>transportError=active?'Confira o estado da sessão e tente parar novamente.':
          'Não foi possível iniciar. Confira o vínculo. Para usar só o Wi-Fi, inicie nos dois aparelhos.');
      }finally{
        if(current)setState(()=>starting=false);
      }
    });
  }

  Widget backgroundControls(SharedConnection displayed){
    final active=transport!='off'&&transport!='import'&&transport!='localOnly';
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text('Sincronização em segundo plano',style:Theme.of(context).textTheme.titleMedium),
      Text(switch(transport){
        'network'=>'Não foi possível receber agora. O aplicativo tentará novamente.',
        'storage'=>'O armazenamento seguro da sincronização chegou ao limite. Seus registros estão preservados; não apague nem refaça o vínculo.',
        'internet'=>'Internet ativada.',
        'internetPushReady'=>'Internet ativada. Cadastro de notificações em tempo real confirmado.',
        'internetPushPending'=>'Internet ativada. O cadastro das notificações em tempo real ainda não foi confirmado; os avisos podem atrasar.',
        'internetPushRepair'=>'Internet ativada, mas este vínculo precisa atualizar o cadastro de notificações. Usem Mostrar QR ou link e Ler QR do meu par, com a versão atual nos dois aparelhos. Não removam o vínculo; os registros serão preservados.',
        'internetNotifDenied'=>'Internet ativada, mas as notificações estão desativadas no Android.',

        'localOnly'=>'Gere um novo QR para ativar a internet.',
        'offline'=>'Sem conexão. A fila está salva e o envio será tentado novamente.',
        'pending'=>'Fila salva no aparelho. O Duo tentará novamente ao abrir o aplicativo.',
        'import'||'onImport'=>'Há dados aguardando importação. Confira as permissões do casal e desbloqueie novamente.',
        'on'=>'Sessão ativa. Abra e desbloqueie o aplicativo para ler as novidades.',
        _=>'Sincronização desativada.',
      }),
      if(transport=='internetNotifDenied')
        OutlinedButton(
          onPressed:busy?null:()=>run(()async{
            final scope=displayed.scope;
            if(scope==null)return;
            await background.invokeMethod<bool>('notificationSettings',scope.fields);
          }),
          child:const Text('Ajustes de notificações'),
        ),
      if(transportError!=null)Text(transportError!,style:TextStyle(color:Theme.of(context).colorScheme.onSurface)),
      if(starting)const LinearProgressIndicator(),
      const SizedBox(height:12),
      OutlinedButton.icon(onPressed:busy?null:()=>changeTransport(displayed,active),
        icon:Icon(active?Icons.stop_circle_outlined:Icons.sync),
        label:Text(starting?'Iniciando…':active?'Parar sincronização':'Ativar sincronização')),
    ]);
  }

  bool get current => mounted && widget.current();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!current) return;
      await refresh();
      if (!current || state == null || state!.ready ||
          state!.pairingPhase != 'NONE' || state!.scope != null) return;
      final incoming = widget.initialInvite;
      if (incoming != null && incoming.isNotEmpty) {
        final normalized = normalizeInviteInput(incoming);
        if (normalized != null) {
          await connectInvite(normalized);
        } else if (current) {
          setState(() => pairingError = 'Link de convite inválido. Peça um novo link ao seu par.');
        }
        return;
      }
      if (widget.launch == LanPanelLaunch.invite) {
        await run(() => widget.link.invite(stillCurrent: () => current));
      } else if (widget.launch == LanPanelLaunch.scan) {
        await scan();
      } else if (widget.launch == LanPanelLaunch.paste) {
        await pasteLink();
      }
    });
    poll = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!busy) unawaited(refresh());
    });
  }

  @override
  void dispose() {
    poll?.cancel();
    scroll.dispose();

    super.dispose();
  }

  Future<void> refresh({bool afterAction = false}) async {
    if (!current || reading || (busy&&!afterAction)) return;
    reading = true;
    final token = revision;
    try {
      final next = await widget.link.connection();
      SharedAutoAnswerState? choice;
      SharedProfileSeedState? seedState;
      final scope=next.scope;
      String? session;
      if(next.ready&&scope!=null&&!next.reconnectPaused){
        try{session=await background.invokeMethod<String>('status',scope.fields);}
        catch(_){session=null;}
      }
      if(next.ready&&scope!=null&&widget.currentProfile!=null&&
          const [SharedCategory.name,SharedCategory.dates].any((c)=>next.grants[c]?.mutual==true)) {
        try {seedState=await widget.link.profileSeedStatus(scope);}
        catch (_) {seedState=null;}
      }
      if(next.ready&&scope!=null&&next.grants[SharedCategory.answer]?.mutual==true) {
        try {
          final value=await widget.link.autoAnswerState(scope);
          if(value.matches(next))choice=value;
        } catch (_) { choice=null; }
      }
      if (current && token == revision) setState(() {
        state=next;transport=session;autoAnswers=choice;profileSeed=seedState;
        if(connecting){
          if(next.phase=='confirm'||next.phase=='waiting'||next.phase=='connected'){
            connecting=false;
          }else if(!busy&&(next.phase=='error'||next.phase=='offline')){
            connecting=false;
            pairingError=next.message.isEmpty
              ?'A conexão foi interrompida. Mantenham os dois celulares desbloqueados e gerem um novo QR.'
              :next.message;
          }
        }
      });
    } catch (_) {
      if (current && token == revision) {
        setState(() {
          state = null;
          autoAnswers=null;
          profileSeed=null;
          if(connecting){
            connecting=false;
            pairingError='Não foi possível acompanhar a conexão. Confira se os dois celulares estão desbloqueados.';
          }else{
            error = 'Conexão indisponível. Confira se o cofre está aberto.';
          }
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

  Future<void> connectInvite(String value) async {
    if(!current||busy||connecting)return;
    final token=++revision;
    FocusManager.instance.primaryFocus?.unfocus();
    if(scroll.hasClients)scroll.jumpTo(0);
    setState((){
      busy=true;
      connecting=true;
      pairingError=null;
      error=null;
    });
    try{
      await widget.link.connect(value.trim(),stillCurrent:()=>current&&revision==token);
    }catch(failure){
      if(current&&token==revision)setState((){
        connecting=false;
        pairingError=failure is PlatformException&&failure.code=='INVITE'&&failure.message!=null
          ?failure.message:'Não foi possível iniciar a conexão. Gere outro QR e confira o vínculo nos dois celulares.';
      });
    }finally{
      if(current&&token==revision){
        setState(()=>busy=false);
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
        if (current) setState(() => error = 'A câmera está indisponível. Confira a permissão no Android.');
        return;
      }
      if (!mounted||!current) return;
      final route=MaterialPageRoute<String>(
        builder: (_) => ScanLanQr(link: widget.camera, prefix: 'miau-duo-v1:'),
      );
      scanned = await Navigator.of(context).push<String>(route);
      if(scanned!=null&&current){
        setState((){pairingError=null;error=null;leavingScanner=true;});
        // Let the platform camera view detach before opening the Wi-Fi session.
        await route.completed;
      }
    } catch (_) {
      if (current) setState(() => error = 'Não foi possível ler o QR. Confira a permissão no Android.');
    } finally {
      if (current) setState(() {busy=false;leavingScanner=false;});
    }
    if (scanned != null && current) {
      await connectInvite(scanned);
    }
  }

  Future<void> copyInviteLink(String inviteLink) async {
    await Clipboard.setData(ClipboardData(text: inviteLink));
    if (!current) return;
    setState(() => linkCopied = true);
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Link copiado! Envie para seu par em até 2 minutos.'),
        ),
      );
  }

  Future<void> shareLink(String inviteLink) async {
    final shared = await widget.link.shareInviteLink(inviteLink);
    if (!shared && current) {
      await copyInviteLink(inviteLink);
    }
  }

  Future<void> pasteLink() async {
    if (!current || busy || connecting) return;
    final invited = await showDialog<String>(
      context: context,
      builder: (_) => const _PasteInviteDialog(),
    );
    if (invited != null && current) {
      await connectInvite(invited);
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
              ? 'Autorize esta categoria nos dois aparelhos. Em seguida, autorize uma única vez a revelação automática. A revelação automática aguarda os dois responderem à mesma pergunta, salvo autorizações individuais anteriores, válidas até revogar Respostas. Nada do histórico será enviado automaticamente.'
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
    if(category==SharedCategory.answer&&allowed&&displayed.grants[category]?.localAllowed!=true) {
      await offerAnswerPreferenceAfterGrant(displayed);
    }
  }

  /// Only triggered by this person's deliberate, newly authorized grant.
  /// If the other has not granted yet, the adjacent control remains visible
  /// as waiting. A later poll never silently opts the person in.
  Future<void> offerAnswerPreferenceAfterGrant(SharedConnection before) async {
    final next=state,scope=before.scope,choice=autoAnswers;
    if(!current||busy||scope==null||next==null||next.scope?.same(scope)!=true||
        next.grants[SharedCategory.answer]?.mutual!=true||choice==null||
        !choice.matches(next)||choice.allowed)return;
    await chooseAutoReplies(next,choice,true);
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
          ?'Os dois precisam autorizar. Novos registros e alterações de itens já compartilhados entram na fila automaticamente. Nenhum histórico privado é enviado. Para respostas, confirme também a revelação automática uma única vez; a revelação aguarda ambos responderem à mesma pergunta, salvo autorizações individuais anteriores, válidas até revogar Respostas.'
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
    if(allowed&&displayed.grants[SharedCategory.answer]?.localAllowed!=true) {
      await offerAnswerPreferenceAfterGrant(displayed);
    }
  }

  Future<void> chooseAutoReplies(SharedConnection displayed,SharedAutoAnswerState choice,bool enabled) async {
    if(!current||busy||!choice.matches(displayed))return;
    final yes=await showDialog<bool>(context:context,builder:(context)=>AlertDialog(
      scrollable:true,
      title:Text(enabled?'Revelar novas respostas quando os dois responderem?':'Pausar revelação automática?'),
      content:Text(enabled
        ?'Ao salvar uma nova resposta, ela fica cifrada no seu aparelho. A revelação automática acontece quando os dois responderem à versão exata da pergunta. Se seu par já autorizou individualmente esta pergunta, essa autorização continua valendo até revogar Respostas. Rascunhos e respostas antigas não são enviados automaticamente.'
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

  String profileSeedTitle(Iterable<SharedCategory> categories) {
    final hasName=categories.contains(SharedCategory.name),hasDates=categories.contains(SharedCategory.dates);
    return hasName&&hasDates?'Compartilhar nome e datas atuais':
        hasName?'Compartilhar nome atual':'Compartilhar datas atuais';
  }
  String profileSeedDetail(SharedPayload value,BuildContext context) {
    if(value is SharedNamePayload)return value.displayName;
    if(value is SharedDatesPayload) {
      final locale=MaterialLocalizations.of(context);
      final mode=switch(value.mode){'marriage'=>'Casamento','dating'=>'Namoro',_=>'Juntos'};
      final start=locale.formatCompactDate(DateTime.parse(value.start));
      final wedding=value.wedding.isEmpty?'': '\nCasamento: ${locale.formatCompactDate(DateTime.parse(value.wedding))}';
      return '$mode · juntos desde $start$wedding';
    }
    return '';
  }
  bool sameProfileValue(SharedPayload displayed,SharedPayload? latest) =>
      latest!=null&&latest.category==displayed.category&&latest.fields.length==displayed.fields.length&&
      displayed.fields.entries.every((entry)=>latest.fields[entry.key]==entry.value);

  Future<void> chooseProfileSeed(SharedConnection displayed,Map<SharedCategory,SharedPayload> available) async {
    if(!current||busy||available.isEmpty)return;
    final selected=available.keys.toSet();
    final yes=await showDialog<bool>(context:context,builder:(context)=>StatefulBuilder(
      builder:(context,dialogSet)=>AlertDialog(
        scrollable:true,title:Text(profileSeedTitle(available.keys)),
        content:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[
          const Text('Escolha o que enviar agora. Seu par já autorizou essas categorias. Apenas os valores atuais escolhidos serão enviados; suas próximas alterações serão sincronizadas automaticamente. Dados pessoais opcionais e registros anteriores continuam privados.'),
          for(final e in available.entries)
            CheckboxListTile(contentPadding:EdgeInsets.zero,value:selected.contains(e.key),
              onChanged:(value)=>dialogSet((){if(value==true)selected.add(e.key);else selected.remove(e.key);}),
              title:Text(sharedCategoryLabels[e.key]!),
              subtitle:Text(profileSeedDetail(e.value,context))),
        ]),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancelar')),
          FilledButton(onPressed:selected.isEmpty?null:()=>Navigator.pop(context,true),child:const Text('Compartilhar escolhidos')),
        ],
      ),
    ));
    if(yes!=true||!current||selected.isEmpty)return;
    final latest=widget.currentProfile?.call()??const <SharedCategory,SharedPayload>{};
    if(selected.any((c)=>!sameProfileValue(available[c]!,latest[c]))) {
      if(current)setState(()=>error='O nome ou as datas mudaram. Confira os valores e confirme novamente.');
      return;
    }
    await run(()=>widget.link.seedCurrentProfile(displayed,{for(final c in selected)c:available[c]!},
        stillCurrent:()=>current));
  }
  Widget profileSeedControl(SharedConnection displayed) {
    final values=widget.currentProfile?.call()??const <SharedCategory,SharedPayload>{};
    final eligible={
      for(final e in values.entries)
        if(const {SharedCategory.name,SharedCategory.dates}.contains(e.key)&&e.value.category==e.key&&
            displayed.grants[e.key]?.mutual==true)e.key:e.value,
    };
    if(eligible.isEmpty)return const SizedBox.shrink();
    final status=profileSeed;
    if(status==null||eligible.keys.any((c)=>status.seeded(displayed,c)==null))
      return const Padding(padding:EdgeInsets.symmetric(vertical:6),child:Text('Atualizando o compartilhamento de nome e datas…'));
    final available={for(final e in eligible.entries)if(status.seeded(displayed,e.key)==false)e.key:e.value};
    if(available.isEmpty)return Padding(padding:const EdgeInsets.symmetric(vertical:6),child:Text(
        eligible.length==2?'Nome e datas atuais já compartilhados.':
          eligible.containsKey(SharedCategory.name)?'Nome atual já compartilhado.':'Datas atuais já compartilhadas.'));
    return FilledButton.tonalIcon(onPressed:busy?null:()=>chooseProfileSeed(displayed,available),
      icon:const Icon(Icons.person_outline),label:Text(profileSeedTitle(available.keys)));
  }

  Widget autoAnswerControl(SharedConnection displayed) {
    final choice=autoAnswers;
    if(choice==null||!choice.matches(displayed))
      return const Padding(padding:EdgeInsets.only(top:8),child:Text('Atualizando a preferência de respostas…'));
    return SwitchListTile(contentPadding:EdgeInsets.zero,value:choice.allowed,
      onChanged:busy?null:(value)=>chooseAutoReplies(displayed,choice,value),
      title:const Text('Revelar novas respostas quando os dois responderem'),
      subtitle:Text(choice.allowed
        ?choice.waiting>0?'${choice.waiting} resposta(s) aguardando seu par':'Respostas novas, quando os dois responderem ou houver autorização individual anterior'
        :'Ative para respostas novas. Autorizações individuais anteriores continuam válidas'));
  }

  Widget grants(SharedConnection displayed) => Column(
    crossAxisAlignment:CrossAxisAlignment.stretch,
    children:[
      Text('O que compartilhar',style:Theme.of(context).textTheme.titleLarge),
      const SizedBox(height:6),
      const Text('No primeiro vínculo, todas as categorias começam ativas. Desative o que quiser manter privado. Só o que os dois autorizarem será compartilhado.'),
      const SizedBox(height:12),
      if(displayed.grants.values.any((g)=>!g.localAllowed))
        FilledButton.tonalIcon(onPressed:busy?null:()=>chooseAll(displayed,true),
          icon:const Icon(Icons.checklist),label:const Text('Compartilhar todas')),
      const SizedBox(height:10),
      if(displayed.grants.values.any((g)=>g.localAllowed))
        TextButton(onPressed:busy?null:()=>chooseAll(displayed,false),child:const Text('Deixar tudo privado')),
      profileSeedControl(displayed),
      for (final category in SharedCategory.values)
        if (displayed.grants[category] case final SharedGrant grant) ...[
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
          if(category==SharedCategory.answer&&grant.localAllowed)
            Padding(padding:const EdgeInsets.only(left:12,bottom:8),child:grant.mutual
              ?autoAnswerControl(displayed)
              :const Text('Depois que seu par autorizar Respostas, habilite aqui a revelação automática uma única vez.')),
        ],
      const SizedBox(height:8),
      const Text('Os registros autorizados entram na fila. Desbloqueie o aplicativo para abrir as novidades recebidas.'),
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
        appBar:AppBar(title:const Text('Conectar meu par',maxLines:1,overflow:TextOverflow.ellipsis),
          actions:const [PageHelp('Conexão e privacidade',[
            'Um celular mostra o QR e o outro faz a leitura. Cada um pode usar Wi-Fi ou dados móveis. Confirmem se os códigos forem iguais.',
            'O primeiro vínculo ativa a sincronização pela internet. Para retomá-la depois de uma pausa, toque em Ativar sincronização.',
            'Com o app fechado, o Android agenda as verificações. Abra o app para conferir antes.',
            'Use Parar sincronização para interromper o envio em segundo plano. Em O que compartilhar, revise cada categoria.',
          ])]),
        body:SafeArea(child:Center(child:ConstrainedBox(
          constraints:const BoxConstraints(maxWidth:540),
          child:ListView(
            controller:scroll,
            padding:EdgeInsets.fromLTRB(20,12,20,20+MediaQuery.viewInsetsOf(context).bottom),
            children:[
              if(pairingError!=null)...[
                Text('Não foi possível conectar',style:Theme.of(context).textTheme.titleLarge),
                const SizedBox(height:12),
                Semantics(liveRegion:true,child:Text(pairingError!)),
                if(error!=null)Text(error!),
                const SizedBox(height:20),
                FilledButton.icon(onPressed:busy?null:scan,icon:const Icon(Icons.qr_code_scanner),label:const Text('Ler novo QR')),
                const SizedBox(height:12),
                OutlinedButton.icon(onPressed:busy?null:pasteLink,icon:const Icon(Icons.link),label:const Text('Colar novo link')),
                const SizedBox(height:12),
                OutlinedButton(onPressed:busy?null:()=>setState(()=>pairingError=null),child:const Text('Outras opções')),
              ]else if(connecting||leavingScanner)...[
                const SizedBox(height:24),
                Text('Conectando ao outro celular',style:Theme.of(context).textTheme.titleLarge),
                const SizedBox(height:16),
                const LinearProgressIndicator(),
                const SizedBox(height:16),
                Semantics(liveRegion:true,child:Text(displayed!=null&&displayed.phase=='starting'&&displayed.message.isNotEmpty
                  ?displayed.message:'Convite lido. Mantenham o app aberto nos dois celulares.')),
                const SizedBox(height:16),
                OutlinedButton(onPressed:busy?null:(){
                  setState(()=>connecting=false);
                  run(()=>widget.link.cancel(stillCurrent:()=>current));
                },child:const Text('Cancelar conexão')),
              ]else ...[
              if(displayed?.ready!=true)const Text('Cada celular pode usar seu próprio Wi-Fi ou dados móveis.'),
              if(displayed!=null&&displayed.message.isNotEmpty) Padding(
                padding:const EdgeInsets.only(top:12),
                child:Semantics(liveRegion:true,child:Text(displayed.message))),
              if(error!=null) Padding(padding:const EdgeInsets.only(top:12),
                child:Semantics(liveRegion:true,child:Text(error!,style:TextStyle(color:colors.error)))),
              if(widget.onboarding&&displayed?.ready==true&&!active&&displayed?.phase!='error')...[
                const SizedBox(height:16),
                FilledButton(onPressed:busy?null:()=>Navigator.pop(context,true),child:const Text('Continuar')),
              ],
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
                  if(inviteLinkFromQr(displayed.qr) case final String inviteLink)...[
                    const SizedBox(height:16),
                    Text('Ou envie este link',style:Theme.of(context).textTheme.titleMedium,textAlign:TextAlign.center),
                    const SizedBox(height:4),
                    const Text(
                      'Ideal para casais que moram longe. Válido por 2 minutos.',
                      textAlign:TextAlign.center,
                    ),
                    const SizedBox(height:10),
                    Container(
                      padding:const EdgeInsets.all(12),
                      decoration:BoxDecoration(
                        color:colors.secondaryContainer,
                        border:Border.all(color:colors.outlineVariant),
                        borderRadius:BorderRadius.circular(14),
                      ),
                      child:SelectableText(
                        inviteLink,
                        key:const ValueKey('shared-invite-link'),
                        textAlign:TextAlign.center,
                        style:TextStyle(fontSize:12,color:colors.onSecondaryContainer),
                      ),
                    ),
                    const SizedBox(height:10),
                    Wrap(
                      alignment:WrapAlignment.center,
                      spacing:10,
                      runSpacing:10,
                      children:[
                        FilledButton.tonalIcon(
                          onPressed:busy?null:()=>copyInviteLink(inviteLink),
                          icon:Icon(linkCopied?Icons.check:Icons.copy),
                          label:Text(linkCopied?'Link copiado':'Copiar link'),
                        ),
                        OutlinedButton.icon(
                          onPressed:busy?null:()=>shareLink(inviteLink),
                          icon:const Icon(Icons.share),
                          label:const Text('Enviar link'),
                        ),
                      ],
                    ),
                  ],
                ] else if(displayed.phase=='confirm'||displayed.phase=='waiting') ...[
                  const SizedBox(height:12),
                  Text('Os códigos são iguais?',style:Theme.of(context).textTheme.titleLarge),
                  SelectableText(displayed.code,textAlign:TextAlign.center,
                    style:const TextStyle(fontSize:27,fontWeight:FontWeight.bold)),
                  Text(displayed.ready
                    ? 'Compare os códigos do vínculo atual. A confirmação atualiza a conexão e o cadastro de notificações; mantém as permissões, os registros e o histórico já escolhido.'
                    : 'Compare os códigos. Ao confirmar, vocês ativam a sincronização pela internet e compartilham nome, datas e novos registros de todas as categorias, inclusive os íntimos. O servidor guarda mensagens cifradas por até 48 horas. As respostas aparecem quando os dois responderem. O histórico anterior fica privado.'),
                  if(displayed.phase=='confirm')
                    FilledButton(onPressed:busy||displayed.displayedProof==null?null:()=>run(
                      ()=>widget.link.confirm(displayed,stillCurrent:()=>current)),
                      child:const Text('Os códigos são iguais')),
                ] else if(!active&&(displayed.pairingPhase=='NONE'||displayed.pairingPhase=='READY'||displayed.pairingPhase=='PENDING')) ...[
                  const SizedBox(height:12),
                  FilledButton.icon(onPressed:busy?null:()=>run(()=>widget.link.invite(stillCurrent:()=>current)),
                    icon:const Icon(Icons.qr_code_2),label:const Text('Mostrar QR ou link')),
                  const SizedBox(height:12),
                  OutlinedButton.icon(onPressed:busy?null:scan,icon:const Icon(Icons.qr_code_scanner),
                    label:const Text('Ler QR do meu par')),
                  const SizedBox(height:12),
                  OutlinedButton.icon(onPressed:busy?null:pasteLink,icon:const Icon(Icons.link),
                    label:const Text('Entrar com link de convite')),
                ],
                if(active)const SizedBox(height:12),
                if(active)
                  OutlinedButton(onPressed:busy?null:()=>run(()=>widget.link.cancel(stillCurrent:()=>current)),
                    child:Text(displayed.phase=='connected'?'Encerrar conexão':'Cancelar conexão')),
                if(displayed.ready&&!active) ...[
                  const SizedBox(height:18),
                  if(transport!=null&&!displayed.reconnectPaused)backgroundControls(displayed),
                  const SizedBox(height:12),
                  grants(displayed),
                  const SizedBox(height:12),
                  SwitchListTile(contentPadding:EdgeInsets.zero,
                    title:const Text('Conexão automática'),
                    subtitle:Text(displayed.reconnectAvailable
                      ? 'Reconecta pelo Wi-Fi. Se desativar, a sincronização pela internet também será pausada.'
                      : 'Se desativar, a sincronização pela internet será pausada.'),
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
              ],
              const SizedBox(height:16),
              if(widget.onboarding&&!connecting&&!busy&&!active&&displayed?.ready!=true)
                TextButton(onPressed:busy?null:()=>Navigator.pop(context,true),
                  child:const Text('Conectar depois')),
            ],
          ),
        ))),
      ),
    );
  }
}

class _PasteInviteDialog extends StatefulWidget {
  const _PasteInviteDialog();

  @override
  State<_PasteInviteDialog> createState() => _PasteInviteDialogState();
}

class _PasteInviteDialogState extends State<_PasteInviteDialog> {
  final controller = TextEditingController();
  String? dialogError;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Entrar com link'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Cole o link de conexão (ou a mensagem) que seu par enviou. O convite vale por 2 minutos.',
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('shared-invite-link-input'),
          controller: controller,
          maxLines: 3,
          minLines: 1,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            hintText: 'miau-duo://conectar/...',
            errorText: dialogError,
            suffixIcon: IconButton(
              tooltip: 'Colar',
              icon: const Icon(Icons.content_paste),
              onPressed: () async {
                final data = await Clipboard.getData(Clipboard.kTextPlain);
                final text = data?.text;
                if (mounted && text != null && text.isNotEmpty) {
                  setState(() {
                    controller.text = text;
                    dialogError = null;
                  });
                }
              },
            ),
          ),
          onChanged: (_) {
            if (dialogError != null) setState(() => dialogError = null);
          },
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: () {
          final normalized = normalizeInviteInput(controller.text);
          if (normalized == null) {
            setState(
              () => dialogError =
                  'Link inválido. Confira o convite enviado pelo seu par.',
            );
            return;
          }
          Navigator.pop(context, normalized);
        },
        child: const Text('Conectar'),
      ),
    ],
  );
}
