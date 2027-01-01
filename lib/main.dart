// Keep the existing Material UI on the pinned Flutter 3.50.x SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'brand.dart';
import 'model.dart';
import 'lan_link.dart';
import 'couple_shell.dart';
import 'vault.dart';
import 'shared_link.dart';
import 'shared_model.dart';
import 'shared_resource_adapter.dart';

void main() => runApp(const MiauCouple());

ThemeData miauTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final ink = Color(dark ? 0xfff5e8f1 : 0xff4d3148);
  final pink = Color(dark ? 0xfff5afd0 : 0xff963566);
  final bg = Color(dark ? 0xff251d28 : 0xfffff8fb);
  final card = Color(dark ? 0xff322633 : 0xffffffff);
  final line = Color(dark ? 0xff72536b : 0xffecdce5);
  final soft = Color(dark ? 0xff592a45 : 0xfffce1ec);
  final lavender = Color(dark ? 0xff463651 : 0xffeee3f7);
  final scheme = ColorScheme.fromSeed(seedColor: pink, brightness: brightness)
      .copyWith(
        primary: pink,
        onPrimary: Color(dark ? 0xff461630 : 0xffffffff),
        onSurface: ink,
        onSurfaceVariant: Color(dark ? 0xffd9bfd2 : 0xff684f64),
        surface: card,
        outlineVariant: line,
        primaryContainer: soft,
        onPrimaryContainer: ink,
        secondaryContainer: lavender,
        onSecondaryContainer: ink,
      );
  final base = ThemeData(colorScheme: scheme, fontFamily: 'Nunito');
  return base.copyWith(
    scaffoldBackgroundColor: bg,
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      foregroundColor: ink,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        fontFamily: 'Quicksand',
        fontSize: 25,
        fontWeight: FontWeight.w700,
        color: ink,
      ),
    ),
    textTheme: base.textTheme.copyWith(
      titleLarge: TextStyle(
        fontFamily: 'Quicksand',
        color: ink,
        fontSize: 23,
        fontWeight: FontWeight.w700,
      ),
      titleMedium: TextStyle(
        fontFamily: 'Quicksand',
        color: ink,
        fontSize: 18,
        fontWeight: FontWeight.w700,
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
  );
}

class MiauCouple extends StatefulWidget {
  const MiauCouple({super.key, this.vault = constVault, this.clock, this.lan, this.shared});
  static const constVault = AndroidVault();
  final Vault vault;
  final LanLink? lan;
  final SharedLink? shared;
  final DateTime Function()? clock;

  @override
  State<MiauCouple> createState() => _MiauCoupleState();
}

