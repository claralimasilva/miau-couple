package br.com.miauapps.miau_couple;

import android.Manifest;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.pm.PackageManager;
import android.content.Intent;
import android.hardware.biometrics.BiometricManager;
import android.hardware.biometrics.BiometricPrompt;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.provider.DocumentsContract;
import android.view.WindowManager;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.StandardMessageCodec;
import io.flutter.plugin.platform.PlatformView;
import io.flutter.plugin.platform.PlatformViewFactory;
import java.io.IOException;
import java.io.OutputStream;
import java.util.Arrays;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;

public class MainActivity extends FlutterActivity {
    private static final int CREATE_BACKUP = 5821;
    private static final int SCAN_QR_PERMISSION = 5822;
    private static final int AUTHENTICATORS =
        BiometricManager.Authenticators.BIOMETRIC_STRONG |
        BiometricManager.Authenticators.DEVICE_CREDENTIAL;
    private final ExecutorService disk = Executors.newSingleThreadExecutor();
    private VaultStorage vault;
    private boolean lanForeground;
    private DeviceAgenda agenda;
    private MethodChannel agendaChannel;
    private boolean observing;
    private final android.os.Handler agendaHandler=new android.os.Handler(android.os.Looper.getMainLooper());
    private final Runnable changed=()->{
        if(lanForeground&&vault.isUnlocked()&&agenda.selected()>=0&&agendaChannel!=null)
        {
            disk.execute(()->EventReminders.google(this,agenda.selected()));
            agendaChannel.invokeMethod("changed",null);
        }
    };
    private final android.database.ContentObserver observer=new android.database.ContentObserver(agendaHandler){
        @Override public void onChange(boolean self){
            agenda.invalidate();
            agendaHandler.removeCallbacks(changed);
            agendaHandler.postDelayed(changed,500);
        }
    };
    private void watchAgenda(boolean watch){
        if(observing==watch)return;
        try{
            if(watch)getContentResolver().registerContentObserver(android.provider.CalendarContract.CONTENT_URI,true,observer);
            else getContentResolver().unregisterContentObserver(observer);
            observing=watch;
        }catch(SecurityException ignored){}
        if(!watch)agendaHandler.removeCallbacks(changed);
    }
    private MethodChannel.Result calendarRequest;
    private boolean calendarAllowed(){
        return checkSelfPermission(Manifest.permission.READ_CALENDAR)==PackageManager.PERMISSION_GRANTED&&
               checkSelfPermission(Manifest.permission.WRITE_CALENDAR)==PackageManager.PERMISSION_GRANTED;
    }
    private LanSession lan;
    private final ExecutorService setup=Executors.newSingleThreadExecutor();
    private MethodChannel.Result notificationPermission;
    private boolean permissionsChecked,returningFromSettings;
    private long seenArrivals=-1;
    private String tapped;
    private boolean openCalendar;
    private String pendingInviteLink;
    private void captureTap(Intent intent){
        if(intent==null)return;
        if("br.com.miauapps.miau_couple.OPEN_CALENDAR".equals(intent.getAction())){
            openCalendar=true;
            intent.setAction(null);
            vault.sharedVersion++;
            return;
        }
        if(Intent.ACTION_VIEW.equals(intent.getAction())&&intent.getData()!=null){
            String raw=intent.getDataString();
            intent.setData(null);
            try{
                PairTunnel.Invite parsed=PairTunnel.Invite.parse(raw);
                pendingInviteLink=parsed.link();
                vault.sharedVersion++;
            }catch(IllegalArgumentException ignored){}
            return;
        }
        if(!"br.com.miauapps.OPEN_UPDATE".equals(intent.getAction()))return;
        String id=intent.getStringExtra("envelope");
        intent.removeExtra("envelope");
        if(id!=null&&LanState.validId(id)&&id.equals(BackgroundService.latest(this))){tapped=id;vault.sharedVersion++;}
    }
    @Override public void onNewIntent(Intent intent){
        super.onNewIntent(intent);
        captureTap(intent);
    }

