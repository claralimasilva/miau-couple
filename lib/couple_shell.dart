import 'event_schedule.dart';
import 'gift_card.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

// Keep the existing Material UI on the pinned Flutter 3.50.2 SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ListBodyParentData, RenderListBody;
import 'brand.dart';
import 'page_help.dart';
import 'package:flutter/services.dart';

import 'model.dart';
import 'agenda.dart';
import 'civil_date_picker.dart';
import 'lan_link.dart';
import 'lan_panel.dart';
import 'questions.dart';
import 'record_editor.dart';
import 'vault.dart';
import 'welcome.dart';
import 'shared_link.dart';
import 'shared_model.dart';
import 'shared_resource_adapter.dart';
import 'shared_pair_panel.dart';
import 'shared_peer_panel.dart';
import 'app_updater.dart';
import 'mood_picker.dart';

const _catChoices = {
  'rosa-lilas': 'Rosa e lilás',
  'lilas-rosa': 'Lilás e rosa',
  'rosa-rosa': 'Dois rosas',
  'lilas-lilas': 'Dois lilases',
};

class Cats extends StatelessWidget {
  const Cats(this.variant, {super.key, required this.width});
  final String variant;
  final double width;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/cats/$variant.png',
    width: width,
    height: width * .82,
    fit: BoxFit.contain,
    excludeFromSemantics: true,
    cacheWidth: (width * MediaQuery.devicePixelRatioOf(context)).ceil(),
  );
}

// With large text the cards stack. Measure both at the available width
// before assigning equal heights, so neither needs a line limit.
class _StackedMoods extends MultiChildRenderObjectWidget {
  _StackedMoods(Widget first, Widget second) : super(children: [first, second]);

  @override
  _RenderStackedMoods createRenderObject(BuildContext context) =>
      _RenderStackedMoods();
}

class _RenderStackedMoods extends RenderListBody {
  static const gap = 8.0;

  double _height(double width) => math.max(
    firstChild!.getMaxIntrinsicHeight(width),
    lastChild!.getMaxIntrinsicHeight(width),
  );

  @override
  double computeMaxIntrinsicHeight(double width) => 2 * _height(width) + gap;

  @override
  double computeMinIntrinsicHeight(double width) => computeMaxIntrinsicHeight(width);

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    Size(constraints.maxWidth, computeMaxIntrinsicHeight(constraints.maxWidth)),
  );

  @override
  void performLayout() {
    size = computeDryLayout(constraints);
    final height = (size.height - gap) / 2;
    final bounds = BoxConstraints.tightFor(width: size.width, height: height);
    firstChild!.layout(bounds);
    lastChild!.layout(bounds);
    (lastChild!.parentData! as ListBodyParentData).offset = Offset(0, height + gap);
  }
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.color, this.inset = 14});
  final Widget child;
  final Color? color;
  final double inset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: color ?? scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: EdgeInsets.all(inset), child: child),
    );
  }
}

class Section extends StatelessWidget {
  const Section(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 19, bottom: 8),
    child: Semantics(
      header: true,
      child: Text(label, style: Theme.of(context).textTheme.titleLarge),
    ),
  );
}

typedef SaveData =
    Future<bool> Function(void Function(CoupleData), {bool inlineError});

class CoupleShell extends StatefulWidget {
  const CoupleShell({
    super.key,
    required this.data,
    required this.saving,
    required this.save,
    this.saveMood,
    required this.lock,
    required this.vault,
    this.lan,
    this.shared,
    this.initialTab = 0,
    this.onTabChanged,
    required this.notify,
    required this.clock,
  });
  final CoupleData data;
  final bool saving;
  final SaveData save;
  final Future<bool> Function(void Function(CoupleData), String day)? saveMood;
  final Future<void> Function() lock;
  final Vault vault;
  final LanLink? lan;
  final SharedLink? shared;
  final int initialTab;
  final ValueChanged<int>? onTabChanged;
  final void Function(String) notify;
  final DateTime Function() clock;

  @override
  State<CoupleShell> createState() => _CoupleShellState();
}

class _CoupleShellState extends State<CoupleShell> {
  static const _tabs = [
    ('Início', Icons.home_outlined),
    ('Calendário', Icons.calendar_month_outlined),
    ('Perguntas', Icons.forum_outlined),
    ('Memórias', Icons.photo_album_outlined),
    ('Nós', Icons.favorite_border),
  ];
  late int tab = widget.initialTab.clamp(0, _tabs.length - 1);
  String? theme;
  String query = '';
  bool history = false;
  bool showQuestionLibrary = false;
  bool returnHome = false;
  late DateTime selectedDay;
  late DateTime month;
  final lanStatus = ValueNotifier<LanStatus>(emptyLanStatus);
  Timer? lanPoll;
  bool lanBusy = false;
  bool lanPanelOpen = false;
  bool lanReading = false;
  bool hasLanStatus = false;
  int lanRevision = 0;
  bool sharedCapabilityKnown = false;
  bool sharedEnabled = false;
  bool probingShared = false;
  SharedConnection? sharedConnection;
  SharedMoodPayload? peerSharedMood;
  String? peerDisplayName;
  SharedCalendarProjection? peerCalendar;
  DateTime? calendarReadAt;
  final peerResources=<SharedCategory,SharedVisibleProjection>{};
  final peerReadAt=<SharedCategory,DateTime>{};
  SharedAutoAnswerState? autoAnswerChoice;
  List<SharedQuestion> sharedCustomCatalog=const [];
  bool sharedCatalogVerified=false;
  SharedQuestion? resolvedSharedQuestion;
  bool peerMoodConflict = false;
  bool dailyReading=false;
  Question? resolvedSharedDaily;
  String? resolvedDailyDay,dailyAttempt,dailyError,dailyScope;
  int? dailyPeerCount;
  DateTime? dailyRetryAt;
  int? agendaVersion;
  String? agendaEpoch;
  static DateTime? _lastAutoUpdateCheck;
  static RemoteRelease? _cachedUpdate;
  RemoteRelease? availableUpdate = _cachedUpdate;
  bool updateNoticeDismissed = false;

  CoupleData get data => widget.data;
  SharedDatesPayload? peerDates;
  SharedDatesPayload? get inheritedDates => data.start==null&&sharedConnection?.grants[SharedCategory.dates]?.mutual==true?peerDates:null;
  String? get relationshipStart=>data.start??inheritedDates?.start;
  String? get relationshipWedding{
    final remote=inheritedDates?.wedding;
    return data.wedding??(remote==null||remote.isEmpty?null:remote);
  }
  RelationshipMode get relationshipMode=>inheritedDates==null?data.mode:RelationshipMode.values.byName(inheritedDates!.mode);

  DateTime get now => widget.clock();
  ColorScheme get colors => Theme.of(context).colorScheme;

  @override
  void initState() {
    super.initState();
    selectedDay = now;
    month = DateTime(now.year, now.month);
    sharedCapabilityKnown = widget.shared == null;
    if (widget.shared != null) unawaited(probeShared());
    if (widget.lan != null) {
      if (sharedCapabilityKnown) unawaited(refreshLan());
      lanPoll = Timer.periodic(const Duration(seconds: 1), (_) => pollChanges());
    }
    if (widget.vault is AndroidVault) {unawaited(checkForUpdateSilently()); unawaited(screenPreference());}
  }

  static const _screen = MethodChannel('miau_duo/screen');
  bool? allowScreenshots;
  bool changingScreen = false;
  Future<void> screenPreference([bool? enable]) async {
    if (changingScreen) return;
    setState(()=>changingScreen=true);
    try {
      final value=await _screen.invokeMethod<bool>(enable==null?'get':'set',enable);
      if(mounted)setState(()=>allowScreenshots=value);
    } on PlatformException {
      if(mounted && enable!=null)widget.notify('Não foi possível alterar a captura de tela.');
    } on MissingPluginException {
      // Device-only setting.
    } finally {
      if(mounted)setState(()=>changingScreen=false);
    }
  }

  Future<void> checkForUpdateSilently() async {
    final checkedAt = _lastAutoUpdateCheck;
    if (checkedAt != null && now.difference(checkedAt) < const Duration(hours: 6)) {
      return;
    }
    try {
      const client = AppUpdaterClient();
      final info = await client.info();
      final remote = await client.check();
      _lastAutoUpdateCheck = now;
      if (!mounted) return;
      final newer = compareSemver(remote.version, info.versionName) > 0;
      _cachedUpdate = newer ? remote : null;
      setState(() {
        availableUpdate = _cachedUpdate;
        if (newer) updateNoticeDismissed = false;
      });
    } catch (_) {
      // Silent background check: ignore offline or unavailable updater errors.
    }
  }