class _MiauCoupleState extends State<MiauCouple> with WidgetsBindingObserver {
  CoupleData? data;
  String savedRaw='';
  bool busy = false;
  bool autoPrompted = false;
  bool backgrounded = false;
  bool locking = false;
  bool saving = false;
  ThemePreference themePreference = ThemePreference.system;
  int lastTab = 0;
  String? lockMessage;
  int generation = 0;
  var messenger = GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scheduleAutomaticUnlock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void scheduleAutomaticUnlock() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || autoPrompted || backgrounded || locking || data != null) {
        return;
      }
      autoPrompted = true;
      unlock();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      backgrounded = true;
      if (data != null) {
        autoPrompted = false;
        lock(fromBackground: true);
      } else if (busy) {
        // Never accept an unlock result delivered after the screen was hidden.
        generation++;
      }
    } else if (state == AppLifecycleState.resumed) {
      backgrounded = false;
      scheduleAutomaticUnlock();
    }
  }

  Future<void> lock({bool fromBackground = false}) async {
    if (locking) return;
    locking = true;
    // An explicit lock must not immediately open the prompt again.
    if (!fromBackground) autoPrompted = true;
    setState(() {
      generation++;
      messenger = GlobalKey<ScaffoldMessengerState>();
      data = null;
      savedRaw='';
      saving = false;
      lockMessage = null;
    });
    try {
      await widget.vault.lock();
    } on PlatformException {
      autoPrompted = true;
      if (mounted)
        setState(
          () => lockMessage = 'Feche o aplicativo para encerrar a sessão.',
        );
    } finally {
      locking = false;
      if (mounted) setState(() {});
      if (mounted && !backgrounded && !autoPrompted) {
        scheduleAutomaticUnlock();
      }
    }
  }

  Future<void> unlock() async {
    if (busy || locking || backgrounded || data != null) return;
    autoPrompted = true;
    final revision = generation;
    setState(() {
      busy = true;
      lockMessage = null;
    });
    try {
      final raw = await widget.vault.unlock();
      final opened = raw == null ? CoupleData.fresh() : CoupleData.decode(raw);
      if (!mounted || backgrounded || revision != generation) {
        await widget.vault.lock();
        return;
      }
      setState(() {
        generation++;
        messenger = GlobalKey<ScaffoldMessengerState>();
        data = opened;
        savedRaw=raw??'';
        themePreference = opened.themeMode;
      });
    } on PlatformException catch (error) {
      if (mounted && !backgrounded && revision == generation)
        setState(
          () => lockMessage = error.message ?? 'Tente desbloquear novamente.',
        );
    } catch (_) {
      await widget.vault.lock();
      if (mounted)
        setState(
          () => lockMessage =
              'Não foi possível abrir o cofre. Os dados foram preservados.',
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> save(
    void Function(CoupleData) update, {
    bool inlineError = false,
    String? explicitMoodDay,
  }) async {
    final current = data;
    if (current == null || saving) return false;
    final revision = generation;
    final candidate = CoupleData.decode(current.encode());
    update(candidate);
    setState(() => saving = true);
    try {
      final personal=candidate.encode();
      final expected=savedRaw;
      bool pendingIntent=false,localOnly=false,moodQueued=false;
      // Only the Android encrypted AtomicFile implementation can combine
      // a personal save with a write-ahead sharing intent. Test/other vault
      // implementations retain the local contract.
      if(widget.vault is AndroidVault) {
        final link=widget.shared??const SharedLink();
        SharedConnection? state;
        List<Map<String,Object>> changes=const [];
        bool stillCurrent()=>mounted&&!backgrounded&&revision==generation&&data==current;
        try {
          if((await link.capabilities()).enabled&&stillCurrent()) {
            state=await link.connection();
            if(state.ready&&stillCurrent()) {
              final currentTime=widget.clock?.call()??DateTime.now();
              final diff=explicitMoodDay==null?automaticDiff(current,candidate,state,currentTime):
                  explicitMoodPublication(candidate,state,explicitMoodDay,currentTime);
              changes=await prepareAutomaticItems(link,state,diff,current:stillCurrent);
            }
          }
        } catch (_) {
          // Preparation did not persist or send anything. A changed grant
          // must not prevent ordinary private use or broaden authorization.
          changes=const [];
          localOnly=true;
        }
        if(!stillCurrent())return false;
        if(changes.isNotEmpty&&state!=null) {
          // Once invoked, an ambiguous failure is never followed by a
          // second local write. Native may have committed the encrypted intent.
          pendingIntent=await link.saveAutomatic(state,newSharedBatchId(),expected,personal,changes,
            stillCurrent:stillCurrent);
          moodQueued=explicitMoodDay!=null;
        } else {
          await widget.vault.save(personal);
        }
      } else {
        await widget.vault.save(personal);
      }
      if (!mounted || revision != generation) return false;
      setState(() {
        data = candidate;
        savedRaw=personal;
        themePreference = candidate.themeMode;
      });
      if(pendingIntent)notify('Salvo no aparelho. A fila compartilhada será recuperada ao abrir o vínculo.');
      else if(localOnly)notify('Salvo neste aparelho. A autorização compartilhada não pôde ser confirmada.');
      else if(explicitMoodDay!=null)notify(moodQueued
          ? 'Humor salvo. O compartilhamento está autorizado.'
          : 'Humor salvo neste aparelho.');
      return true;
    } on PlatformException catch (error) {
      if (mounted && revision == generation) {
        if (error.code == 'SHARED_STORAGE_FULL') {
          notify('O armazenamento seguro da sincronização chegou ao limite. Seus registros foram preservados.');
        } else if (!inlineError) {
          notify('Não foi possível salvar. Os últimos dados salvos foram preservados.');
        }
      }
      return false;
    } catch (_) {
      if (mounted && revision == generation && !inlineError) {
        notify(
          'Não foi possível salvar. Os últimos dados salvos foram preservados.',
        );
      }
      return false;
    } finally {
      if (mounted && revision == generation) setState(() => saving = false);
    }
  }

  void notify(String message) {
    if (!mounted) return;
    if (data == null) {
      setState(() => lockMessage = message);
    } else {
      messenger.currentState
        ?..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, content: Text(message)),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = data;
    return MaterialApp(
      key: ValueKey(generation),
      scaffoldMessengerKey: messenger,
      debugShowCheckedModeBanner: false,
      title: appName,
      theme: miauTheme(Brightness.light),
      darkTheme: miauTheme(Brightness.dark),
      themeMode: switch (themePreference) {
        ThemePreference.light => ThemeMode.light,
        ThemePreference.dark => ThemeMode.dark,
        ThemePreference.system => ThemeMode.system,
      },
      locale: const Locale('pt', 'BR'),
      supportedLocales: const [Locale('pt', 'BR')],
      // Keep the existing pt-BR Material localization on Flutter 3.50.2.
      // ignore: deprecated_member_use
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: current == null
          ? Scaffold(
              body: SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Cats('rosa-lilas', width: 180),
                        const SizedBox(height: 20),
                        const Text(
                          appName,
                          style: TextStyle(
                            fontFamily: 'Quicksand',
                            fontSize: 30,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Abra seu cantinho com a biometria ou o bloqueio de tela do Android.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: busy || locking ? null : unlock,
                          icon: const Icon(Icons.lock_open_outlined),
                          label: Text(busy ? 'Desbloqueando…' : 'Desbloquear'),
                        ),
                        if (lockMessage case final String message)
                          Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(message, textAlign: TextAlign.center),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          : CoupleShell(
              data: current,
              saving: saving,
              save: save,
              saveMood: (update, day) => save(update, explicitMoodDay: day),
              lock: lock,
              vault: widget.vault,
              lan:
                  widget.lan ??
                  (widget.vault is AndroidVault
                      ? const AndroidLanLink()
                      : null),
              shared: widget.shared ?? (widget.vault is AndroidVault ? const SharedLink() : null),
              initialTab: lastTab,
              onTabChanged: (value) => lastTab = value,
              notify: notify,
              clock: widget.clock ?? DateTime.now,
            ),
    );
  }
}
