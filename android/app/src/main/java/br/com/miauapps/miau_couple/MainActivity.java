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
    private LanSession lan;
    private boolean lanForeground;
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
        super.onCreate(state);
    }

    @Override
    public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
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
                        if(BuildConfig.MIAU_COUPLE_SHARED_TEST)lan.drainAutomatic();
                        vault.save(call.arguments());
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
                if (!SharedBridge.legacyMethodAllowed(BuildConfig.MIAU_COUPLE_SHARED_TEST,call.method))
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
                    (!BuildConfig.MIAU_COUPLE_SHARED_TEST || !vault.isUnlocked() || !lanForeground))
                    throw new IllegalStateException("Shared channel unavailable");
                result.success(SharedBridge.dispatch(BuildConfig.MIAU_COUPLE_SHARED_TEST, call.method, call.arguments(), lan));
            } catch (Exception failure) {
                result.error("SHARED", "Compartilhamento indisponível. Confira o vínculo e a autorização.", null);
            }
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
            .setTitle("Desbloquear Miau Couple")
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
                            if(BuildConfig.MIAU_COUPLE_SHARED_TEST)lan.maybeAutoReconnect();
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
            .putExtra(Intent.EXTRA_TITLE, "Miau-Couple-backup.zip");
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

    private void lock() {
        lan.stop();
        stopScanner();
        if (scanPermission != null) { scanPermission.success(false); scanPermission = null; }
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
        lan.foreground(true);
    }

    @Override
    protected void onPause() {
        lanForeground = false;
        lan.foreground(false);
        stopScanner();
        super.onPause();
    }

    @Override
    protected void onStop() {
        visible = false;
        lock();
        super.onStop();
    }

    @Override
    protected void onDestroy() {
        if (authentication != null) authentication.cancel();
        lock();
        if (export != null) {
            Arrays.fill(export.archive(), (byte) 0);
            export = null;
        }
        lan.destroy();
        disk.shutdown();
        super.onDestroy();
    }
}