    private void checkPermissions(){
        if(!BuildConfig.MIAU_COUPLE_SYNC||!lanForeground||permissionsChecked||
            !vault.isUnlocked()||isFinishing()||isDestroyed())return;
        permissionsChecked=true;
        var pending=new java.util.ArrayList<String>();
        var blocked=new java.util.ArrayList<String>();
        var prefs=getSharedPreferences("permission-requests",MODE_PRIVATE);
        var candidates=new java.util.LinkedHashMap<String,String>();
        if(getPackageManager().hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY))
            candidates.put(Manifest.permission.CAMERA,"Câmera para ler o QR");
        if(android.os.Build.VERSION.SDK_INT>=33)
            candidates.put(Manifest.permission.POST_NOTIFICATIONS,"Notificações de novidades");
        if(agenda.selected()>=0){
            candidates.put(Manifest.permission.READ_CALENDAR,"Ler a agenda conectada");
            candidates.put(Manifest.permission.WRITE_CALENDAR,"Salvar eventos na agenda");
        }
        for(var e:candidates.entrySet()){
            String permission=e.getKey();
            if(checkSelfPermission(permission)==PackageManager.PERMISSION_GRANTED)continue;
            if(prefs.getBoolean(permission,false)&&!shouldShowRequestPermissionRationale(permission)){
                blocked.add(e.getValue());
            }else pending.add(permission);
        }
        if(!pending.isEmpty()){
            var edit=prefs.edit();
            for(String permission:pending)edit.putBoolean(permission,true);
            edit.apply();
            requestPermissions(pending.toArray(new String[0]),5824);
            return;
        }
        BackgroundService.ensureChannel(this);
        EventReminders.ensureChannel(this);
        var nm=getSystemService(android.app.NotificationManager.class);
        var channel=nm.getNotificationChannel(BackgroundService.ALERT);
        if((!nm.areNotificationsEnabled()||channel!=null&&channel.getImportance()==0)&&
            !blocked.contains("Notificações de novidades"))blocked.add("Notificações de novidades");
        var events=nm.getNotificationChannel(EventReminders.CHANNEL);
        if(events!=null&&events.getImportance()==0)blocked.add("Eventos da agenda");
        if(!blocked.isEmpty()){
            new android.app.AlertDialog.Builder(this)
                .setTitle("Permissões desativadas")
                .setMessage(String.join("\n",blocked)+"\n\nVocê pode ativar nas configurações do Android.")
                .setNegativeButton("Agora não",null)
                .setPositiveButton("Abrir ajustes",(dialog,which)->{
                    returningFromSettings=true;
                    startActivity(new Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        android.net.Uri.parse("package:"+getPackageName())));
                }).show();
        }
    }

    // All callers enter on the main thread. One disk task at a time; an
    // arrival racing the task leaves a second request instead of being lost.
    private boolean inboxRefreshRunning, inboxRefreshRequested;
    private void requestForegroundSync(){
        if(!BuildConfig.MIAU_COUPLE_SYNC||!lanForeground||!vault.isUnlocked()||isDestroyed())return;
        inboxRefreshRequested=true;
        if(inboxRefreshRunning)return;
        inboxRefreshRunning=true;
        inboxRefreshRequested=false;
        disk.execute(()->{
            try{lan.refreshBackground();}
            finally{runOnUiThread(()->{
                inboxRefreshRunning=false;
                if(inboxRefreshRequested)requestForegroundSync();
            });}
        });
    }
    private final Runnable checkInbox=new Runnable(){
        @Override public void run(){
            if(!lanForeground||isDestroyed())return;
            if(vault.isUnlocked()){
                checkPermissions();
                long count=BackgroundService.arrivals.get();
                if(seenArrivals!=count){
                    seenArrivals=count;
                    requestForegroundSync();
                }
            }
        }
    };
    private final Runnable arrival=()->runOnUiThread(checkInbox);
    private CoupleQrView scanner;
    private int scannerId = -1;
    private String scannedQr;
    private MethodChannel.Result scanPermission;
    private boolean authenticating;
    private boolean visible;
    private CancellationSignal authentication;
    private String generatedCode;
    private Export export;

    private record Export(byte[] archive, MethodChannel.Result result) {}

    @Override
    protected void onCreate(Bundle state) {
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        vault = new VaultStorage(getNoBackupFilesDir());
        lan = new LanSession(this, vault);
        agenda=new DeviceAgenda(this);
        super.onCreate(state);
        captureTap(getIntent());
    }

    @Override
    public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(),"miau_duo/screen")
            .setMethodCallHandler((call,result)->{
                if(!vault.isUnlocked()||!lanForeground){result.error("LOCKED","Bloqueado",null);return;}
                if("calendar".equals(call.method)){result.success(openCalendar);openCalendar=false;return;}
                if("set".equals(call.method)&&call.arguments instanceof Boolean allow){
                    getSharedPreferences("device-privacy",MODE_PRIVATE).edit().putBoolean("screenshots",allow).apply();
                    applyScreenPrivacy();
                }else if(!"get".equals(call.method)){result.notImplemented();return;}
                result.success(screenshotsAllowed());
            });
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "miau_duo/gift")
            .setMethodCallHandler((call, result) -> {
                if (!"open".equals(call.method)) { result.notImplemented(); return; }
                if (!(call.arguments instanceof String link)) { result.success(false); return; }
                try {
                    android.net.Uri target = android.net.Uri.parse(link);
                    if (!("https".equals(target.getScheme()) || "http".equals(target.getScheme()))
                            || target.getHost() == null || target.getUserInfo() != null) {
                        result.success(false);
                        return;
                    }
                    startActivity(new Intent(Intent.ACTION_VIEW, target).addCategory(Intent.CATEGORY_BROWSABLE));
                    result.success(true);
                } catch (RuntimeException unavailable) {
                    result.success(false);
                }
            });
        if(BuildConfig.MIAU_COUPLE_SYNC)agendaChannel=new MethodChannel(engine.getDartExecutor().getBinaryMessenger(),
            "br.com.miauapps.miau_couple/agenda");
        if(agendaChannel!=null)agendaChannel.setMethodCallHandler((call,result)->{
            if(!vault.isUnlocked()||!lanForeground){result.error("LOCKED","Bloqueado",null);return;}
            if(call.method.equals("disconnect")){watchAgenda(false);disk.execute(()->{
                try{
                    if(agenda.importing())lan.syncAgenda(agenda,"disconnect",java.util.Map.of());
                }catch(Exception unavailable){ /* A retired pair has no active grant. */ }
                agenda.disconnect();EventReminders.google(this,-1);runOnUiThread(()->result.success(null));
            });return;}
            if(call.method.equals("sync")&&!agenda.enabled()){result.success(null);return;}
            if(call.method.equals("month")&&agenda.selected()<0){result.success(null);return;}
            if(call.method.equals("allow")){
                if(calendarAllowed()){result.success(true);return;}
                if(calendarRequest!=null){result.success(false);return;}
                calendarRequest=result;
                requestPermissions(new String[]{Manifest.permission.READ_CALENDAR,Manifest.permission.WRITE_CALENDAR},5825);
                return;
            }
            disk.execute(()->{
                try{
                    if(!vault.isUnlocked()||!lanForeground||!calendarAllowed())throw new IOException();
                    boolean sync=call.method.equals("sync")||call.method.equals("mirror")||call.method.equals("incoming");
                    if(sync){
                        lan.syncAgenda(agenda,call.method,call.arguments());
                    }
                    Object value=sync?null:agenda.run(call.method,call.arguments());
                    if(call.method.equals("select")||call.method.equals("month"))
                        EventReminders.google(this,agenda.selected());
                    runOnUiThread(()->{
                        if(vault.isUnlocked()&&lanForeground){
                            watchAgenda(agenda.selected()>=0);
                            result.success(value);
                        }
                        else result.error("LOCKED","Bloqueado",null);
                    });
                }catch(Exception failure){agenda.invalidate();runOnUiThread(()->result.error("AGENDA","Agenda indisponível",null));}
            });
        });
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(),
            "br.com.miauapps.miau_couple/vault").setMethodCallHandler((call, result) -> {
            try {
                switch (call.method) {
                    case "unlock" -> unlock(result);
                    case "lock" -> {
                        lock();
                        result.success(null);
                    }
                    case "save" -> {
                        if(BuildConfig.MIAU_COUPLE_SYNC)lan.drainAutomatic();
                        String personal=call.arguments();
                        vault.save(personal);
                        if(BuildConfig.MIAU_COUPLE_SYNC)EventReminders.personal(this,personal);
                        result.success(null);
                    }
                    case "recoveryCode" -> {
                        if (!vault.isUnlocked()) throw new IllegalStateException("Locked");
                        generatedCode = BackupArchive.recoveryCode();
                        result.success(generatedCode);
                    }
                    case "export" -> startExport(call.arguments(), result);
                    default -> result.notImplemented();
                }
            } catch (Exception failure) {
                result.error("VAULT", "Não foi possível concluir a operação no aparelho.", null);
            }
        });
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(),
            "br.com.miauapps.miau_couple/lan").setMethodCallHandler((call, result) -> {
            try {
                if (!vault.isUnlocked() || !lanForeground) throw new IllegalStateException("Locked");
                if (!SharedBridge.legacyMethodAllowed(BuildConfig.MIAU_COUPLE_SYNC,call.method))
                    throw new IllegalStateException("Legacy LAN disabled in shared test");
                switch (call.method) {
                    case "status" -> result.success(lan.status());
                    case "invite" -> { stopScanner(); lan.invite(); result.success(null); }
                    case "connect" -> { stopScanner(); lan.connect(call.arguments()); result.success(null); }
                    case "confirm" -> { lan.confirm(call.arguments()); result.success(null); }
                    case "cancel" -> { lan.stop(); stopScanner(); result.success(null); }
                    case "shareMood" -> { lan.queueMood(call.arguments()); result.success(null); }
                    case "forget" -> { lan.forget(); stopScanner(); result.success(null); }
                    case "requestCamera" -> requestCamera(result);
                    case "takeScan" -> {
                        String value = scannedQr;
                        scannedQr = null;
                        result.success(value);
                    }
                    default -> result.notImplemented();
                }
            } catch (Exception failure) {
                result.error("LAN", "Não foi possível concluir a ação. Confira o vínculo e tente novamente.", null);
            }
        });
        // Reserved typed v2 surface, OFF until the complete Flutter UI and
        // two-device Android QA are approved. No v2 method reads the vault
        // while the feature is disabled (capabilities is non-sensitive).
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(),
            "br.com.miauapps.miau_couple/shared-v2").setMethodCallHandler((call, result) -> {
            try {
                if (!call.method.equals("capabilities") &&
                    (!BuildConfig.MIAU_COUPLE_SYNC || !vault.isUnlocked() || !lanForeground))
                    throw new IllegalStateException("Shared channel unavailable");
                if("refreshInbox".equals(call.method)){
                    BackgroundService.wake();
                    requestForegroundSync();
                    result.success(null);
                    return;
                }
                if("version".equals(call.method)){result.success(vault.sharedVersion);return;}
                if("takePendingInvite".equals(call.method)){
                    String invite=pendingInviteLink;
                    pendingInviteLink=null;
                    result.success(invite);
                    return;
                }
                if("shareInviteLink".equals(call.method)){
                    String raw=call.argument("link");
                    PairTunnel.Invite parsed=PairTunnel.Invite.parse(raw);
                    Intent send=new Intent(Intent.ACTION_SEND);
                    send.setType("text/plain");
                    String appTitle=BuildConfig.MIAU_COUPLE_OFFICIAL ? "Miau Duo" : "Miau Couple";
                    send.putExtra(Intent.EXTRA_TEXT,
                        "Clique neste link para conectar comigo no "+appTitle+" (válido por 2 minutos):\n"+parsed.link());
                    startActivity(Intent.createChooser(send,"Enviar link de conexão"));
                    result.success(true);
                    return;
                }
                result.success(SharedBridge.dispatch(BuildConfig.MIAU_COUPLE_SYNC, call.method, call.arguments(), lan));
            } catch (LanSession.InvalidInvite invalid) {
                result.error("INVITE",invalid.getMessage(),null);
            } catch (SharedJournal.CapacityExceeded full) {
                result.error("SHARED_STORAGE_FULL","O armazenamento seguro da sincronização chegou ao limite. Seus registros foram preservados.",null);
            } catch (Exception failure) {
                result.error("SHARED", "Compartilhamento indisponível. Confira o vínculo e a autorização.", null);
            }
        });
        if(BuildConfig.MIAU_COUPLE_SYNC)new MethodChannel(
            engine.getDartExecutor().getBinaryMessenger(),"br.com.miauapps.miau_couple/updater")
            .setMethodCallHandler((call,result)->{
                try{
                    switch(call.method){
                        case "info" -> result.success(java.util.Map.of(
                            "versionName", BuildConfig.VERSION_NAME,
                            "versionCode", BuildConfig.VERSION_CODE,
                            "official", BuildConfig.MIAU_COUPLE_OFFICIAL));
                        case "status" -> result.success(AppUpdater.status());
                        case "cancel" -> { AppUpdater.cancel(); result.success(null); }
                        case "check" -> setup.execute(()->{
                            try{
                                var info=AppUpdater.checkLatest();
                                runOnUiThread(()->result.success(info));
                            }catch(Exception failure){
                                runOnUiThread(()->result.error("UPDATER","Não foi possível verificar atualizações agora.",null));
                            }
                        });
                        case "startDownload" -> {
                            String url=call.argument("url");
                            Number size=call.argument("size");
                            String sha=call.argument("sha256");
                            String version=call.argument("version");
                            AppUpdater.startDownload(this,url,size==null?0L:size.longValue(),sha,version);
                            result.success(AppUpdater.status());
                        }
                        case "install" -> result.success(AppUpdater.install(this));
                        default -> result.notImplemented();
                    }
                }catch(Exception failure){
                    result.error("UPDATER","Não foi possível concluir a atualização.",null);
                }
            });
        if(BuildConfig.MIAU_COUPLE_SYNC)new MethodChannel(
            engine.getDartExecutor().getBinaryMessenger(),"br.com.miauapps.miau_couple/background")
            .setMethodCallHandler((call,result)->{
                try{
                    if(!vault.isUnlocked()||!lanForeground)throw new IOException("Locked");
                    String epoch=call.argument("epoch"),peer=call.argument("peer");
                    if("notice".equals(call.method)){
                        if(tapped==null){result.success(null);return;}
                        var destination=lan.noticeTarget(epoch,peer,tapped);
                        if(destination!=null)tapped=null;
                        result.success(destination);
                        return;
                    }
                    String status=lan.backgroundStatus(epoch,peer,call.method.equals("stop"));
                    switch(call.method){
                        case "status","stop" -> result.success(status);
                        case "notificationSettings" -> {
                            var settings=new Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE,getPackageName());
                            startActivity(settings);
                            result.success(true);
                        }
                        case "permission" -> {
                            if(android.os.Build.VERSION.SDK_INT>=33&&
                               checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED){
                                if(notificationPermission!=null)throw new IOException("Pending");
                                notificationPermission=result;
                                requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},5823);
                            }else result.success(getSystemService(android.app.NotificationManager.class).areNotificationsEnabled());
                        }
                        case "start" -> {
                            String host=call.argument("host");
                            if(host==null||!(host.equals("internet")||host.isEmpty()))
                                throw new IOException("Choose a supported transport");
                            long ticket=lan.startSetup(epoch,peer);
                            setup.execute(()->{
                                try{
                                    lan.enroll(ticket,epoch,peer,host);
                                    runOnUiThread(()->result.success(true));
                                }catch(Exception failure){
                                    runOnUiThread(()->result.error("SETUP","Confira a rede e abra a conexão nos dois aparelhos.",null));
                                }
                            });
                        }
                        default -> result.notImplemented();
                    }
                }catch(Exception failure){result.error("BACKGROUND","Sessão indisponível.",null);}
            });
        engine.getPlatformViewsController().getRegistry().registerViewFactory(
            "miau-couple/qr-camera", new PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                @Override public PlatformView create(Context context, int id, Object args) {
                    stopScanner();
                    boolean allowed = vault.isUnlocked() && lanForeground &&
                        checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED;
                    scannerId = id;
                    scanner = new CoupleQrView(context, allowed, value -> {
                        if (scannerId == id && lanForeground && vault.isUnlocked()) scannedQr = value;
                    }, () -> {
                        if (scannerId == id) { scanner = null; scannerId = -1; scannedQr = null; }
                    });
                    return scanner;
                }
            });
    }

    private void requestCamera(MethodChannel.Result result) {
        if (scanPermission != null) { result.success(false); return; }
        if (!getPackageManager().hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
            result.success(false);
            return;
        }
        stopScanner();
        lan.stop();
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            result.success(true);
            return;
        }
        scanPermission = result;
        try {
            requestPermissions(new String[]{Manifest.permission.CAMERA}, SCAN_QR_PERMISSION);
        } catch (RuntimeException failure) {
            scanPermission = null;
            throw failure;
        }
    }

    @Override
    public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if(request==5825&&calendarRequest!=null){
            calendarRequest.success(calendarAllowed()&&vault.isUnlocked());
            calendarRequest=null;
            return;
        }
        if(request==5823&&notificationPermission!=null){
            notificationPermission.success(results.length==1&&results[0]==PackageManager.PERMISSION_GRANTED);
            notificationPermission=null;
            return;
        }
        if (request != SCAN_QR_PERMISSION || scanPermission == null) return;
        MethodChannel.Result pending = scanPermission;
        scanPermission = null;
        pending.success(vault.isUnlocked() && results.length == 1 &&
            results[0] == PackageManager.PERMISSION_GRANTED);
    }

    private void stopScanner() {
        scannerId = -1;
        scannedQr = null;
        if (scanner != null) { scanner.pause(); scanner = null; }
    }

    private void unlock(MethodChannel.Result result) throws Exception {
        if (authenticating || vault.isUnlocked()) {
            result.error("BUSY", "O cofre já está aberto ou sendo desbloqueado.", null);
            return;
        }
        if (!getSystemService(KeyguardManager.class).isDeviceSecure() ||
            getSystemService(BiometricManager.class).canAuthenticate(AUTHENTICATORS)
                != BiometricManager.BIOMETRIC_SUCCESS) {
            result.error("DEVICE_LOCK", "Configure um PIN, padrão ou senha no Android e tente novamente.", null);
            return;
        }
        VaultStorage.UnlockOperation operation = vault.prepareUnlock();
        BiometricPrompt prompt = new BiometricPrompt.Builder(this)
            .setTitle(BuildConfig.MIAU_COUPLE_OFFICIAL ? "Desbloquear Miau Duo" : "Desbloquear Miau Couple")
            .setAllowedAuthenticators(AUTHENTICATORS)
            .setConfirmationRequired(true)
            .build();
        authentication = new CancellationSignal();
        authenticating = true;
        try {
            prompt.authenticate(new BiometricPrompt.CryptoObject(operation.cipher()),
                authentication, getMainExecutor(), new BiometricPrompt.AuthenticationCallback() {
                    @Override
                    public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult auth) {
                        authenticating = false;
                        authentication = null;
                        try {
                            if (!visible || isFinishing() || isDestroyed() ||
                                auth.getCryptoObject() == null || auth.getCryptoObject().getCipher() == null) {
                                throw new IllegalStateException("Authentication unavailable");
                            }
                            String opened=vault.completeUnlock(operation, auth.getCryptoObject().getCipher());
                            if(BuildConfig.MIAU_COUPLE_SYNC){
                                getWindow().getDecorView().post(checkInbox);
                                EventReminders.personal(MainActivity.this,opened);
                                requestForegroundSync();
                                disk.execute(()->{
                                    lan.restoreEventReminders();
                                    EventReminders.google(MainActivity.this,agenda.selected());
                                    lan.maybeAutoReconnect();
                                });
                            }
                            applyScreenPrivacy();
                            result.success(opened);
                        } catch (Exception failure) {
                            lock();
                            result.error("UNREADABLE", "Não foi possível abrir os dados. O arquivo local foi preservado.", null);
                        }
                    }

                    @Override
                    public void onAuthenticationError(int errorCode, CharSequence error) {
                        authenticating = false;
                        authentication = null;
                        result.error("AUTH", "Desbloqueio interrompido. Toque para tentar novamente.", null);
                    }
                });
        } catch (RuntimeException failure) {
            authenticating = false;
            authentication = null;
            throw failure;
        }
    }

    private void startExport(String code, MethodChannel.Result result) throws Exception {
        if (export != null || !vault.isUnlocked() || generatedCode == null || !generatedCode.equals(code)) {
            result.error("EXPORT", "Gere um novo código para exportar.", null);
            return;
        }
        generatedCode = null;
        String snapshot;
        try {
            snapshot = vault.readForPersonalBackup();
        } catch (java.io.FileNotFoundException empty) {
            result.error("EMPTY", "Salve um registro antes de criar uma cópia.", null);
            return;
        }
        export = new Export(BackupArchive.encrypt(snapshot, code), result);
        Intent picker = new Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/zip")
            .putExtra(Intent.EXTRA_TITLE, BuildConfig.MIAU_COUPLE_OFFICIAL ? "Miau-Duo-backup.zip" : "Miau-Couple-backup.zip");
        try {
            startActivityForResult(picker, CREATE_BACKUP);
        } catch (RuntimeException failure) {
            Arrays.fill(export.archive(), (byte) 0);
            export = null;
            throw failure;
        }
    }

    @Override
    protected void onActivityResult(int request, int status, Intent data) {
        super.onActivityResult(request, status, data);
        if (request != CREATE_BACKUP || export == null) return;
        Export pending = export;
        export = null;
        if (status != RESULT_OK || data == null || data.getData() == null) {
            Arrays.fill(pending.archive(), (byte) 0);
            pending.result().success(false);
            return;
        }
        var destination = data.getData();
        disk.execute(() -> {
            try {
                try (OutputStream output = getContentResolver().openOutputStream(destination, "wt")) {
                    if (output == null) throw new IOException("No output");
                    output.write(pending.archive());
                    output.flush();
                }
                runOnUiThread(() -> pending.result().success(true));
            } catch (Exception failure) {
                try {
                    DocumentsContract.deleteDocument(getContentResolver(), destination);
                } catch (Exception ignored) {
                    // The destination may not support deletion. The attempted output is encrypted.
                }
                runOnUiThread(() -> pending.result().error("EXPORT", "A cópia não foi concluída.", null));
            } finally {
                Arrays.fill(pending.archive(), (byte) 0);
            }
        });
    }

    private boolean screenshotsAllowed() {
        return getSharedPreferences("device-privacy",MODE_PRIVATE).getBoolean("screenshots",false);
    }

    private void applyScreenPrivacy() {
        if(lanForeground && vault.isUnlocked() && screenshotsAllowed())
            getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
        else getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
    }

    private void lock() {
        lock(false);
    }

    private void lock(boolean forceStop) {
        if (forceStop) lan.stop();
        else lan.pauseForLock();
        stopScanner();
        if (scanPermission != null) { scanPermission.success(false); scanPermission = null; }
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        vault.lock();
        generatedCode = null;
    }

    @Override
    protected void onStart() {
        super.onStart();
        visible = true;
    }

    @Override
    protected void onResume() {
        super.onResume();
        lanForeground = true;
        applyScreenPrivacy();
        lan.foreground(true);
        BackgroundService.visible(true);
        if(BuildConfig.MIAU_COUPLE_SYNC){
            agenda.invalidate();
            if(vault.isUnlocked()&&agenda.selected()>=0){watchAgenda(true);agendaHandler.post(changed);}
            BackgroundService.onArrival=arrival;
            requestForegroundSync();
            getWindow().getDecorView().post(checkInbox);
            if (BuildConfig.MIAU_COUPLE_OFFICIAL) {
                try {
                    Class.forName("br.com.miauapps.miau_couple.MiauMessagingService")
                        .getDeclaredMethod("refreshToken", android.content.Context.class)
                        .invoke(null, this);
                } catch (ReflectiveOperationException ignored) {}
            }
        }
    }

    @Override
    protected void onPause() {
        if(BackgroundService.onArrival==arrival)BackgroundService.onArrival=null;
        getWindow().getDecorView().removeCallbacks(checkInbox);
        BackgroundService.visible(false);
        watchAgenda(false);
        lanForeground = false;
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        lan.foreground(false);
        stopScanner();
        super.onPause();
    }

    @Override
    protected void onStop() {
        visible = false;
        permissionsChecked=returningFromSettings;
        returningFromSettings=false;
        lock(false);
        super.onStop();
    }

    @Override
    protected void onDestroy() {
        if (authentication != null) authentication.cancel();
        lock(true);
        if (export != null) {
            Arrays.fill(export.archive(), (byte) 0);
            export = null;
        }
        lan.destroy();
        setup.shutdownNow();
        disk.shutdown();
        super.onDestroy();
    }
}