  @override
  void dispose() {
    agenda.dispose();
    lanPoll?.cancel();
    lanStatus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CoupleShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if(sharedEnabled&&(oldWidget.data.welcomeStep!=data.welcomeStep||oldWidget.data.mode!=data.mode)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {if(mounted)unawaited(refreshDaily());});
    }
  }

  Future<void> probeShared() async {
    final link = widget.shared;
    if (!mounted || link == null || probingShared || sharedCapabilityKnown) return;
    probingShared = true;
    try {
      final features = await link.capabilities();
      if (!mounted) return;
      setState(() {
        sharedCapabilityKnown = true;
        sharedEnabled = features.enabled;
      });
      // Unlock recreates the shell at lastTab without calling go().
      if (sharedEnabled && agendaVisible) unawaited(agenda.load(month));
      await refreshLan();
      if (mounted && sharedEnabled && widget.vault is AndroidVault) {
        if (sharedConnection?.ready==true) unawaited(link.refreshInbox());
        unawaited(checkPendingInvite());
      }
    } catch (_) {
      if (mounted) lanStatus.value = unavailableLanStatus;
    } finally {
      probingShared = false;
    }
  }

  Future<void> checkPendingInvite() async {
    final link = widget.shared;
    if (!sharedCurrent || link == null || widget.vault is! AndroidVault || lanPanelOpen || lanBusy) return;
    try {
      if(await _screen.invokeMethod<bool>('calendar')==true && sharedCurrent){
        go(1);
        return;
      }
    } on PlatformException {return;} on MissingPluginException { /* Older Android bridge. */ }
    final pending = await link.takePendingInvite();
    if (!sharedCurrent || pending == null || pending.isEmpty || lanPanelOpen || lanBusy) return;
    await showSharedPanel(initialInvite: pending);
  }

  bool get sharedCurrent => mounted && sharedEnabled && widget.shared != null;
  bool get localMutationBlocked=>widget.saving||(sharedEnabled&&(lanBusy||lanPanelOpen));

  Set<SharedCategory> get visibleResourceCategories {
    if(lanPanelOpen)return const {};
    if(tab==2)return const {SharedCategory.answer};
    if(tab==3)return const {SharedCategory.memory};
    final kind=openKind;
    if(tab==4&&kind!=null)return {itemCategory(kind),if(showLists)SharedCategory.list};
    return const {};
  }

  List<SharedRecord> visiblePeerRows(SharedCategory category) =>
    peerResources[category]?.visible(sharedConnection)??const [];

  void clearPeerResources() {
    peerResources.clear();
    peerReadAt.clear();
  }


  static const _delivery=MethodChannel('br.com.miauapps.miau_couple/background');
  bool openingNotice=false;
  Future<void> openNotice(SharedConnection state) async {
    final scope=state.scope;
    if(openingNotice||widget.vault is! AndroidVault||scope==null||!state.ready||
        lanPanelOpen||widget.saving||!sharedCurrent||data.welcomeStep!=WelcomeStep.complete||
        ModalRoute.of(context)?.isCurrent!=true)return;
    openingNotice=true;
    try{
      final target=await _delivery.invokeMapMethod<String,String>('notice',scope.fields);
      if(!sharedCurrent||target==null||sharedConnection?.scope?.same(scope)!=true)return;
      if(target.isEmpty){
        widget.notify('Esta atualização não está mais disponível.');
        return;
      }
      final category=SharedCategory.fromWire(target['category']);
      if(!canShare(category))return;
      if(category==SharedCategory.memory){
        go(3);
        await refreshShared();
      }else if(category==SharedCategory.daily){
        go(2);
        unawaited(refreshDaily());
      }else{
        await showPeer(state,category,recordId:target['id']);
      }
    }on PlatformException{
      // A lock or a pairing change may race the notification tap.
    }on MissingPluginException{
      // The ordinary APK has no shared transport.
    }finally{openingNotice=false;}
  }

  Future<void> refreshShared({bool afterAction = false}) async {
    final link = widget.shared;
    if (!sharedCurrent || link==null || (!afterAction&&(lanBusy||lanReading))) return;
    final revision = lanRevision;
    lanReading = true;
    try {
      final next = await link.connection();
      if(!sharedCurrent||revision!=lanRevision)return;
      if(peerCalendar!=null&&!peerCalendar!.matches(next)) {
        setState(()=>peerCalendar=null);
        calendarReadAt=null;
      }
      if(autoAnswerChoice!=null&&!autoAnswerChoice!.matches(next))
        setState(()=>autoAnswerChoice=null);
      final shownCategories=visibleResourceCategories;
      final invalidResources=peerResources.entries.where((e)=>
        !e.value.matches(next)).map((e)=>e.key).toList();
      if(invalidResources.isNotEmpty)setState((){
        for(final c in invalidResources){peerResources.remove(c);peerReadAt.remove(c);}
      });
      peerReadAt.removeWhere((c,_)=>next.grants[c]?.mutual!=true||peerResources[c]==null&&!shownCategories.contains(c));
      final oldNameGrant=sharedConnection?.grants[SharedCategory.name];
      final newNameGrant=next.grants[SharedCategory.name];
      final oldScope=sharedConnection?.scope;
      if(peerDisplayName!=null&&(newNameGrant?.mutual!=true||newNameGrant?.received==0||
          oldNameGrant?.localRevision!=newNameGrant?.localRevision||
          oldNameGrant?.peerRevision!=newNameGrant?.peerRevision||
          oldScope==null||next.scope?.same(oldScope)!=true))setState(()=>peerDisplayName=null);
      String? peerName;
      if(next.ready&&next.grants[SharedCategory.name]?.mutual==true&&
          (next.grants[SharedCategory.name]?.received??0)>0) {
        try {
          final view=await SharedPeerView.load(link,next,SharedCategory.name,
              stillUnlocked:()=>sharedCurrent&&revision==lanRevision);
          final names=view.records.map((row)=>row.payload).whereType<SharedNamePayload>().toList();
          if(names.length==1)peerName=names.single.displayName;
        } catch (_) {peerName=null;}
      }
      SharedDatesPayload? dates;
      final datesGrant=next.grants[SharedCategory.dates];
      if(data.start==null&&next.ready&&datesGrant?.mutual==true&&datesGrant?.received==1){
        try {
          final view=await SharedPeerView.load(link,next,SharedCategory.dates,
            stillUnlocked:()=>sharedCurrent&&revision==lanRevision);
          final value=view.records.single.payload;
          if(value is SharedDatesPayload&&RelationshipMode.values.any((m)=>m.name==value.mode)&&
            validRelationshipDates(value.start,value.wedding.isEmpty?null:value.wedding,now))dates=value;
        }catch(_){dates=null;}
      }
      SharedAutoAnswerState? answerChoice;
      final answerScope=next.scope;
      if(next.ready&&answerScope!=null&&next.grants[SharedCategory.answer]?.mutual==true) {
        try {
          final choice=await link.autoAnswerState(answerScope);
          if(choice.matches(next))answerChoice=choice;
        } catch (_) {answerChoice=null;}
      }
      SharedMoodPayload? mood;
      var conflict=false;
      if (next.ready && next.grants[SharedCategory.mood]?.mutual==true &&
          (next.grants[SharedCategory.mood]?.received??0)>0) {
        try {
          final view=await SharedPeerView.load(link,next,SharedCategory.mood,
            stillUnlocked:()=>sharedCurrent&&revision==lanRevision);
          final values=view.records.map((r)=>r.payload).whereType<SharedMoodPayload>().toList();
          if(values.isNotEmpty) {
            values.sort((a,b)=>b.day.compareTo(a.day));
            final latest=values.where((v)=>v.day==values.first.day).toList();
            conflict=latest.map((v)=>v.mood).toSet().length>1;
            if(!conflict) mood=latest.first;
          }
        } catch (_) { mood=null; }
      }
      List<SharedQuestion> catalog=const [];
      var catalogVerified=next.grants[SharedCategory.question]?.mutual!=true;
      final scope=next.scope;
      if(next.ready&&scope!=null&&next.grants[SharedCategory.question]?.mutual==true) {
        try {
          final rows=await link.questionCatalog(scope);
          if(rows.any((q)=>q.authorScope!=next.own&&q.authorScope!=scope.peer))throw const FormatException('Autor inválido');
          catalog=rows;catalogVerified=true;
        } catch (_) {catalog=const [];catalogVerified=false;}
      }
      if(!sharedCurrent||revision!=lanRevision) return;
      var calendar=peerCalendar;
      if(tab==1&&!lanPanelOpen) {
        final stale=calendar!=null&&!calendar.matches(next);
        if(stale) {
          setState(()=>peerCalendar=null);
          calendar=null;
        }
        final readNow=DateTime.now();
        if(stale||calendarReadAt==null||
            readNow.difference(calendarReadAt!).inMilliseconds>=1000) {
          calendarReadAt=readNow;
          try {
            calendar=await SharedCalendarProjection.load(link,next,
                stillUnlocked:()=>sharedCurrent&&revision==lanRevision&&tab==1&&!lanPanelOpen);
          } catch (_) { calendar=null; }
        }
      }
      if(!sharedCurrent||revision!=lanRevision) return;
      final projections=<SharedCategory,SharedVisibleProjection>{};
      for(final category in shownCategories) {
        if(!sharedCurrent||revision!=lanRevision||!visibleResourceCategories.contains(category))continue;
        final saved=peerResources[category];
        final readNow=DateTime.now(),last=peerReadAt[category];
        if(next.grants[category]?.mutual!=true)continue;
        if(saved!=null&&saved.matches(next)&&last!=null&&readNow.difference(last).inMilliseconds<1000) {
          projections[category]=saved;
          continue;
        }
        // Throttle unsuccessful reads too. A same-count edit is refreshed.
        if(saved==null&&last!=null&&readNow.difference(last).inMilliseconds<1000)continue;
        peerReadAt[category]=readNow;
        try {
          final projection=await SharedVisibleProjection.load(link,next,category,
            stillUnlocked:()=>sharedCurrent&&revision==lanRevision&&visibleResourceCategories.contains(category));
          if(projection!=null&&projection.matches(next))projections[category]=projection;
        } catch (_) { /* unavailable stays hidden until a verified retry */ }
      }
      if(!sharedCurrent||revision!=lanRevision)return;
      final newPartnerNotice=hasNewPartnerNotice(sharedConnection,next)||
          hasChangedPartnerMood(sharedConnection,next,peerSharedMood,mood);
      setState(() {
        peerResources
          ..addEntries(projections.entries.where((e)=>visibleResourceCategories.contains(e.key)));
        sharedConnection=next;peerDates=dates;peerSharedMood=mood;peerMoodConflict=conflict;peerDisplayName=peerName;
        sharedCustomCatalog=catalog;sharedCatalogVerified=catalogVerified;
        autoAnswerChoice=answerChoice;
        peerCalendar=calendar;
      });
      lanStatus.value=(phase:next.phase,message:next.message,qr:'',matrix:'',code:'',
        confirmationToken:'',paired:next.ready,pending:next.grants.values.any((g)=>g.pending>0),
        peerMood:null,receivedAt:0,receivedSequence:0);
      // The notice stays inside the unlocked app. No notification payload
      // or category is exposed on the Android lock screen.
      if(newPartnerNotice&&!lanPanelOpen&&
          WidgetsBinding.instance.lifecycleState==AppLifecycleState.resumed) {
        widget.notify('Seu par enviou uma atualização.');
      }
      unawaited(refreshDaily());
      if(next.ready&&widget.vault is AndroidVault&&
          (agendaEpoch!=next.scope?.epoch||agendaVersion!=stamp||agenda.syncFailed)){
        agendaEpoch=next.scope?.epoch;
        agendaVersion=stamp;
        unawaited(agenda.sync());
      }
      unawaited(openNotice(next));
    } catch (_) {
      if(sharedCurrent&&revision==lanRevision) {
        setState(() {sharedConnection=null;peerDates=null;peerSharedMood=null;peerMoodConflict=false;peerDisplayName=null;sharedCustomCatalog=const [];sharedCatalogVerified=false;peerCalendar=null;calendarReadAt=null;autoAnswerChoice=null;clearPeerResources();});
        lanStatus.value=unavailableLanStatus;
      }
    } finally { if(mounted&&revision==lanRevision) lanReading=false; }
  }

  Future<void> refreshLan({bool afterAction = false}) async {
    if(!sharedCapabilityKnown) return;
    if(sharedEnabled) { await refreshShared(afterAction:afterAction); return; }
    final link = widget.lan;
    if (link == null || !mounted || (!afterAction && (lanBusy || lanReading)))
      return;
    final revision = lanRevision;
    lanReading = true;
    try {
      final next = await link.status();
      if (!mounted || revision != lanRevision) return;
      final previous = lanStatus.value;
      lanStatus.value = next;
      if (hasLanStatus && next.receivedSequence > previous.receivedSequence) {
        widget.notify('Seu par compartilhou um humor.');
      }
      hasLanStatus = true;
    } catch (_) {
      if (mounted && revision == lanRevision) {
        // A suspended/locked native session is never portrayed as connected.
        lanStatus.value = unavailableLanStatus;
        hasLanStatus = false;
      }
    } finally {
      if (mounted && revision == lanRevision) lanReading = false;
    }
  }

  Future<bool> lanAction(String method, [String? value]) async {
    final link = widget.lan;
    if (link == null || lanBusy || !mounted || !sharedCapabilityKnown || sharedEnabled) return false;
    setState(() => lanBusy = true);
    lanRevision++;
    try {
      await link.action(method, value);
      if (!mounted) return false;
      await refreshLan(afterAction: true);
      return mounted;
    } catch (_) {
      if (mounted) await refreshLan(afterAction: true);
      return false;
    } finally {
      if (mounted) setState(() => lanBusy = false);
      lanReading = false;
    }
  }

  Future<void> showSharedPanel({LanPanelLaunch? launch, String? initialInvite}) async {
    final link=widget.shared;
    final camera=widget.lan;
    if(!sharedCurrent||link==null||camera==null||lanBusy||lanPanelOpen) return;
    final startStep=data.welcomeStep;
    final onboarding=startStep!=WelcomeStep.complete;
    ++lanRevision;
    lanReading=false;
    setState((){lanPanelOpen=true;peerCalendar=null;calendarReadAt=null;autoAnswerChoice=null;peerDisplayName=null;});
    try {
      final skip=await Navigator.of(context).push<bool>(MaterialPageRoute(builder:(_)=>SharedPairPanel(
        link:link,camera:camera,current:()=>sharedCurrent&&lanPanelOpen,
        onboarding:onboarding,launch:launch,initialInvite:initialInvite,
        currentProfile:currentProfileSeed,
      )));
      if(!sharedCurrent) return;
      var latest=await link.connection();
      if(!sharedCurrent) return;
      if(!latest.ready && latest.sharedTransport) {
        await link.cancel(stillCurrent:()=>sharedCurrent&&lanPanelOpen);
        if(!sharedCurrent) return;
        latest=await link.connection();
      }
      if(onboarding&&sharedCurrent) {
        if(latest.ready&&(startStep==WelcomeStep.intro||data.welcomeStep==WelcomeStep.intro||
            (data.welcomeStep==WelcomeStep.connect&&data.profile.name.isEmpty))) {
          await widget.save((d)=>d.welcomeStep=WelcomeStep.profile);
        } else if(latest.ready&&skip==true&&data.welcomeStep==WelcomeStep.connect) {
          await widget.save((d)=>d.welcomeStep=WelcomeStep.complete);
        } else if(skip==true&&data.welcomeStep==WelcomeStep.connect) {
          await widget.save((d)=>d.welcomeStep=WelcomeStep.complete);
        }
      }
      if(sharedCurrent) await refreshShared(afterAction:true);
    } catch (_) {
      if(sharedCurrent) widget.notify('Não foi possível atualizar o vínculo. Seus registros pessoais continuam salvos.');
    } finally { if(mounted) setState(()=>lanPanelOpen=false); }
  }

  Future<void> showLanPanel({LanPanelLaunch? launch}) async {
    if(!sharedCapabilityKnown) {await probeShared(); if(!mounted||!sharedCapabilityKnown) return;}
    if(sharedEnabled) {await showSharedPanel(launch:launch);return;}
    final link = widget.lan;
    if (link == null || lanBusy || lanPanelOpen) return;
    final onboarding = data.welcomeStep == WelcomeStep.connect;
    setState(() => lanPanelOpen = true);
    try {
      bool? skipAfterCancel;
      if (onboarding) {
        skipAfterCancel = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (context) => Scaffold(
              body: LanPairPanel(
                link: link,
                status: lanStatus,
                action: lanAction,
                onboarding: true,
                launch: launch,
                onSkip: () => Navigator.pop(context, true),
              ),
            ),
          ),
        );
      } else {
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          isDismissible: false,
          enableDrag: false,
          builder: (_) =>
              LanPairPanel(link: link, status: lanStatus, action: lanAction),
        );
      }
      if (!mounted) return;
      await refreshLan(afterAction: true);
      if (!mounted) return;
      // Closing an unfinished invitation revokes it. Retain only a connection
      // that the native bridge actually reports as mutually confirmed.
      final connected = lanStatus.value.phase == 'connected';
      final canceled = connected ? false : await lanAction('cancel');
      if (mounted && skipAfterCancel == true && !connected) {
        if (canceled && data.welcomeStep == WelcomeStep.connect) {
          await widget.save((d) => d.welcomeStep = WelcomeStep.complete);
        } else if (!canceled) {
          widget.notify(
            'Não foi possível encerrar o convite. Tente novamente.',
          );
        }
      }
    } finally {
      if (mounted) setState(() => lanPanelOpen = false);
    }
  }

  Future<void> editLocalProfile() async {
    if (localMutationBlocked) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => EditLocalProfile(
        profile: data.profile,
        save: (profile) async {
          if(sharedEnabled&&profile.name!=data.profile.name) {
            if(profile.name.isEmpty&&data.profile.name.isNotEmpty) {
              return removeLocalItem((d)=>LocalShareSelection.name(d),'Retirar o nome compartilhado?',
                ()=>widget.save((d)=>d.profile=profile,inlineError:true));
            } else if(profile.name.isNotEmpty) {
              if(!await reserveForLocalSave(SharedCategory.name,'display-name'))return false;
            }
          }
          if(!mounted)return false;
          return widget.save((d)=>d.profile=profile,inlineError:true);
        },
      ),
    );
  }

  Widget moodCard(
    String title,
    List<Mood> moods,
    String detail, {
    String note = '',
    List<MoodNeed> needs = const [],
    VoidCallback? action,
    bool local = false,
  }) => Panel(
    color: local ? colors.secondaryContainer : null,
    inset: 0,
    child: InkWell(
      onTap: action,
      child: Container(
        constraints: const BoxConstraints(minHeight: 128),
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            if (moods.length == 1)
              Center(child: moodIcon(moods.first, size: 72))
            else if (moods.isNotEmpty)
              Center(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in moods) moodIcon(m, size: 48),
                  ],
                ),
              )
            else
              const SizedBox(
                height: 72,
                child: Center(child: Icon(Icons.sentiment_satisfied_alt, size: 44)),
              ),
            const SizedBox(height: 6),
            Text(
              moods.isEmpty
                  ? (local ? 'Registrar humor' : 'Sem humor recebido')
                  : moods.map((m) => m.label).join(' · '),
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            if (note.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                note,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
            if (needs.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                local ? 'O que preciso agora:' : 'O que precisa agora:',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final need in needs)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHighest.withAlpha(180),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        need.label,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 4),
            Text(detail, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    ),
  );

  Widget moodActions({
    required String status,
    required String connectionTooltip,
    required IconData connectionIcon,
    required VoidCallback? openConnection,
    required bool showShare,
    VoidCallback? share,
  }) => Row(
    children: [
      Expanded(
        child: Text(status, style: Theme.of(context).textTheme.bodySmall),
      ),
      const SizedBox(width: 8),
      IconButton(
        tooltip: connectionTooltip,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        visualDensity: VisualDensity.standard,
        icon: Icon(connectionIcon),
        onPressed: openConnection,
      ),
      if (showShare) ...[
        const SizedBox(width: 8),
        IconButton(
          tooltip: 'Compartilhar meu humor',
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          visualDensity: VisualDensity.standard,
          icon: const Icon(Icons.send_outlined),
          onPressed: share,
        ),
      ],
    ],
  );

  Widget moodPair(Mood? local) {
    if(sharedEnabled) return sharedMoodPair(local);
    final todayKey = dayKey(now);
    final localMoods = data.moodsFor(todayKey);
    final localDetails = data.moodDetails[todayKey];
    return ValueListenableBuilder<LanStatus>(
    valueListenable: lanStatus,
    builder: (context, status, _) {
      final last = status.receivedAt > 0
          ? DateTime.fromMillisecondsSinceEpoch(status.receivedAt).toLocal()
          : null;
      final locale = MaterialLocalizations.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          responsivePair(
            moodCard(
              'Meu humor',
              localMoods,
              localMoods.isEmpty ? 'Toque para registrar' : 'Toque para alterar',
              note: localDetails?.note ?? '',
              needs: localDetails?.needs ?? const [],
              action: widget.saving ? null : selectMood,
              local: true,
            ),
            moodCard(
              'Meu par',
              status.peerMood == null ? const [] : [status.peerMood!],
              last == null
                  ? (status.phase == 'unavailable'
                        ? 'Conexão indisponível'
                        : status.paired
                        ? 'Aguardando compartilhamento'
                        : 'Conecte seu par')
                  : 'Recebido em ${locale.formatShortDate(last)} às ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(last))}',
              action: widget.lan == null ? null : showLanPanel,
            ),
            matchHeight: true,
          ),
          if (widget.lan != null)
            moodActions(
              status: status.phase == 'connected'
                  ? 'Wi-Fi conectado'
                  : status.paired
                  ? 'Vínculo ativo · Wi-Fi desconectado'
                  : 'Conecte seu par',
              connectionTooltip: status.paired
                  ? 'Conexão com meu par'
                  : 'Vincular meu par',
              connectionIcon: status.phase == 'connected'
                  ? Icons.wifi
                  : Icons.qr_code_2,
              openConnection: lanBusy ? null : showLanPanel,
              showShare: status.paired && local != null,
              share: lanBusy || local == null
                  ? null
                  : () async {
                      final ok = await lanAction('shareMood', local.name);
                      if (mounted)
                        widget.notify(
                          ok
                              ? 'Humor salvo para envio pelo Wi-Fi.'
                              : 'Não foi possível compartilhar. Seu registro local foi preservado.',
                        );
                    },
            ),
          if (status.pending)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'Humor pendente de envio. Abra a conexão Wi-Fi com seu par.',
              ),
            ),
        ],
      );
    },
  );

  }

  bool canShare(SharedCategory category) => sharedCurrent&&
      sharedConnection?.ready==true&&sharedConnection?.grants[category]?.mutual==true;

  SharedCategory itemCategory(ItemKind kind) => switch(kind) {
    ItemKind.memory=>SharedCategory.memory,ItemKind.goal=>SharedCategory.plan,
    ItemKind.list=>SharedCategory.list,ItemKind.gift=>SharedCategory.gift,
  };

  Widget peerButton(SharedCategory category,{String? label,ListCategory? listCategory}) {
    if(!canShare(category)) return const SizedBox.shrink();
    final captured=sharedConnection!;
    final grant=captured.grants[category]!;
    return TextButton.icon(
      onPressed:lanBusy?null:()=>showPeer(captured,category,listCategory:listCategory),
      icon:const Icon(Icons.people_outline),
      label:Text(label??'${sharedCategoryLabels[category]} do meu par (${grant.received})'),
    );
  }

  Future<void> showPeer(SharedConnection captured,SharedCategory category,{ListCategory? listCategory,String? recordId}) async {
    final link=widget.shared;
    final scope=captured.scope;
    if(!canShare(category)||link==null||scope==null)return;
    await Navigator.of(context).push<void>(MaterialPageRoute(builder:(_)=>SharedPeerPanel(
      link:link,scope:scope,category:category,listCategory:listCategory?.name,recordId:recordId,
      current:()=>sharedCurrent&&sharedConnection?.scope?.same(scope)==true&&canShare(category),
    )));
  }

  /// Reserve existing/new source identity before a local edit while a v2
  /// pair is ready. No data is collected or sent. A failed required
  /// reservation keeps the editor/local item unchanged for an explicit retry.
  Future<bool> reserveForLocalSave(SharedCategory category,String source,{SharedQuestion? question}) async {
    if(!sharedEnabled)return true;
    // Reserve and share/retire use a single UI mutation lease. A local
    // editor may not sneak a reservation into an active removal dialog.
    if(lanBusy||lanPanelOpen||widget.saving||!sharedCurrent)return false;
    final link=widget.shared;
    final state=sharedConnection;
    final scope=state?.scope;
    if(link==null||state==null||scope==null||!state.ready||state.grants[category]?.mutual!=true)return true;
    setState(()=>lanBusy=true);
    try {
      bool current()=>sharedCurrent&&lanBusy&&sharedConnection?.scope?.same(scope)==true;
      if(question==null) {
        await link.reserveRecord(scope,category,source,stillCurrent:current);
      } else {
        await link.reserveAnswer(scope,source,question,stillCurrent:current);
      }
      return current();
    } on PlatformException catch (error) {
      if(sharedCurrent)widget.notify(error.code=='SHARED_STORAGE_FULL'
          ? 'O armazenamento seguro da sincronização chegou ao limite. Seus registros foram preservados.'
          : 'Não foi possível preparar o vínculo. Seu registro pessoal não foi alterado.');
      return false;
    } catch (_) {
      if(sharedCurrent)widget.notify('Não foi possível preparar o vínculo. Seu registro pessoal não foi alterado.');
      return false;
    } finally {if(mounted)setState(()=>lanBusy=false);}
  }

  /// Keep the very same UI lease through lookup, user confirmation,
  /// revalidation, native retirement and the local encrypted save.
  /// A failed save after a tombstone preserves personal history, but never
  /// advertises the old peer copy as active again.
  Future<bool> removeLocalItem(LocalShareSelection Function(CoupleData) select,
      String title,Future<bool> Function() saveLocal) async {
    if(!sharedEnabled) {
      if(!await confirm(title)||!mounted)return false;
      return saveLocal();
    }
    final link=widget.shared;
    if(link==null||!sharedCurrent||lanBusy||lanPanelOpen||widget.saving)return false;
    setState(()=>lanBusy=true);
    final revision=++lanRevision;
    lanReading=false;
    try {
      final displayed=select(data);
      bool current() {
        if(!sharedCurrent||!lanBusy||widget.saving||revision!=lanRevision)return false;
        try {return displayed.same(select(data));}
        catch (_) {return false;}
      }
      final plan=await SharedRetirementPlan.prepare(link,displayed,current:current);
      if(!mounted||!current())return false;
      final accepted=await confirm(title);
      if(!accepted||!current())return false;
      await plan.retireAfterConfirmation(current:current);
      if(!current())return false;
      // No release or new dialog between native result and local save.
      return await saveLocal();
    } catch (_) {
      if(sharedCurrent)widget.notify('O vínculo ou registro mudou. Nada foi removido do histórico pessoal; confirme novamente.');
      return false;
    } finally {
      if(mounted){
        setState(()=>lanBusy=false);
        if(sharedCurrent)unawaited(refreshShared(afterAction:true));
      }
    }
  }

  Map<SharedCategory,SharedPayload> currentProfileSeed() {
    final values=<SharedCategory,SharedPayload>{};
    try {values[SharedCategory.name]=LocalShareSelection.name(data).payload;}
    catch (_) {}
    try {values[SharedCategory.dates]=LocalShareSelection.dates(data,now).payload;}
    catch (_) {}
    return Map.unmodifiable(values);
  }

  Widget sharedMoodPair(Mood? local) {
    final state=sharedConnection;
    final received=peerSharedMood;
    final grant=state?.grants[SharedCategory.mood];
    final todayKey = dayKey(now);
    final localMoods = data.moodsFor(todayKey);
    final localDetails = data.moodDetails[todayKey];
    final peerMoods = received == null
        ? const <Mood>[]
        : [for (final m in received.allMoods) Mood.values.byName(m.name)];
    final peerNeeds = received == null
        ? const <MoodNeed>[]
        : [
            for (final key in received.needs)
              ...MoodNeed.values.where((n) => n.name == key),
          ];
    final detail=peerMoodConflict?'Há humores diferentes no mesmo dia':received!=null
        ?MaterialLocalizations.of(context).formatCompactDate(DateTime.parse(received.day))
        :state?.ready!=true?'Conecte seu par':grant?.mutual!=true?'Aguardando autorização dos dois':'Sem humor recebido';
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      responsivePair(
        moodCard(
          'Meu humor',
          localMoods,
          localMoods.isEmpty ? 'Toque para registrar' : 'Toque para alterar',
          note: localDetails?.note ?? '',
          needs: localDetails?.needs ?? const [],
          action: localMutationBlocked ? null : selectMood,
          local: true,
        ),
        moodCard(
          peerDisplayName ?? 'Meu par',
          peerMoods,
          peerDisplayName == null ? detail : 'Meu par • $detail',
          note: received?.note ?? '',
          needs: peerNeeds,
          action: showLanPanel,
        ),
        matchHeight: true,
      ),
      moodActions(
        status: state?.ready != true
            ? 'Conecte seu par'
            : grant?.mutual != true
            ? 'Humor: autorização dos dois pendente'
            : state?.phase == 'connected'
            ? 'Humor autorizado · Wi-Fi conectado'
            : state?.reconnectAvailable==true?'Humor autorizado · Wi-Fi desconectado':'Humor compartilhado com seu par',
        connectionTooltip: state?.ready == true
            ? 'Conexão e privacidade'
            : 'Vincular meu par',
        connectionIcon: state?.ready == true
            ? Icons.shield_outlined
            : Icons.qr_code_2,
        openConnection: lanBusy ? null : showLanPanel,
        showShare: false,
      ),
      if((grant?.pending??0)>0) Text('${grant!.pending} humor(es) aguardando confirmação do outro celular.'),
    ]);
  }

  void warmTab(){
    if(sharedCurrent) WidgetsBinding.instance.addPostFrameCallback((_){
      if(sharedCurrent && (tab==1&&calendarReadAt==null || visibleResourceCategories.any((c)=>!peerReadAt.containsKey(c))))unawaited(refreshShared());
    });
  }

  int? stamp;
  int quiet=0;
  int probeRetryTick=0;
  bool checking=false;
  Future<void> pollChanges() async {
    if(lanPanelOpen&&sharedEnabled)return;
    if(!sharedCapabilityKnown&&widget.shared!=null&&!probingShared){
      if(++probeRetryTick>=5){
        probeRetryTick=0;
        unawaited(probeShared());
      }
      return;
    }
    if(!Platform.isAndroid||widget.vault is! AndroidVault){await refreshLan();return;}
    if(!sharedCurrent||sharedConnection?.ready!=true){
      if(sharedCurrent&&!lanPanelOpen&&!lanBusy){
        try{
          final version=await widget.shared!.changeVersion();
          if(version!=stamp){
            stamp=version;
            unawaited(checkPendingInvite());
            if(lanPanelOpen)return;
          }
        }on MissingPluginException { /* Legacy transport */ }
        on PlatformException {stamp=null;}
      }
      await refreshLan();
      return;
    }
    if(checking||lanBusy||lanReading)return;
    checking=true;
    try{
      final version=await widget.shared!.changeVersion();
      if(!sharedCurrent)return;
      if(version!=null&&stamp==version&&++quiet<30){
        if(tab!=1||calendarReadAt!=null&&peerCalendar!=null){
          if(!visibleResourceCategories.any((c)=>sharedConnection?.grants[c]?.mutual==true&&peerResources[c]==null))return;
        }
      }
      if(version!=stamp){
        peerReadAt.clear();
        calendarReadAt=null;
        unawaited(checkPendingInvite());
      }
      quiet=0;
      stamp=version;
    }on MissingPluginException { /* Legacy transport */ }
    on PlatformException {stamp=null;}
    finally{checking=false;}
    if(mounted&&!lanPanelOpen)await refreshLan();
  }

  void go(int value) => setState(() {
    if((value==1||value==4)&&sharedEnabled)unawaited(agenda.load(month));
    if((value==0||value==1||value==2)&&sharedCurrent&&widget.vault is AndroidVault&&sharedConnection?.ready==true){
      unawaited(widget.shared!.refreshInbox());
    }
    warmTab();
    tab = value;
    widget.onTabChanged?.call(value);
    if (value == 4) {
      openKind = null;
      returnHome = false;
    }
  });

  Widget pageHelp(){
    final (title,steps)=switch(tab){
      0=>('Início',['Toque no seu humor para registrar como está hoje. Você pode mudar a escolha durante o dia.',
      'Use os atalhos para responder à pergunta do dia ou abrir seus planos.',
      'Em Nós, confira as datas do relacionamento e conecte o celular do seu par.']),
      1=>('Calendário',['Use as setas para mudar de mês ou toque em Escolher data. O coração grande marca cada mês até o primeiro aniversário e depois cada ano.',
      'Registrar dia marca um dia de intimidade. Para criar um compromisso, use Adicionar evento.',
      if(sharedEnabled)'Em Nós → Agenda Google, escolha uma agenda deste celular. Os compromissos entram automaticamente na lista do mês. Escolha se quer enviar eventos do Google ao seu par ou salvar os do casal no Google.']),
      2=>('Perguntas',['Escolha uma opção ou escreva sua resposta. Depois, salve.',
      'Em 100 perguntas, busque por tema. Para escrever a sua, toque em Criar pergunta. Veja as respostas em Meu histórico.',
      if(sharedEnabled)'Quando a revelação automática está ativa para os dois, a resposta do seu par aparece depois que vocês respondem à mesma pergunta.']),
      3=>('Memórias',['Toque em Adicionar memória, dê um título e escolha a data. Inclua os detalhes que quiser lembrar.',
      'Abra as opções da sua memória para editar ou remover. As lembranças recebidas ficam identificadas com “Do meu par”.']),
      _ when openKind==ItemKind.gift=>('Presentes desejados',['Adicione o que gostaria de ganhar. Cole o link do produto, serviço ou site e use os detalhes para indicar cor ou tamanho.', 'Toque na prévia para abrir o site. Marque o círculo à direita quando receber o presente. Toque de novo para desfazer.']),
      _ when openKind!=null=>('Planos e listas',['Adicione um plano com data para ver a contagem em Nós.', 'Escolha uma categoria para adicionar itens à lista e marque o que já fizeram.']),
      _=>('Nós',['Escolha o tipo de relacionamento e informe as datas para ver as comemorações no calendário.',relationshipMode.description,
      'Em Planos e listas, organize o que querem fazer. Em Presentes desejados, anote ideias de presentes.',
      if(sharedEnabled)'Abra Agenda Google para escolher a agenda deste celular e ajustar a sincronização em cada direção.',
      if(sharedEnabled)'Em Conexão e privacidade, um celular mostra o QR e o outro faz a leitura pela internet. Comparem o código antes de confirmar. Ali vocês podem revisar o compartilhamento e parar a sincronização.']),
    };
    return PageHelp(title,steps);
  }

  Widget page(List<Widget> children) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 540),
      child: ListView(
        key: PageStorageKey((tab, tab == 4 ? openKind : null)),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
        children: children,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (data.welcomeStep != WelcomeStep.complete) {
      return WelcomeFlow(
        data: data,
        saving: widget.saving,
        save: widget.save,
        clock: widget.clock,
        lock: widget.lock,
        lanAvailable: widget.lan != null && sharedCapabilityKnown,
        sharedMode: sharedEnabled,
        lanBusy: lanBusy || lanPanelOpen,
        lanStatus: lanStatus,
        openLan: (launch) => showLanPanel(launch: launch),
      );
    }
    final large = MediaQuery.textScalerOf(context).scale(14) > 20;
    final nested =
        (tab == 4 && openKind != null) || (tab == 2 && showQuestionLibrary);
    return PopScope(
      canPop: !nested,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && nested) {
          if (tab == 4) {
            closeEntries();
          } else {
            setState(() => showQuestionLibrary = false);
          }
        }
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 64,
          centerTitle: false,
          title: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text.rich(
              TextSpan(
                text: 'Miau ',
                children: [
                  TextSpan(
                    text: productName,
                    style: TextStyle(color: colors.primary),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            pageHelp(),
            const SizedBox(width:8),
            IconButton.outlined(
              tooltip: switch (data.themeMode) {
                ThemePreference.light => 'Tema claro (toque para escuro)',
                ThemePreference.dark => 'Tema escuro (toque para automático)',
                ThemePreference.system => 'Tema automático (toque para claro)',
              },
              onPressed: widget.saving
                  ? null
                  : () => widget.save((d) => d.themeMode = d.themeMode.next),
              icon: Icon(switch (data.themeMode) {
                ThemePreference.light => Icons.light_mode_outlined,
                ThemePreference.dark => Icons.dark_mode_outlined,
                ThemePreference.system => Icons.brightness_auto_outlined,
              }),
            ),
            const SizedBox(width:8),
            Tooltip(
              message: 'Bloquear cantinho',
              excludeFromSemantics: true,
              child: IconButton.outlined(
                onPressed: widget.lock,
                icon: const Icon(
                  Icons.lock_outline,
                  semanticLabel: 'Bloquear cantinho',
                ),
              ),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: Column(
            children: [
              if (widget.saving)
                const LinearProgressIndicator(
                  semanticsLabel: 'Salvando no aparelho',
                ),
              if (availableUpdate case final update?
                  when !updateNoticeDismissed)
                Container(
                  width: double.infinity,
                  color: colors.primaryContainer,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.system_update_outlined,
                        color: colors.onPrimaryContainer,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Nova versão disponível (${update.version})',
                          style: TextStyle(
                            color: colors.onPrimaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () =>
                            setState(() => updateNoticeDismissed = true),
                        child: const Text('Depois'),
                      ),
                      const SizedBox(width: 4),
                      FilledButton.tonal(
                        onPressed: () => showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => const AppUpdateSheet(),
                        ),
                        child: const Text('Atualizar'),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: switch (tab) {
                  0 => home(),
                  1 => calendar(),
                  2 => questions(),
                  3 => page([entryGroup(ItemKind.memory)]),
                  _ => relationship(),
                },
              ),
            ],
          ),
        ),
        bottomNavigationBar: Material(
          color: colors.surface,
          child: SafeArea(
            top: false,
            child: Row(
              children: [
                for (final (index, item) in _tabs.indexed)
                  Expanded(
                    child: Semantics(
                      selected: tab == index,
                      button: true,
                      label: item.$1,
                      excludeSemantics: true,
                      onTap: () => go(index),
                      child: Tooltip(
                        message: item.$1,
                        excludeFromSemantics: true,
                        child: InkWell(
                          onTap: () => go(index),
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 62),
                            margin: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 3,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: tab == index
                                  ? colors.primaryContainer
                                  : null,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  item.$2,
                                  size: 22,
                                  color: tab == index
                                      ? colors.primary
                                      : colors.onSurfaceVariant,
                                ),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    item.$1,
                                    style: TextStyle(
                                      color: tab == index
                                          ? colors.primary
                                          : colors.onSurfaceVariant,
                                      fontSize: large ? 13 : 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget responsivePair(
    Widget first,
    Widget second, {
    bool matchHeight = false,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 250 ||
          MediaQuery.textScalerOf(context).scale(14) > 20) {
        if (matchHeight) return _StackedMoods(first, second);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, const SizedBox(height: 8), second],
        );
      }
      final row = Row(
        crossAxisAlignment: matchHeight
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.start,
        children: [
          Expanded(child: first),
          const SizedBox(width: 8),
          Expanded(child: second),
        ],
      );
      return matchHeight ? IntrinsicHeight(child: row) : row;
    },
  );

  bool get wantsSharedDaily => sharedConnection?.ready==true&&
      sharedConnection?.grants[SharedCategory.daily]?.mutual==true;
  Question? get activeDaily {
    if(!sharedEnabled)return data.daily(now);
    if(sharedConnection==null)return null;
    final day=dayKey(now);
    if(wantsSharedDaily) {
      final resolved=resolvedSharedQuestion;
      if(resolved!=null&&resolved.authorScope!='builtin'&&!sharedCustomCatalog.any((q)=>
        q.authorScope==resolved.authorScope&&q.stableId==resolved.stableId&&q.prompt==resolved.prompt))return null;
      return resolvedDailyDay==day&&dailyScope==sharedConnection?.scope?.epoch?resolvedSharedDaily:null;
    }
    return data.soloQuestions[day]?.question;
  }
  String get dailyKey => '${dayKey(now)}:${activeDaily?.id??''}';

  Future<void> refreshDaily({bool explicit=false}) async {
    if(!sharedCurrent||dailyReading||data.welcomeStep!=WelcomeStep.complete||widget.saving)return;
    final state=sharedConnection;
    final link=widget.shared;
    if(state==null||link==null)return;
    final day=dayKey(now);
    final scope=state.scope;
    final grant=state.grants[SharedCategory.daily];
    final mode=relationshipMode;
    final key='$day/${scope?.epoch??'solo'}/${grant?.localRevision??0}/${grant?.peerRevision??0}/${mode.name}';
    if(!explicit&&dailyAttempt==key&&dailyError!=null&&dailyPeerCount==grant?.received&&
        dailyRetryAt?.isAfter(DateTime.now())==true)return;
    dailyRetryAt=DateTime.now().add(const Duration(seconds:5));
    dailyReading=true;
    try {
      if(!wantsSharedDaily) {
        if(data.soloQuestions[day]==null) {
          var chosen=false;
          final ok=await widget.save((d){d.ensureSoloDaily(now);chosen=true;},inlineError:true);
          if(!ok||!chosen)throw StateError('Pergunta não salva');
        }
        if(sharedCurrent&&(resolvedSharedDaily!=null||resolvedDailyDay!=null||dailyScope!=null||dailyError!=null))setState((){resolvedSharedDaily=null;resolvedSharedQuestion=null;resolvedDailyDay=null;dailyScope=null;dailyError=null;});
        return;
      }
      if(scope==null)throw StateError('Vínculo indisponível');
      if(resolvedDailyDay==day&&dailyScope==scope.epoch&&activeDaily!=null&&dailyAttempt==key)return;
      if(!explicit&&!state.dailyCoordinator&&dailyAttempt==key&&dailyPeerCount==grant?.received&&dailyError==null)return;
      bool stillCurrent()=>sharedCurrent&&wantsSharedDaily&&sharedConnection?.scope?.same(scope)==true&&dayKey(now)==day&&relationshipMode==mode;
      // Do not select from an own pending custom question before peer ACK.
      // A divergent catalog/digest stays pending rather than choosing another.
      if(state.grants[SharedCategory.question]?.mutual==true&&!sharedCatalogVerified)return;
      if(state.dailyCoordinator&&(state.grants[SharedCategory.question]?.pending??0)>0) {
        if(stillCurrent())setState(()=>dailyError=null);
        return;
      }
      if(state.dailyCoordinator&&data.start==null&&state.grants[SharedCategory.dates]?.mutual==true&&
          inheritedDates==null)return;
      final pool=sharedDailyQuestions(data,state.own,mode:mode,confirmedCatalog:sharedCustomCatalog);
      SharedDailyPayload? assignment;
      if(state.dailyCoordinator) {
        final verified=await link.dailyPool(scope,pool);
        if(!stillCurrent())return;
        assignment=await link.assignDaily(scope,day,pool,verified,stillCurrent:stillCurrent);
      } else {
        if((grant?.received??0)==0) {
          if(stillCurrent())setState((){resolvedSharedDaily=null;resolvedDailyDay=day;dailyScope=scope.epoch;dailyError=null;dailyAttempt=key;dailyPeerCount=0;});
          return;
        }
        final view=await SharedPeerView.load(link,state,SharedCategory.daily,stillUnlocked:stillCurrent);
        final rows=view.records.map((r)=>r.payload).whereType<SharedDailyPayload>().where((r)=>r.day==day).toList();
        if(rows.length==1)assignment=rows.single;
        if(rows.length>1)throw const FormatException('Atribuição diária ambígua');
      }
      if(!stillCurrent())return;
      SharedQuestion? question;
      if(assignment!=null)question=await resolveSharedDaily(link,scope,assignment,pool,stillCurrent:stillCurrent);
      if(!stillCurrent())return;
      final resolved=question;
      final matches=resolved==null?<Question>[]:resolved.authorScope==scope.peer
        ? [Question(resolved.stableId,'Personalizadas do meu par',resolved.prompt)]
        : [...builtInQuestions,...data.customQuestions].where((q)=>q.id==resolved.stableId&&q.text==resolved.prompt).toList();
      setState(() {
        resolvedSharedQuestion=matches.length==1?resolved:null;
        resolvedSharedDaily=matches.length==1?matches.single:null;
        resolvedDailyDay=day;dailyScope=scope.epoch;dailyAttempt=key;dailyPeerCount=grant?.received;
        dailyError=assignment!=null&&matches.length!=1?'Os catálogos de perguntas não coincidem. A pergunta não foi substituída.':null;
      });
    } catch (_) {
      if(sharedCurrent)setState((){resolvedSharedDaily=null;dailyAttempt=key;dailyError='Não foi possível carregar a pergunta. Tente novamente.';});
    } finally {dailyReading=false;}
  }

  Widget dailyPendingCard()=>Panel(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
    Text(dailyError??(wantsSharedDaily?'Aguardando a pergunta de hoje do meu par.':'Preparando a pergunta local.')),
    TextButton.icon(onPressed:dailyReading?null:()=>refreshDaily(explicit:true),icon:const Icon(Icons.refresh),label:const Text('Atualizar pergunta')),
  ]));

  bool dailyAnswered(Question q) => data.answers.any(
    (answer) =>
        answer.questionId == q.id && answer.question==q.text &&
        (wantsSharedDaily&&resolvedSharedQuestion?.authorScope==sharedConnection?.scope?.peer
          ?answer.peerQuestion&&answer.questionPeer==sharedConnection?.scope?.peer&&answer.questionEpoch==sharedConnection?.scope?.epoch
          :!answer.peerQuestion) &&
        dayKey(DateTime.parse(answer.when).toLocal()) == dayKey(now),
  );

  Widget home() {
    final start = relationshipStart;
    final wedding = relationshipWedding;
    final mood = data.moods[dayKey(now)];
    final daily = activeDaily;
    return page([
      if (data.profile.name.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'Olá, ${data.profile.name}!',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      Panel(
        color: colors.primaryContainer,
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      relationshipMode.label,
                      style: TextStyle(
                        color: colors.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (start != null) ...[
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${daysTogether(start, now)}',
                          style: const TextStyle(
                            fontFamily: 'Quicksand',
                            fontSize: 38,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      Text(
                        daysTogether(start, now) == 1
                            ? 'dia de relação'
                            : 'dias juntos',
                      ),
                    ] else
                      TextButton(
                        onPressed: inheritedDates==null?pickStart:null,
                        child: const Text('Definir data de início'),
                      ),
                    if (relationshipMode == RelationshipMode.marriage && start != null)
                      if (wedding != null)
                        Text(
                          daysTogether(wedding, now) == 1
                              ? '1 dia de casamento'
                              : '${daysTogether(wedding, now)} dias de casamento',
                        )
                      else
                        TextButton(
                          onPressed: inheritedDates==null?pickWedding:null,
                          child: const Text('Definir data de casamento'),
                        ),
                    if (start == null)
                      const Text('Escolha a data para começar a contagem.'),
                  ],
                ),
              ),
              Cats(
                data.cats,
                width: math.min(
                  144,
                  constraints.maxWidth *
                      (MediaQuery.textScalerOf(context).scale(14) > 20
                          ? 0.25
                          : 0.39),
                ),
              ),
            ],
          ),
        ),
      ),
      const Section('Como vocês estão hoje?'),
      moodPair(mood),
      const Section('Pergunta do dia'),
      if(daily==null) dailyPendingCard() else Panel(
        color: colors.primaryContainer,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Chip(
                label: Text(
                  dailyAnswered(daily)
                      ? 'Respondida'
                      : data.skippedDailyKey == dailyKey
                      ? 'Pausada'
                      : 'Em aberto',
                ),
                visualDensity: VisualDensity.compact,
              ),
            ),
            const SizedBox(height: 6),
            Text(daily.text, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () => setState(() {
                tab = 2;
                showQuestionLibrary = false;
                history = false;
              }),
              child: Text(dailyAnswered(daily) ? 'Ver pergunta' : 'Responder'),
            ),
          ],
        ),
      ),
      const Section('Meu cantinho'),
      responsivePair(
        shortcutCard(
          'Planos e listas',
          Icons.checklist,
          () => openEntries(ItemKind.goal, includeLists: true, fromHome: true),
        ),
        shortcutCard(
          'Presentes desejados',
          Icons.card_giftcard_outlined,
          () => openEntries(ItemKind.gift, fromHome: true),
        ),
      ),
    ]);
  }

  Widget shortcutCard(String label, IconData icon, VoidCallback open) => Panel(
    inset: 0,
    child: InkWell(
      onTap: open,
      child: Container(
        constraints: const BoxConstraints(minHeight: 72),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(icon, size: 20, color: colors.onSecondaryContainer),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(label, style: Theme.of(context).textTheme.labelLarge),
            ),
          ],
        ),
      ),
    ),
  );

  Widget shortcut(String label, IconData icon, VoidCallback open) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon),
    title: Text(label),
    trailing: const Icon(Icons.chevron_right),
    onTap: open,
  );

  Widget moodIcon(Mood mood, {double size = 44}) => Image.asset(
    mood.asset,
    width: size,
    height: size,
    fit: BoxFit.contain,
    excludeFromSemantics: true,
  );

  Future<void> selectMood() async {
    if(localMutationBlocked)return;
    final day = dayKey(now);
    final currentDetails = data.moodDetails[day];
    final result = await showModalBottomSheet<MoodSelectionResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => MoodPickerSheet(
        initialMoods: data.moodsFor(day),
        initialNote: currentDetails?.note ?? '',
        initialNeeds: currentDetails?.needs ?? const [],
      ),
    );
    if (result == null || result.moods.isEmpty || !mounted) return;
    if (!await reserveForLocalSave(SharedCategory.mood, 'mood:$day') ||
        !mounted)
      return;
    void update(CoupleData d) => d.setMoodEntry(
      day,
      result.moods,
      note: result.note,
      needs: result.needs,
    );
    final saveMood = widget.saveMood;
    if (saveMood != null) {
      await saveMood(update, day);
      // The save callback owns the local-only / pending / shared feedback.
    } else if (await widget.save(update) && mounted) {
      widget.notify('Humor salvo neste aparelho.');
    }
  }

  Future<void> pickStart() async {
    if(localMutationBlocked)return;
    final today = DateUtils.dateOnly(now);
    final wedding = data.wedding;
    final limit = wedding == null ? today : DateTime.parse(wedding);
    final latest = limit.isAfter(today) ? today : limit;
    final stored = data.start == null ? latest : DateTime.parse(data.start!);
    final date = await pickCivilDate(
      context: context,
      initialDate: stored.isAfter(latest) ? latest : stored,
      firstDate: DateTime(1900),
      lastDate: latest,
      helpText: 'Desde quando vocês estão juntos?',
    );
    if (date != null &&
        mounted &&
        validRelationshipDates(dayKey(date), data.wedding, now)) {
      if(!await reserveForLocalSave(SharedCategory.dates,'relationship'))return;
      if(mounted&&validRelationshipDates(dayKey(date),data.wedding,now))await widget.save((d) => d.start = dayKey(date));
    }
  }

  Future<void> pickWedding() async {
    if(localMutationBlocked)return;
    final start = data.start;
    if (start == null) {
      widget.notify('Defina primeiro a data em que ficaram juntos.');
      return;
    }
    final today = DateUtils.dateOnly(now);
    final first = DateTime.parse(start);
    if (first.isAfter(today)) {
      widget.notify('Confira a data do aparelho e a data de início.');
      return;
    }
    final stored = data.wedding == null ? today : DateTime.parse(data.wedding!);
    final initial = stored.isAfter(today)
        ? today
        : (stored.isBefore(first) ? first : stored);
    final date = await pickCivilDate(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: today,
      helpText: 'Em que data vocês se casaram?',
    );
    if (date != null &&
        mounted &&
        validRelationshipDates(data.start, dayKey(date), now)) {
      if(!await reserveForLocalSave(SharedCategory.dates,'relationship'))return;
      if(mounted&&validRelationshipDates(data.start,dayKey(date),now))await widget.save((d) => d.wedding = dayKey(date));
    }
  }

  bool get agendaVisible => mounted && (tab==1 || tab==4);
  late final agenda=AgendaController((){if(mounted)setState((){});},(text){if(mounted)widget.notify(text);},visible:()=>agendaVisible,clock:widget.clock);
  List<({String label, String? bodas})> celebrationDetails(DateTime day)=>milestoneDetails(day,relationshipStart,relationshipWedding,relationshipMode);
  String? get calendarScope {
    if(!canShare(SharedCategory.calendar))return null;
    final state=sharedConnection!;
    final grant=state.grants[SharedCategory.calendar]!;
    return '${state.scope!.epoch}/${grant.localRevision}/${grant.peerRevision}';
  }

  Widget agendaPanel()=>Panel(inset: 6, child: ExpansionTile(
    leading: const Icon(Icons.calendar_month_outlined),
    title: const Text('Agenda Google'),
    subtitle: Text(agenda.failed ? 'Acesso indisponível' :
      agenda.name!=null ? 'Conectada' :
      agenda.loaded==null ? 'Verificando conexão…' : 'Não conectada'),
    childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children:[
    if(agenda.failed)...[
      const Text('Não foi possível ler a agenda. Confira as permissões do Android e tente novamente.'),
      TextButton(onPressed:agenda.busy?null:()=>agenda.retry(month),child:const Text('Tentar novamente')),
    ]else if(agenda.loaded==null && agenda.name==null)
      const LinearProgressIndicator()
    else if(agenda.name==null)...[
      const Text('Os compromissos aparecem automaticamente no calendário. Você escolhe se quer compartilhar com seu par.'),
      OutlinedButton.icon(onPressed:agenda.busy?null:()=>agenda.connect(context,month),icon:const Icon(Icons.calendar_month),label:const Text('Conectar Agenda Google')),
    ]else ...[
      Text(agenda.name!,style:Theme.of(context).textTheme.titleMedium),
      if(!agenda.write)const Text('Somente leitura'),
      if(agenda.write&&calendarScope!=null)SwitchListTile(
        contentPadding:EdgeInsets.zero,
        title:const Text('Do Miau para a Agenda Google'),
        subtitle:const Text('Salvar os eventos compartilhados do casal nesta agenda.'),
        value:agenda.scope==calendarScope,
        onChanged:agenda.busy?null:(enabled)async{
          final scope=calendarScope;
          final id=agenda.id;
          if(scope==null||id==null)return;
          if(enabled&&!await confirm('Sincronizar com a Agenda Google?',action:'Aceitar',detail:'Quem acessa ${agenda.name} verá os títulos, datas, horários, locais, repetições, avisos e notas dos eventos do casal. As cópias acompanham edições e exclusões no Miau. Desativar mantém as cópias já feitas.'))return;
          if(mounted&&scope==calendarScope&&id==agenda.id)await agenda.mirror(enabled,scope,month);
        },
      ),
      if(calendarScope!=null)SwitchListTile(
        contentPadding:EdgeInsets.zero,
        title:const Text('Da Agenda Google para o casal'),
        subtitle:const Text('Compartilhar com meu par os próximos 90 dias.'),
        value:agenda.incoming==calendarScope,
        onChanged:agenda.busy?null:(enabled)async{
          final scope=calendarScope;
          final id=agenda.id;
          if(scope==null||id==null)return;
          if(enabled&&!await confirm('Compartilhar esta agenda com seu par?',action:'Aceitar',
              detail:'Seu par verá títulos, datas e horários dos próximos 90 dias de ${agenda.name}, inclusive novos eventos. Itens marcados como privados ou confidenciais ficam de fora. O Duo não reenviará esses eventos ao Google.'))return;
          if(mounted&&scope==calendarScope&&id==agenda.id)await agenda.shareGoogle(enabled,scope,month);
        },
      ),
      if(agenda.syncFailed)const Text('Não foi possível sincronizar a agenda. Vamos tentar de novo.'),
    ],
    if(agenda.name!=null||agenda.failed)Wrap(spacing:12,runSpacing:8,children:[
      if(!agenda.failed)TextButton(onPressed:agenda.busy?null:()=>agenda.load(month,force:true),child:const Text('Atualizar agenda')),
      TextButton(onPressed:agenda.busy?null:agenda.disconnect,child:const Text('Desconectar')),
    ]),
  ]));

  void changeMonth(int delta) => setState(() {
    month = DateTime(month.year, month.month + delta);
    final last = DateUtils.getDaysInMonth(month.year, month.month);
    final proposed = DateTime(
      month.year,
      month.month,
      math.min(selectedDay.day, last),
    );
    selectedDay = proposed;
    if(sharedEnabled)unawaited(agenda.load(month));
  });

  Widget calendar() {
    final locale = MaterialLocalizations.of(context);
    final currentMonth = DateTime(now.year+20);
    final firstMonth = DateTime(1900);
    final offset = (month.weekday % 7 - locale.firstDayOfWeekIndex + 7) % 7;
    final days = DateUtils.getDaysInMonth(month.year, month.month);
    final dateKey = dayKey(selectedDay);
    final registered = data.intimateDays.contains(dateKey);
    final projection=peerCalendar;
    final localEvents=[
      for(final event in data.calendarEvents)
        for(final day in EventSchedule.read(event.note).inMonth(event.day,month))
          (day:day,event:event),
    ]..sort((a,b)=>a.day.compareTo(b.day));
    final peerEvents=SharedCalendarProjection.forMonth(projection?.visibleEvents(sharedConnection)??const <SharedCalendarPayload>[],month);
    final peerDays=projection?.visibleIntimateDays(sharedConnection)??const <String>{};
    final eventDays=peerEvents.map((e)=>e.day).toSet();
    final selectedPeerDay=peerDays.contains(dateKey);
    final calendarUnavailable=projection!=null&&SharedCalendarProjection.categories.any(
      (category)=>projection.current(sharedConnection,category)&&projection.unavailable.contains(category));
    final monthRecords =
        data.intimateDays
            .where((date) => date.startsWith(dayKey(month).substring(0, 7)))
            .toList()
          ..sort();
    final visibleRecords = monthRecords.length;
    return page([
      Text(
        sharedEnabled?'Calendário':'Calendário privado',
        style: const TextStyle(
          fontFamily: 'Quicksand',
          fontSize: 23,
          fontWeight: FontWeight.bold,
        ),
      ),
      if(!sharedEnabled)const Text('Os dias marcados ficam neste aparelho.'),
      const SizedBox(height: 10),
      Panel(
        inset: 8,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Mês anterior',
                  onPressed: month.isAfter(firstMonth)
                      ? () => changeMonth(-1)
                      : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: Text(
                    locale.formatMonthYear(month),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: 'Próximo mês',
                  onPressed: month.isBefore(currentMonth)
                      ? () => changeMonth(1)
                      : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: 7 + ((offset + days + 6) ~/ 7) * 7,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 7,
                mainAxisExtent: 48,
              ),
              itemBuilder: (context, index) {
                if (index < 7) {
                  return Center(
                    child: ExcludeSemantics(
                      child: Text(
                        locale.narrowWeekdays[(index +
                                locale.firstDayOfWeekIndex) %
                            7],
                      ),
                    ),
                  );
                }
                final day = index - 7 - offset + 1;
                if (day < 1 || day > days) return const SizedBox.shrink();
                final date = DateTime(month.year, month.month, day);
                final special=celebrationDetails(date);
                final dateId=dayKey(date);
                final marked = data.intimateDays.contains(dateId);
                final peerMarked=peerDays.contains(dateId);
                final hasPeerEvent=eventDays.contains(dateId);
                final hasEvent=agenda.events.any((e)=>e['day']==dateId)||localEvents.any((e)=>e.day==dateId);
                final chosen = DateUtils.isSameDay(selectedDay, date);
                return Semantics(
                  label:
                      '${locale.formatFullDate(date)}${special.isEmpty?'':', ${special.map((s)=>s.bodas==null?s.label:'${s.label} (${s.bodas})').join(', ')}'}${hasEvent?', compromisso':''}${marked ? ', meu registro' : ''}${peerMarked?', registro do meu par':''}${hasPeerEvent?', evento do meu par':''}',
                  selected: chosen,
                  button: true,

                  child: InkWell(
                    onTap: () => setState(() => selectedDay = date),
                    borderRadius: BorderRadius.circular(11),
                    child: Container(
                      margin: const EdgeInsets.all(1),
                      decoration: BoxDecoration(
                        color: marked ? colors.primaryContainer : null,
                        borderRadius: BorderRadius.circular(11),
                        border: chosen
                            ? Border.all(color: colors.primary, width: 2)
                            : null,
                      ),
                      child: ExcludeSemantics(
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Stack(alignment:Alignment.center,children:[
                                  if(special.isNotEmpty)Icon(Icons.favorite,size:36,color:colors.primary.withAlpha(75)),
                                  Text('$day',style:TextStyle(fontWeight:special.isEmpty?null:FontWeight.bold)),
                                ]),
                                if(special.isNotEmpty)
                                  Text(
                                    special.first.label.split(' ').take(2).join(' ').replaceFirst(' meses', 'm').replaceFirst(' mês', 'm').replaceFirst(' anos', 'a').replaceFirst(' ano', 'a'),
                                    maxLines: 1,
                                    style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: colors.primary, height: 1.0),
                                  ),
                                if (marked||peerMarked||hasPeerEvent||hasEvent)
                                  Row(mainAxisSize:MainAxisSize.min,children:[
                                    if(marked)Icon(Icons.favorite,size:10,color:colors.primary),
                                    if(peerMarked)Icon(Icons.favorite_border,size:10,color:colors.secondary),
                                    if(hasPeerEvent||hasEvent)Icon(Icons.event_outlined,size:10,color:colors.tertiary),
                                  ]),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            const Divider(),
            Text(
              locale.formatFullDate(selectedDay),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for(final item in celebrationDetails(selectedDay))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(Icons.favorite, size: 18, color: colors.primary),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.label,
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(color: colors.primary),
                          ),
                          if (item.bodas case final bodas?)
                            Text(
                              bodas,
                              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: colors.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if(!selectedDay.isAfter(now))Semantics(
              liveRegion: true,
              child: Text(registered ? 'Dia registrado' : 'Dia sem registro'),
            ),
            if(selectedPeerDay)
              Padding(padding:const EdgeInsets.only(top:4),
                child:Text(registered?'Seu par também registrou este dia.':'Seu par registrou este dia.')),
            if(eventDays.contains(dateKey))
              const Padding(padding:EdgeInsets.only(top:4),
                child:Text('Há um evento compartilhado pelo seu par neste dia.')),
            if(calendarUnavailable)
              const Padding(padding:EdgeInsets.only(top:4),
                child:Text('Não foi possível atualizar todos os registros compartilhados agora.')),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if(!selectedDay.isAfter(now))FilledButton(
                  style: registered ? removeStyle : null,
                  onPressed: localMutationBlocked
                      ? null
                      : () async {
                          if (registered) {
                            await removeLocalItem((d)=>LocalShareSelection.intimacy(d,dateKey),
                                'Remover registro deste dia?',()=>widget.save((d)=>d.intimateDays.remove(dateKey)));
                          } else {
                            if(!await reserveForLocalSave(SharedCategory.intimacy,'intimacy:$dateKey')||!mounted)return;
                            await widget.save((d)=>d.intimateDays.add(dateKey));
                          }
                        },
                  child: Text(
                    registered ? 'Remover registro' : 'Registrar dia',
                  ),
                ),
                TextButton.icon(
                  onPressed: selectCalendarDate,
                  icon: const Icon(Icons.event_outlined),
                  label: const Text('Escolher data'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            responsivePair(
              metricCard(
                '$visibleRecords',
                visibleRecords == 1
                    ? 'dia registrado no mês'
                    : 'dias registrados no mês',
              ),
              metricCard(
                monthRecords.isEmpty
                    ? 'Nenhum'
                    : locale.formatShortDate(DateTime.parse(monthRecords.last)),
                'Último registro no mês',
              ),
            ),
          ],
        ),
      ),
      if(sharedEnabled) ...[
        sharedDeliveryStatus(SharedCategory.intimacy),
        peerButton(SharedCategory.intimacy,label:'Todos os dias compartilhados pelo meu par'),

        const Section('Eventos do calendário'),
        sharedDeliveryStatus(SharedCategory.calendar),
        FilledButton.tonalIcon(onPressed:localMutationBlocked?null:()=>editCalendarEvent(),
          icon:const Icon(Icons.add),label:const Text('Adicionar evento')),
        for(final row in agenda.upcoming(dateKey,dayKey(now),{
          for(final item in localEvents)(item.day,item.event.title),
          for(final event in peerEvents)(event.day,event.title),
        }))
          Padding(padding:const EdgeInsets.only(top:8),child:Panel(child:ListTile(
            contentPadding:EdgeInsets.zero,
            leading:const Icon(Icons.calendar_today_outlined),
            title:Text(row['title']),
            subtitle:Text('Google · ${locale.formatShortDate(DateTime.parse(row['day']))} · ${row['time']}'),
            trailing:calendarScope!=null&&agenda.incoming==calendarScope?null:
              IconButton(tooltip:'Compartilhar este evento',icon:const Icon(Icons.share_outlined),
                onPressed:localMutationBlocked?null:()=>editCalendarEvent(importTitle:row['title'],importDay:row['day'],importTime:row['time'],importEnd:row['endTime'])),
          ))),
        for(final (day: occurrence, :event) in localEvents.where((e)=>e.day==dateKey||e.day.compareTo(dayKey(now))>=0))
          Padding(padding:const EdgeInsets.only(top:8),child:Panel(child:ListTile(
            contentPadding:EdgeInsets.zero,title:Text(event.title),subtitle:Text('${locale.formatShortDate(DateTime.parse(occurrence))}${event.note.isEmpty?'':'\n${EventSchedule.read(event.note).summary}'}'),
            trailing:PopupMenuButton<String>(enabled:!localMutationBlocked,tooltip:'Opções de ${event.title}',
              onSelected:(value)async{
                if(value=='google'){
                  if(await confirm('Salvar na Agenda Google?',action:'Salvar',detail:'Quem acessa ${agenda.name} verá os dados do evento, incluindo local, horários e notas.')&&mounted)await agenda.saveToGoogle(event,month);
                }else if(value=='edit')await editCalendarEvent(event:event);
                else await removeLocalItem((d)=>LocalShareSelection.calendar(d,event.id),EventSchedule.read(event.note).repeat=='NONE'?'Remover evento?':'Remover toda a série?',
                  ()=>widget.save((d)=>d.calendarEvents.removeWhere((row)=>row.id==event.id)));
              },itemBuilder:(_)=>[
                if(agenda.write&&!agenda.busy&&!EventSchedule.read(event.note).google && (calendarScope==null||agenda.scope!=calendarScope))const PopupMenuItem(value:'google',child:Text('Salvar na Agenda Google')),
                const PopupMenuItem(value:'edit',child:Text('Editar')),
                PopupMenuItem(value:'remove',child:Text('Remover',style:TextStyle(color:colors.error))),
              ]),
          ))),
        for(final event in peerEvents)
          Padding(padding:const EdgeInsets.only(top:8),child:Panel(child:ListTile(
            contentPadding:EdgeInsets.zero,
            leading:const Icon(Icons.event_outlined),
            title:Text(event.title),
            subtitle:Text('Do meu par · ${locale.formatShortDate(DateTime.parse(event.day))}${event.note.isEmpty?'':'\n${EventSchedule.read(event.note).summary}'}'),
          ))),
        peerButton(SharedCategory.calendar,label:'Todos os eventos do meu par'),
      ],
    ]);
  }

  Future<void> editCalendarEvent({CalendarEvent? event,String? importTitle,String? importDay,String? importTime,String? importEnd}) async {
    final schedule=EventSchedule.read(event?.note??'');
    if(importTitle!=null){
      schedule.google=true;
      if(importTime!=null&&importEnd!=null&&EventSchedule.time.hasMatch(importTime)&&importTime.compareTo(importEnd)<0){
        schedule.start=importTime;
        schedule.end=importEnd;
      }
    }
    if(localMutationBlocked)return;
    await edit(
      heading:event==null?'Adicionar evento':'Editar evento',
      label:'Título',limit:160,action:'Salvar evento',initial:event?.title??importTitle??'',
      introduction:schedule.google?'Esta cópia será compartilhada no Duo, sem voltar ao Google.':
        'Com o compartilhamento ativo, seu par verá os detalhes, inclusive o local. Editar ou remover afeta toda a série.',
      schedule:schedule,note:schedule.notes,date:event?.day??importDay??dayKey(selectedDay),withDate:true,
      commit:(title,note,date)async{
        if(!isCivilDate(date)||!mounted)return false;
        final expectedNext=data.nextId;
        final id=event?.id??'local-$expectedNext';
        if(!await reserveForLocalSave(SharedCategory.calendar,'calendar:$id'))return false;
        if(!mounted||(event==null?data.nextId!=expectedNext:!data.calendarEvents.any((e)=>e.id==event.id&&e.day==event.day&&e.title==event.title&&e.note==event.note)))return false;
        return widget.save((d){
          final actualId=event?.id??d.newId();
          final row=CalendarEvent(actualId,date,title,note);
          final index=d.calendarEvents.indexWhere((e)=>e.id==actualId);
          if(index<0)d.calendarEvents.add(row);else d.calendarEvents[index]=row;
        },inlineError:true);
      },
    );
  }

  Widget metricCard(String value, String label) => Panel(
    inset: 10,
    color: colors.secondaryContainer,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: Theme.of(context).textTheme.titleMedium),
        Text(label, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );

  Future<void> selectCalendarDate() async {
    final choice = await pickCivilDate(
      context: context,
      initialDate: selectedDay,
      firstDate: DateTime(1900),
      lastDate: DateTime(now.year+20),
      helpText: 'Escolher dia do calendário',
    );
    if (choice != null && mounted)
      setState(() {
        selectedDay = choice;
        month = DateTime(choice.year, choice.month);
        if(sharedEnabled)unawaited(agenda.load(month));
      });
  }

  SharedAutoAnswerState? get visibleAutoAnswerChoice {
    final choice=autoAnswerChoice,state=sharedConnection;
    return sharedEnabled&&choice!=null&&state!=null&&choice.matches(state)?choice:null;
  }
  Widget sharedDeliveryStatus(SharedCategory category) {
    if(!sharedEnabled)return const SizedBox.shrink();
    final state=sharedConnection,grant=sharedConnection?.grants[category];
    final pending=grant?.pending??0;
    final reconnectPaused=state?.reconnectPaused??false;
    final String text;
    if(state?.ready!=true) {
      text='Conecte seu par para autorizar o compartilhamento automático.';
    } else if(grant?.mutual!=true) {
      text=grant?.localAllowed==true
        ?'Aguardando a autorização do seu par. Novos registros ficam somente neste aparelho até os dois autorizarem.'
        :'Esta categoria está privada. Autorize em Conexão e privacidade.';
    } else if(reconnectPaused) {
      text='Conexão automática pausada. Os registros ficam no aparelho e na fila autorizada até retomar.';
    } else if(pending>0) {
      text='$pending registro(s) na fila. Confira a sincronização pela internet em Nós.';
    } else if(category==SharedCategory.answer&&visibleAutoAnswerChoice?.allowed!=true) {
      text='Revelação automática desativada. Autorizações individuais dadas anteriormente continuam válidas até revogar Respostas.';
    } else {
      text='Compartilhamento automático ativo. Nenhum envio pendente; histórico anterior à autorização continua privado.';
    }
    return Padding(padding:const EdgeInsets.only(top:6,bottom:4),child:Text(text,
      style:Theme.of(context).textTheme.bodySmall));
  }

  Widget automaticAnswerNotice() {
    if(!sharedEnabled)return const SizedBox.shrink();
    final choice=visibleAutoAnswerChoice;
    final grant=sharedConnection?.grants[SharedCategory.answer];
    if(grant?.mutual!=true)return sharedDeliveryStatus(SharedCategory.answer);
    if(choice==null)return const Text('Verificando a autorização de revelação das respostas…');
    if(!choice.allowed)return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('Ative a revelação automática uma única vez para novas respostas. Autorizações individuais anteriores continuam válidas até revogar Respostas.'),
      TextButton(onPressed:lanBusy?null:showLanPanel,child:const Text('Configurar revelação automática')),
    ]);
    return Padding(padding:const EdgeInsets.symmetric(vertical:5),child:Text(choice.waiting>0
        ?'${choice.waiting} resposta(s) aguardando a autorização exata do seu par. O texto continua cifrado.'
        :'A revelação automática aguarda os dois responderem à mesma pergunta, salvo autorizações individuais anteriores, válidas até revogar Respostas.'));
  }

  Future<void> commentOnPartnerRecord(String key, String label) async {
    if (localMutationBlocked) return;
    await showDialog<bool>(
      context: context,
      builder: (_) => RecordEditor(
        heading: 'Comentar $label',
        label: 'Seu comentário',
        limit: 400,
        action: 'Salvar comentário',
        initial: '',
        date: '',
        withDate: false,
        now: now,
        commit: (commentText, _, _) => widget.save((d) {
          final reaction = d.reactions.putIfAbsent(key, () => RecordReaction());
          reaction.comments.add(
            RecordComment(d.newId(), commentText, now.toIso8601String()),
          );
        }, inlineError: true),
      ),
    );
  }

  Widget partnerReactionControls(String key, String label) {
    final reaction = data.reactions[key];
    final liked = reaction?.liked == true;
    final comments = reaction?.comments ?? const <RecordComment>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton.icon(
              onPressed: localMutationBlocked
                  ? null
                  : () => widget.save((d) {
                      final r = d.reactions.putIfAbsent(
                        key,
                        () => RecordReaction(),
                      );
                      r.liked = !r.liked;
                      if (r.isEmpty) d.reactions.remove(key);
                    }),
              icon: Icon(
                liked ? Icons.favorite : Icons.favorite_border,
                size: 18,
                color: liked ? colors.primary : null,
              ),
              label: Text(liked ? 'Curtido' : 'Curtir'),
            ),
            TextButton.icon(
              onPressed: localMutationBlocked
                  ? null
                  : () => commentOnPartnerRecord(key, label),
              icon: const Icon(Icons.chat_bubble_outline, size: 18),
              label: const Text('Comentar'),
            ),
          ],
        ),
        for (final comment in comments)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      comment.text,
                      style: TextStyle(color: colors.onSecondaryContainer),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remover comentário',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: localMutationBlocked
                        ? null
                        : () => widget.save((d) {
                            final r = d.reactions[key];
                            if (r == null) return;
                            r.comments.removeWhere((c) => c.id == comment.id);
                            if (r.isEmpty) d.reactions.remove(key);
                          }),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget peerAnswerCard(SharedRecord row) {
    final payload=row.payload;
    if(payload is! SharedAnswerPayload)return const SizedBox.shrink();
    final when=DateTime.tryParse(payload.when)?.toLocal();
    return Padding(key:ValueKey('peer-answer:${row.id}:${row.revision}'),padding:const EdgeInsets.only(top:8),
      child:Panel(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('Resposta do meu par',style:Theme.of(context).textTheme.labelMedium),
        const SizedBox(height:4),
        Text(payload.prompt,style:Theme.of(context).textTheme.titleMedium),
        const SizedBox(height:5),Text(payload.response),
        if(when!=null)Text(MaterialLocalizations.of(context).formatShortDate(when),style:Theme.of(context).textTheme.bodySmall),
        partnerReactionControls('answer:${row.id}', 'resposta do meu par'),
      ])));
  }

  List<SharedRecord> repliesTo(SharedQuestion question) {
    final rows=peerResources[SharedCategory.answer]?.answersFor(sharedConnection,question)??<SharedRecord>[];
    rows.sort((a,b)=>DateTime.parse((b.payload as SharedAnswerPayload).when)
        .compareTo(DateTime.parse((a.payload as SharedAnswerPayload).when)));
    return rows;
  }

  Widget libraryQuestion(Question q,{SharedQuestion? custom}) {
    final author=custom?.authorScope??(builtInQuestions.contains(q)?'builtin':sharedConnection?.own);
    final replies=!canShare(SharedCategory.answer)||author==null?const <SharedRecord>[]:
        repliesTo(custom??SharedQuestion(author,q.id,q.text));
    final tile=ListTile(
      contentPadding:const EdgeInsets.symmetric(horizontal:4),
      title:Text(q.text),subtitle:Text(custom==null?q.theme:'Personalizada compartilhada'),
      trailing:const Icon(Icons.chevron_right),
      onTap:()=>answer(q,sharedQuestion:custom),
    );
    if(replies.isEmpty)return tile;
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      tile,
      for(final row in replies.take(1))peerAnswerCard(row),
      if(replies.length>1)TextButton(onPressed:()=>setState(()=>history=true),child:const Text('Ver histórico de respostas')),
    ]);
  }

  Widget dailyQuestionPage() {
    final daily = activeDaily;
    if(daily==null)return page([
      const Section('Perguntas a dois'),automaticAnswerNotice(),dailyPendingCard(),
      TextButton(onPressed:()=>setState((){showQuestionLibrary=true;history=false;}),child:const Text('100 perguntas')),
      TextButton(onPressed:createQuestion,child:const Text('Criar pergunta')),
      TextButton(onPressed:()=>setState((){showQuestionLibrary=true;history=true;}),child:const Text('Meu histórico')),
      if(sharedEnabled)TextButton(onPressed:()=>setState((){showQuestionLibrary=true;history=true;}),
        child:const Text('Ver respostas do meu par')),
    ]);
    final key=dailyKey;
    final skipped = data.skippedDailyKey == key;
    final answered = dailyAnswered(daily);
    final exactQuestion=wantsSharedDaily?resolvedSharedQuestion:null;
    final sharedReplies=exactQuestion==null?const <SharedRecord>[]:
      repliesTo(exactQuestion);
    return page([
      const Section('Perguntas a dois'),
      automaticAnswerNotice(),
      if(sharedEnabled)Text(wantsSharedDaily?'Pergunta compartilhada':'Pergunta local'),
      Text(sharedEnabled?'Respostas ficam privadas até vocês autorizarem a mesma pergunta.':'Respostas ficam neste aparelho.'),
      const SizedBox(height: 12),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  daily.theme,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(daily.text, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 10),
            if (answered) const Text('Respondida hoje.'),
            if (skipped && !answered) const Text('Pergunta pausada por hoje.'),
            if (!answered && !skipped) ...[

              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () =>
                    answer(daily, initial: 'Quero conversar pessoalmente.',sharedQuestion:wantsSharedDaily?resolvedSharedQuestion:null),
                child: const Text('Quero conversar pessoalmente'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => answer(daily, initial: 'Ainda não sei.',sharedQuestion:wantsSharedDaily?resolvedSharedQuestion:null),
                child: const Text('Ainda não sei'),
              ),
            ],
            const SizedBox(height: 8),
            FilledButton(
              onPressed: () => answer(daily,sharedQuestion:wantsSharedDaily?resolvedSharedQuestion:null),
              child: Text(
                answered ? 'Escrever outra resposta' : 'Escrever resposta',
              ),
            ),
            if (!answered && !skipped)
              TextButton(
                onPressed: widget.saving
                    ? null
                    : () => widget.save((d) => d.skippedDailyKey = key),
                child: const Text('Pular pergunta'),
              ),
          ],
        ),
      ),
      for(final row in sharedReplies.take(20))peerAnswerCard(row),
      if(sharedReplies.length>20)peerButton(SharedCategory.answer,label:'Ver mais respostas do meu par'),
      if(sharedEnabled&&exactQuestion!=null&&sharedReplies.isEmpty&&visibleAutoAnswerChoice?.allowed==true)
        const Padding(padding:EdgeInsets.only(top:8),child:Text('A resposta do seu par aparece aqui quando for recebida e revelada para esta pergunta.')),
      if(sharedEnabled&&exactQuestion!=null&&
          sharedConnection?.grants[SharedCategory.answer]?.mutual==true)
        TextButton.icon(
          onPressed: lanBusy||lanReading||widget.saving ? null : () async {
            if(widget.vault is AndroidVault)await widget.shared!.refreshInbox();
            if(!sharedCurrent)return;
            peerReadAt.remove(SharedCategory.answer);
            await refreshShared();
          },
          icon: const Icon(Icons.refresh),
          label: const Text('Atualizar respostas'),
        ),
      const SizedBox(height: 10),
      responsivePair(
        OutlinedButton(
          onPressed: () => setState(() {
            showQuestionLibrary = true;
            history = false;
          }),
          child: const Text('100 perguntas'),
        ),
        OutlinedButton(
          onPressed: createQuestion,
          child: const Text('Criar pergunta'),
        ),
      ),
      const SizedBox(height: 6),
      TextButton(
        onPressed: () => setState(() {
          showQuestionLibrary = true;
          history = true;
        }),
        child: const Text('Meu histórico'),
      ),
      if(sharedEnabled) TextButton(onPressed:()=>setState((){showQuestionLibrary=true;history=true;}),
        child:const Text('Ver respostas do meu par')),
    ]);
  }

  Widget questions() {
    if (!showQuestionLibrary) return dailyQuestionPage();
    final peerQuestions=sharedCustomCatalog.where((q)=>q.authorScope==sharedConnection?.scope?.peer&&
      normalizeSearch(q.prompt).contains(normalizeSearch(query))).toList();
    final results = searchQuestions(
      [...builtInQuestions, ...data.customQuestions],
      query: query,
      theme: theme,
    ).toList();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: CustomScrollView(
          key: const PageStorageKey('questions'),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
              sliver: SliverList.list(
                children: [
                  TextButton.icon(
                    onPressed: () =>
                        setState(() => showQuestionLibrary = false),
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('Pergunta do dia'),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Biblioteca'),
                        selected: !history,
                        onSelected: (_) => setState(() => history = false),
                      ),
                      ChoiceChip(
                        label: const Text('Meu histórico'),
                        selected: history,
                        onSelected: (_) => setState(() => history = true),
                      ),
                    ],
                  ),
                  if (!history) ...[
                    const SizedBox(height: 10),
                    TextFormField(
                      key: const ValueKey('questions-search'),
                      initialValue: query,
                      onChanged: (value) => setState(() => query = value),
                      decoration: const InputDecoration(
                        labelText: 'Buscar pergunta',
                        prefixIcon: Icon(Icons.search),
                      ),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: theme ?? '',
                      decoration: const InputDecoration(labelText: 'Tema'),
                      isExpanded: true,
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('Todos os temas'),
                        ),
                        for (final name in [...topics.keys, 'Personalizadas'])
                          DropdownMenuItem(value: name, child: Text(name)),
                      ],
                      onChanged: (value) =>
                          setState(() => theme = value == '' ? null : value),
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        onPressed: createQuestion,
                        icon: const Icon(Icons.add),
                        label: const Text('Criar pergunta'),
                      ),
                    ),
                    if(sharedEnabled&&theme=='Personalizadas')
                      const Padding(padding:EdgeInsets.only(top:5),child:Text(
                        'Perguntas retiradas não recuperam respostas compartilhadas. Para compartilhar a mesma ideia novamente, crie outra pergunta.')),
                    if(peerQuestions.isNotEmpty&&(theme==null||theme=='Personalizadas')) ...[
                      const SizedBox(height:8),
                      const Section('Perguntas do meu par'),
                      for(final question in peerQuestions)
                        libraryQuestion(Question(question.stableId,'Personalizadas do meu par',question.prompt),custom:question),
                    ],
                    const SizedBox(height: 8),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        results.isEmpty
                            ? 'Tente outro termo ou selecione Todos os temas.'
                            : '${results.length} perguntas',
                      ),
                    ),
                  ] else ...[
                    const SizedBox(height: 8),
                    const Text('Respostas salvas neste aparelho.'),
                    automaticAnswerNotice(),
                    if(sharedEnabled) ...[
                      sharedDeliveryStatus(SharedCategory.answer),
                      const Section('Respostas do meu par'),
                      if(visiblePeerRows(SharedCategory.answer).isEmpty)
                        const Text('Nenhuma resposta revelada aparece aqui ainda.'),
                      for(final row in visiblePeerRows(SharedCategory.answer).take(20))peerAnswerCard(row),
                      if(visiblePeerRows(SharedCategory.answer).length>20)
                        peerButton(SharedCategory.answer,label:'Ver todas as respostas do meu par'),
                      const SizedBox(height:12),
                      const Section('Minhas respostas'),
                    ],
                    if (data.answers.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          'Responda à pergunta do dia para começar seu histórico.',
                        ),
                      ),
                  ],
                ],
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
              sliver: SliverList.builder(
                itemCount: history ? data.answers.length : results.length,
                itemBuilder: (context, i) {
                  if (history) {
                    final entry = data.answers.reversed.elementAt(i);
                    final when = DateTime.parse(entry.when).toLocal();
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Panel(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              MaterialLocalizations.of(
                                context,
                              ).formatShortDate(when),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              entry.question,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 5),
                            Text(entry.text),
                          ],
                        ),
                      ),
                    );
                  }
                  return libraryQuestion(results[i]);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> createQuestion() async {
    await edit(
      heading: 'Criar pergunta',
      label: 'Sua pergunta',
      limit: 240,
      action: 'Salvar pergunta',
      commit: (text, _, _) => widget.save(
        (d) =>
            d.customQuestions.add(Question(d.newId(), 'Personalizadas', text)),
        inlineError: true,
      ),
    );
  }

  Future<void> answer(Question q, {String initial = '',SharedQuestion? sharedQuestion}) async {
    if(localMutationBlocked)return;
    final scope=sharedConnection?.scope;
    if(sharedQuestion!=null&&sharedQuestion.authorScope!='builtin'&&
      (scope==null||(sharedQuestion.authorScope!=scope.peer&&sharedQuestion.authorScope!=sharedConnection?.own)))return;
    final peerOrigin=sharedQuestion!=null&&scope!=null&&sharedQuestion.authorScope==scope.peer;
    bool currentQuestion()=>!peerOrigin||(sharedCurrent&&sharedConnection?.scope?.same(scope)==true&&
      sharedCustomCatalog.any((row)=>row.authorScope==sharedQuestion.authorScope&&row.stableId==q.id&&row.prompt==q.text));
    if(!currentQuestion())return;
    final auto=visibleAutoAnswerChoice?.allowed==true;
    final builtinQuestion=!peerOrigin&&builtInQuestions.any((row)=>row.id==q.id&&row.text==q.text);
    final author=peerOrigin?scope.peer:sharedConnection?.own;
    final autoEligible=builtinQuestion||sharedCustomCatalog.any((row)=>
      row.authorScope==author&&row.stableId==q.id&&row.prompt==q.text);
    await edit(
      heading: 'Responder pergunta',
      initial: initial,
      introduction: auto
        ?autoEligible
          ?'${q.text}\n\nSua resposta aguarda o seu par responder à mesma pergunta, salvo autorização individual anterior já concedida por ele.'
          :'${q.text}\n\nEsta edição ainda não está compartilhada. A resposta ficará somente neste aparelho.'
        :sharedEnabled?'${q.text}\n\nA revelação automática está desativada. Autorizações individuais já concedidas continuam válidas. Confira sua preferência em Conexão e privacidade.':q.text,
      label: 'Sua resposta',
      limit: 4000,
      action: 'Salvar resposta',
      commit: (text, _, _) async {
        final expectedNext=data.nextId;
        final id='local-$expectedNext';
        if(sharedEnabled&&sharedConnection?.ready==true) {
          final author=peerOrigin?scope.peer:builtInQuestions.any((row)=>row.id==q.id&&row.text==q.text)
              ?'builtin':sharedConnection!.own;
          if(!await reserveForLocalSave(SharedCategory.answer,'answer:$id',
            question:SharedQuestion(author,q.id,q.text)))return false;
        }
        if(!mounted||data.nextId!=expectedNext||!currentQuestion())return false;
        return widget.save((d)=>d.answers.add(
          Answer(q.id,q.text,text,now.toUtc().toIso8601String(),localId:d.newId(),
            peerQuestion:peerOrigin,questionPeer:peerOrigin?scope.peer:null,questionEpoch:peerOrigin?scope.epoch:null),
        ),inlineError:true);
      },
    );
  }

  ItemKind? openKind;
  bool showLists = false;

  void openEntries(
    ItemKind kind, {
    bool includeLists = false,
    bool fromHome = false,
  }) => setState(() {
    tab = 4;
    openKind = kind;
    warmTab();
    showLists = includeLists;
    returnHome = fromHome;
  });

  void closeEntries() => setState(() {
    openKind = null;
    if (returnHome) tab = 0;
    returnHome = false;
  });

  Widget relationship() {
    final localizations = MaterialLocalizations.of(context);
    final start = relationshipStart;
    final wedding = relationshipWedding;
    final planDates =
        data.entries
            .where(
              (e) =>
                  e.kind == ItemKind.goal &&
                  !e.done &&
                  e.date.isNotEmpty &&
                  e.date.compareTo(dayKey(now)) >= 0,
            )
            .toList()
          ..sort((a, b) => a.date.compareTo(b.date));
    final remaining = planDates.isEmpty
        ? null
        : daysTogether(dayKey(now), DateTime.parse(planDates.first.date));
    final shown = openKind;
    if (shown != null) {
      return page([
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: closeEntries,
            icon: const Icon(Icons.arrow_back),
            label: Text(returnHome ? 'Voltar para Início' : 'Voltar para Nós'),
          ),
        ),
        const SizedBox(height: 5),
        entryGroup(shown),
        if (showLists)
          for (final category in ListCategory.values) ...[
            const SizedBox(height: 16),
            entryGroup(ItemKind.list, category: category),
          ],
      ]);
    }
    return page([
      const Section('Nosso relacionamento'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    relationshipMode.label,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                const SizedBox(width: 8),
                if(inheritedDates==null)PopupMenuButton<RelationshipMode>(
                  enabled: !localMutationBlocked,
                  tooltip: 'Alterar tipo de relacionamento',
                  initialValue: data.mode,
                  onSelected: (mode) async {
                    if (localMutationBlocked || data.mode == mode) return;
                    if (!await reserveForLocalSave(
                      SharedCategory.dates,
                      'relationship',
                    )) {
                      return;
                    }
                    if (mounted) await widget.save((d) => d.mode = mode);
                  },
                  itemBuilder: (_) => [
                    for (final mode in RelationshipMode.values)
                      CheckedPopupMenuItem(
                        value: mode,
                        checked: data.mode == mode,
                        child: Text(mode.label),
                      ),
                  ],
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 12,
                      ),
                      child: Text(
                        'Alterar',
                        style: TextStyle(
                          color: localMutationBlocked
                              ? colors.onSurfaceVariant
                              : colors.primary,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: inheritedDates==null?pickStart:null,
              icon: const Icon(Icons.event_outlined),
              label: Text(
                start == null
                    ? 'Definir data de início'
                    : 'Juntos desde ${localizations.formatCompactDate(DateTime.parse(start))}',
              ),
            ),
            if (relationshipMode == RelationshipMode.marriage && start != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: inheritedDates==null?pickWedding:null,
                icon: const Icon(Icons.favorite_border),
                label: Text(
                  wedding == null
                      ? 'Definir data de casamento'
                      : 'Casamento desde ${localizations.formatCompactDate(DateTime.parse(wedding))}',
                ),
              ),
            ],
            const SizedBox(height: 8),
            FilledButton.tonal(
              onPressed: chooseCats,
              child: const Text('Personalizar gatinhos'),
            ),
            if(inheritedDates!=null)const Text('Datas compartilhadas pelo seu par.')
            else if(sharedEnabled)peerButton(SharedCategory.dates,label:'Datas informadas pelo meu par'),
          ],
        ),
      ),
      if (planDates.isNotEmpty) const Section('Planos a dois'),
      if (planDates.isNotEmpty)
        Panel(
          child: Row(
            children: [
              Flexible(
                fit: FlexFit.loose,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    remaining == 0 ? 'Hoje' : '$remaining',
                    style: Theme.of(
                      context,
                    ).textTheme.titleLarge?.copyWith(color: colors.primary),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (remaining != 0)
                      Text(
                        remaining == 1
                            ? 'dia para a próxima data'
                            : 'dias para a próxima data',
                      ),
                    Text(
                      '${localizations.formatShortDate(DateTime.parse(planDates.first.date))} · ${planDates.first.title}',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      const Section('Listas e desejos'),
      Panel(
        child: Column(
          children: [
            shortcut(
              'Planos e listas',
              Icons.checklist,
              () => openEntries(ItemKind.goal, includeLists: true),
            ),
            shortcut(
              'Presentes desejados',
              Icons.card_giftcard,
              () => openEntries(ItemKind.gift),
            ),
          ],
        ),
      ),
      if(sharedEnabled)...[const SizedBox(height:12),agendaPanel()],
      const Section('Seus dados'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Dados criptografados neste aparelho. O backup automático do Android está desativado.',
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: localMutationBlocked ? null : editLocalProfile,
              icon: const Icon(Icons.person_outline),
              label: const Text('Editar meu perfil'),
            ),
            if(allowScreenshots!=null) SwitchListTile(
              contentPadding:EdgeInsets.zero,
              title:const Text('Permitir capturas de tela'),
              subtitle:const Text('Neste celular, prints e gravações podem mostrar dados do casal enquanto o Duo estiver aberto.'),
              value:allowScreenshots!,
              onChanged:changingScreen?null:(value)=>screenPreference(value),
            ),
            if(sharedEnabled)peerButton(SharedCategory.name,label:'Nome exibido pelo meu par'),
            if (widget.lan != null)
              TextButton.icon(
                onPressed: lanBusy || lanPanelOpen ? null : showLanPanel,
                icon: const Icon(Icons.qr_code_2),
                label: Text(sharedEnabled?'Conexão e privacidade':'Meu par · Rede Wi-Fi'),
              ),
            if (widget.vault is AndroidVault) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => const AppUpdateSheet(),
                ),
                icon: const Icon(Icons.system_update_outlined),
                label: Text(
                  availableUpdate == null
                      ? 'Verificar atualizações'
                      : 'Atualização disponível (${availableUpdate!.version})',
                ),
              ),
            ],
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: widget.saving ? null : exportBackup,
              icon: const Icon(Icons.file_download_outlined),
              label: const Text('Exportar cópia criptografada'),
            ),
          ],
        ),
      ),
    ]);
  }

  String memoryReactionKey(String id){
    final state=sharedConnection!;
    final grant=state.grants[SharedCategory.memory]!;
    return 'memory:${state.scope!.epoch}:${grant.localRevision}:${grant.peerRevision}:$id';
  }

  Widget memoryFeedback(List<SharedEntryPayload> items) {
    final liked=items.any((item)=>item.done);
    final comments=items.where((item)=>!item.done&&item.note.isNotEmpty);
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Divider(height:24),
      Row(children:[
        Icon(liked?Icons.favorite:Icons.chat_bubble_outline,color:colors.primary,size:19),
        const SizedBox(width:8),
        Expanded(child:Text(liked?'Seu par curtiu esta memória':'Comentários do meu par',
          style:Theme.of(context).textTheme.titleSmall)),
      ]),
      for(final item in comments)Container(
        width:double.infinity,
        margin:const EdgeInsets.only(top:8),
        padding:const EdgeInsets.all(12),
        decoration:BoxDecoration(color:colors.secondaryContainer,borderRadius:BorderRadius.circular(14)),
        child:Text(item.note,style:TextStyle(color:colors.onSecondaryContainer)),
      ),
    ]);
  }

  Widget peerEntryCard(SharedRecord row) {
    final payload=row.payload;
    if(payload is! SharedEntryPayload)return const SizedBox.shrink();
    final day=DateTime.tryParse(payload.day);
    return Padding(key:ValueKey('peer-entry:${row.id}:${row.revision}'),padding:const EdgeInsets.only(top:8),
      child:Panel(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('Do meu par',style:Theme.of(context).textTheme.labelMedium),
        const SizedBox(height:4),
        Text(payload.title,style:Theme.of(context).textTheme.titleMedium),
        if(day!=null)Text(MaterialLocalizations.of(context).formatShortDate(day)),
        if(payload.category==SharedCategory.gift)
          GiftDetails(note:payload.note,title:payload.title,fromPeer:true,received:payload.done)
        else if(payload.note.isNotEmpty)Padding(padding:const EdgeInsets.only(top:5),child:Text(payload.note)),
        if(payload.done&&(payload.category==SharedCategory.plan||payload.category==SharedCategory.list))
          const Text('Concluído pelo meu par'),
        if(payload.category==SharedCategory.memory)
          partnerReactionControls(memoryReactionKey(row.id), 'memória do meu par'),
      ])));
  }

  Widget entryGroup(ItemKind kind, {ListCategory? category}) {
    final sharedCategory=itemCategory(kind);
    final feedback=<String,List<SharedEntryPayload>>{};
    final peerRows=visiblePeerRows(sharedCategory).where((row) {
      if(row.isMemoryReaction){
        if(row.subject.startsWith('entry:')){
          (feedback[row.subject]??=[]).add(row.payload as SharedEntryPayload);
        }
        return false;
      }
      final payload=row.payload;
      return payload is SharedEntryPayload&&(category==null||payload.listCategory==category.name);
    }).toList()..sort((a,b){
      final left=a.payload as SharedEntryPayload,right=b.payload as SharedEntryPayload;
      final date=right.day.compareTo(left.day);
      return date!=0?date:a.id.compareTo(b.id);
    });
    final entries = data.entries
        .where(
          (e) => e.kind == kind && (category == null || e.category == category),
        )
        .toList()
        .reversed;
    return Column(
      key: ValueKey('entry-group:${kind.name}:${category?.name ?? ''}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Section(
          category?.label ??
              (kind == ItemKind.gift
                  ? 'Presentes desejados'
                  : kind == ItemKind.goal
                  ? 'Metas em comum'
                  : kind.label),
        ),

        if (kind == ItemKind.memory)
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: localMutationBlocked?null:() => editEntry(kind),
              icon: const Icon(Icons.add),
              label: const Text('Adicionar memória'),
            ),
          )
        else
          FilledButton.tonalIcon(
            onPressed: localMutationBlocked?null:() => editEntry(kind, category: category),
            icon: const Icon(Icons.add),
            label: Text('Adicionar ${kind.singular}'),
          ),
        if(sharedEnabled&&(category==null||category==ListCategory.values.first))
          sharedDeliveryStatus(sharedCategory),
        for(final row in peerRows.take(20))peerEntryCard(row),
        if(peerRows.length>20)peerButton(sharedCategory,listCategory:category,label:'Ver todos os registros do meu par'),
        if(sharedEnabled&&peerRows.isEmpty&&(category==null||category==ListCategory.values.first)&&
            (sharedConnection?.grants[sharedCategory]?.received??0)>0&&peerResources[sharedCategory]==null)
          const Text('Atualizando os registros recebidos…'),
        if(peerRows.isNotEmpty&&entries.isNotEmpty)
          const Padding(padding:EdgeInsets.only(top:12),child:Section('Meus registros')),
        for (final entry in entries)
          Padding(
            key: ValueKey('entry:${entry.id}'),
            padding: const EdgeInsets.only(top: 8),
            child: Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (kind == ItemKind.memory)
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: colors.secondaryContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Center(child: Cats(data.cats, width: 112)),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (kind == ItemKind.goal || kind == ItemKind.list)
                        Checkbox(
                          value: entry.done,
                          semanticLabel: 'Concluído: ${entry.title}',
                          onChanged: localMutationBlocked
                              ? null
                              : (checked) => toggleEntry(entry,checked??false),
                        ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            entry.title,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ),
                      PopupMenuButton<String>(
                        enabled:!localMutationBlocked,
                        tooltip: 'Opções de ${entry.title}',
                        onSelected: (value) async {
                          if (value == 'edit') {
                            await editEntry(kind, entry: entry);
                          } else {
                            await removeLocalItem(
                              (d)=>LocalShareSelection.entry(d,entry.id),'Remover “${entry.title}”?',
                              ()=>widget.save((d)=>d.entries.removeWhere((e)=>e.id==entry.id)),
                            );
                          }
                        },
                        itemBuilder: (context) => [
                          const PopupMenuItem(
                            value: 'edit',
                            child: Text('Editar'),
                          ),
                          PopupMenuItem(
                            value: 'remove',
                            child: Text(
                              'Remover',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if(kind == ItemKind.gift)
                        GiftCheck(done:entry.done,title:entry.title,
                          onTap:localMutationBlocked?null:()=>toggleEntry(entry,!entry.done)),
                    ],
                  ),
                  if (entry.date.isNotEmpty)
                    Text(
                      MaterialLocalizations.of(
                        context,
                      ).formatShortDate(DateTime.parse(entry.date)),
                    ),
                  if (kind == ItemKind.gift)
                    GiftDetails(note:entry.note,title:entry.title,received:entry.done)
                  else if (entry.note.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(entry.note),
                    ),
                  if(kind==ItemKind.memory && feedback.containsKey('entry:${entry.id}'))
                    memoryFeedback(feedback['entry:${entry.id}']!),
                ],
              ),
            ),
          ),

      ],
    );
  }

  bool unchangedEntry(Entry previous) => data.entries.any((e)=>e.id==previous.id&&
    e.kind==previous.kind&&e.title==previous.title&&e.note==previous.note&&e.date==previous.date&&
    e.done==previous.done&&e.category==previous.category);

  Future<void> toggleEntry(Entry entry,bool done) async {
    if(localMutationBlocked)return;
    if(!await reserveForLocalSave(itemCategory(entry.kind),'entry:${entry.id}'))return;
    if(!mounted||!unchangedEntry(entry))return;
    await widget.save((d){
      final index=d.entries.indexWhere((e)=>e.id==entry.id);
      if(index>=0)d.entries[index]=Entry(entry.id,entry.kind,entry.title,entry.note,entry.date,done:done,category:entry.category);
    });
  }

  Future<void> editEntry(
    ItemKind kind, {
    Entry? entry,
    ListCategory? category,
  }) async {
    if(localMutationBlocked)return;
    await edit(
      heading: '${entry == null ? 'Adicionar' : 'Editar'} ${kind.singular}',
      label: kind == ItemKind.gift ? 'Presente desejado' : 'Título',
      limit: 160,
      action: 'Salvar',
      initial: entry?.title ?? '',
      note: entry?.note ?? '',
      isGift: kind == ItemKind.gift,
      date: entry?.date ?? (kind == ItemKind.memory ? dayKey(now) : ''),
      withDate: kind == ItemKind.goal || kind == ItemKind.memory,
      commit: (title, note, date) async {
        final expectedNext=data.nextId;
        final sourceId=entry?.id??'local-$expectedNext';
        if(!await reserveForLocalSave(itemCategory(kind),'entry:$sourceId'))return false;
        if(!mounted||(entry==null?data.nextId!=expectedNext:!unchangedEntry(entry)))return false;
        return widget.save((d) {
        final item = Entry(
          entry?.id ?? d.newId(),
          kind,
          title,
          note,
          date,
          done: entry?.done ?? false,
          category: entry?.category ?? category ?? ListCategory.general,
        );
        final index = d.entries.indexWhere((e) => e.id == item.id);
        if (index == -1) {
          d.entries.add(item);
        } else {
          d.entries[index] = item;
        }
      }, inlineError: true);
      },
    );
  }

  Future<void> chooseCats() async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          shrinkWrap: true,
          children: [
            const Section('Nossos gatinhos'),
            Center(child: Cats(data.cats, width: 168)),
            const Text('Escolham cores que combinem com vocês.'),
            for (final choice in _catChoices.entries)
              ListTile(
                leading: Cats(choice.key, width: 64),
                title: Text(choice.value),
                selected: data.cats == choice.key,
                trailing: data.cats == choice.key
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, choice.key),
              ),
          ],
        ),
      ),
    );
    if (chosen != null && mounted) await widget.save((d) => d.cats = chosen);
  }

  ButtonStyle get removeStyle => FilledButton.styleFrom(
    backgroundColor: colors.error,
    foregroundColor: colors.onError,
  );

  Future<bool> confirm(String title,{String? action,String? detail}) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content:detail==null?null:Text(detail),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              style: action==null?removeStyle:null,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action??'Remover'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> exportBackup() async {
    final vault = widget.vault;
    final notify = widget.notify;
    try {
      final code = await vault.recoveryCode();
      if (!mounted) return;
      bool recorded = false;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Código da cópia'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Guarde este código em um lugar seguro, separado do ZIP. Você precisará dele para abrir a cópia.',
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    code,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: recorded,
                    onChanged: (value) =>
                        setDialogState(() => recorded = value ?? false),
                    title: const Text('Guardei o código'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: recorded ? () => Navigator.pop(context, true) : null,
                child: const Text('Escolher onde salvar'),
              ),
            ],
          ),
        ),
      );
      if (approved != true || !mounted) return;
      final exported = await vault.export(code);
      notify(exported ? 'Cópia criptografada salva.' : 'Exportação cancelada.');
    } on PlatformException catch (error) {
      notify(error.message ?? 'Não foi possível exportar a cópia.');
    } catch (_) {
      notify('Não foi possível exportar a cópia.');
    }
  }

  Future<void> edit({
    required String heading,
    required String label,
    required int limit,
    required String action,
    required Future<bool> Function(String, String, String) commit,
    String? introduction,
    String initial = '',
    String? note,
    String date = '',
    EventSchedule? schedule,
    bool withDate = false,
    bool isGift = false,
  }) async {
    ScaffoldMessenger.of(context).clearSnackBars();
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => RecordEditor(
        heading: heading,
        label: label,
        limit: limit,
        action: action,
        introduction: introduction,
        initial: initial,
        note: note,
        date: date,
        schedule:schedule,
        withDate: withDate,
        isGift: isGift,
        now: now,
        commit: commit,
      ),
    );
    if (saved == true && mounted) widget.notify('Salvo neste aparelho.');
  }
}
