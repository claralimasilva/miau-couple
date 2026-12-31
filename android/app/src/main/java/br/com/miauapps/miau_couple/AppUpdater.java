package br.com.miauapps.miau_couple;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.provider.Settings;
import java.io.*;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import javax.net.ssl.HttpsURLConnection;
import org.json.JSONArray;
import org.json.JSONObject;

/** Checks GitHub releases, downloads the official APK with SHA-256 verification and progress, and launches install. */
final class AppUpdater {
    private static final String LATEST_URL = "https://api.github.com/repos/claralimasilva/miau-couple/releases/latest";
    private static final String DOWNLOAD_PREFIX = "https://github.com/claralimasilva/miau-couple/releases/download/";
    private static final long MAX_APK_BYTES = 200L * 1024L * 1024L;
    private static final int MAX_API_BYTES = 256 * 1024;
    private static final ExecutorService WORKER = Executors.newSingleThreadExecutor();

    private static volatile String phase = "idle";
    private static volatile long received = 0L;
    private static volatile long total = 0L;
    private static volatile String message = "";
    private static volatile String downloadedVersion = "";
    private static volatile AtomicBoolean activeCancel;

    private AppUpdater() {}

    static Map<String, Object> status() {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("phase", phase);
        out.put("received", received);
        out.put("total", total);
        out.put("message", message);
        out.put("version", downloadedVersion);
        return out;
    }

    static void cancel() {
        AtomicBoolean flag = activeCancel;
        if (flag != null) {
            flag.set(true);
        }
    }

    static Map<String, Object> checkLatest() throws Exception {
        HttpsURLConnection conn = openGet(LATEST_URL, "application/vnd.github+json", 10000, 15000, false);
        try {
            int code = conn.getResponseCode();
            if (code != 200) {
                throw new IOException("GitHub HTTP " + code);
            }
            byte[] body = readBounded(conn.getInputStream(), MAX_API_BYTES);
            JSONObject json = new JSONObject(new String(body, StandardCharsets.UTF_8));
            String tag = json.optString("tag_name", "");
            String notes = json.optString("body", "");
            String htmlUrl = json.optString("html_url", "");
            JSONArray assets = json.optJSONArray("assets");
            if (assets == null) {
                throw new IOException("Missing assets");
            }
            JSONObject apk = null;
            for (int i = 0; i < assets.length(); i++) {
                JSONObject item = assets.optJSONObject(i);
                if (item == null) continue;
                String name = item.optString("name", "");
                String url = item.optString("browser_download_url", "");
                if (name.endsWith(".apk") && url.startsWith(DOWNLOAD_PREFIX)) {
                    apk = item;
                    break;
                }
            }
            if (apk == null) {
                throw new IOException("No APK asset");
            }
            String digest = apk.optString("digest", "");
            String sha256 = digest.startsWith("sha256:") ? digest.substring("sha256:".length()).toLowerCase(Locale.ROOT) : "";
            if (!sha256.isEmpty() && !sha256.matches("[0-9a-f]{64}")) {
                sha256 = "";
            }
            Map<String, Object> result = new LinkedHashMap<>();
            result.put("tag", tag);
            result.put("notes", notes);
            result.put("htmlUrl", htmlUrl);
            result.put("assetName", apk.optString("name", "Miau-Duo.apk"));
            result.put("url", apk.getString("browser_download_url"));
            result.put("size", apk.optLong("size", 0L));
            result.put("sha256", sha256);
            return result;
        } finally {
            conn.disconnect();
        }
    }

    static synchronized void startDownload(Context context, String url, long expectedSize, String expectedSha256, String version) {
        if (!BuildConfig.MIAU_COUPLE_OFFICIAL) {
            phase = "error";
            message = "A instalação pelo app só está disponível na versão oficial do Miau Duo.";
            return;
        }
        if ("downloading".equals(phase) || "verifying".equals(phase)) {
            return;
        }
        if (url == null || !url.startsWith(DOWNLOAD_PREFIX)) {
            phase = "error";
            message = "Endereço de download inválido.";
            return;
        }
        final String cleanSha = expectedSha256 != null && expectedSha256.matches("[0-9a-fA-F]{64}")
            ? expectedSha256.toLowerCase(Locale.ROOT) : "";
        final AtomicBoolean cancelled = new AtomicBoolean(false);
        activeCancel = cancelled;
        phase = "downloading";
        received = 0L;
        total = Math.max(0L, expectedSize);
        message = "";
        downloadedVersion = version == null ? "" : version;

        final Context appContext = context.getApplicationContext();
        WORKER.execute(() -> downloadTask(appContext, url, expectedSize, cleanSha, cancelled));
    }

    private static void downloadTask(Context context, String initialUrl, long expectedSize, String expectedSha, AtomicBoolean cancelled) {
        File target = UpdateApkProvider.updateFile(context);
        File dir = target.getParentFile();
        File part = new File(dir, "update.apk.part");
        HttpsURLConnection conn = null;
        try {
            if (dir != null && !dir.exists() && !dir.mkdirs()) {
                throw new IOException("Cannot create updates dir");
            }
            if (part.exists() && !part.delete()) {
                throw new IOException("Cannot clear partial download");
            }
            conn = openFollowingHttpsRedirects(initialUrl, 3);
            int code = conn.getResponseCode();
            if (code != 200) {
                throw new IOException("Download HTTP " + code);
            }
            long contentLength = conn.getContentLengthLong();
            if (contentLength > MAX_APK_BYTES) {
                throw new IOException("APK too large");
            }
            if (contentLength > 0L) {
                total = contentLength;
            } else if (expectedSize > 0L) {
                total = expectedSize;
            }

            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            long count = 0L;
            byte[] buf = new byte[16 * 1024];
            try (InputStream in = conn.getInputStream();
                 FileOutputStream out = new FileOutputStream(part)) {
                for (int n; (n = in.read(buf)) != -1; ) {
                    if (cancelled.get()) {
                        throw new InterruptedException("Cancelled");
                    }
                    count += n;
                    if (count > MAX_APK_BYTES) {
                        throw new IOException("APK too large");
                    }
                    out.write(buf, 0, n);
                    digest.update(buf, 0, n);
                    received = count;
                }
                out.getFD().sync();
            }

            if (cancelled.get()) {
                throw new InterruptedException("Cancelled");
            }
            phase = "verifying";
            String actualSha = LanState.hex(digest.digest(), 32);
            if (!expectedSha.isEmpty() && !expectedSha.equals(actualSha)) {
                throw new IOException("SHA-256 mismatch");
            }
            if (target.exists() && !target.delete()) {
                throw new IOException("Cannot replace old APK");
            }
            if (!part.renameTo(target)) {
                throw new IOException("Cannot finalize APK");
            }
            phase = "ready";
            message = "";
        } catch (InterruptedException stop) {
            //noinspection ResultOfMethodCallIgnored
            part.delete();
            phase = "cancelled";
            message = "Download cancelado.";
        } catch (Exception failure) {
            //noinspection ResultOfMethodCallIgnored
            part.delete();
            phase = "error";
            message = "SHA-256 mismatch".equals(failure.getMessage())
                ? "O arquivo baixado não passou na verificação de segurança. Tente novamente."
                : "Não foi possível baixar a atualização. Confira sua internet e tente novamente.";
        } finally {
            if (conn != null) conn.disconnect();
            if (activeCancel == cancelled) activeCancel = null;
        }
    }

    static String install(Activity activity) {
        if (!BuildConfig.MIAU_COUPLE_OFFICIAL) {
            return "unavailable";
        }
        File file = UpdateApkProvider.updateFile(activity);
        if (!file.isFile()) {
            return "missing";
        }
        if (!activity.getPackageManager().canRequestPackageInstalls()) {
            Intent settings = new Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:" + activity.getPackageName())
            );
            activity.startActivity(settings);
            return "needs_permission";
        }
        Uri content = UpdateApkProvider.contentUri(activity.getPackageName());
        Intent install = new Intent(Intent.ACTION_VIEW)
            .setDataAndType(content, UpdateApkProvider.MIME)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
        activity.startActivity(install);
        return "launched";
    }

    private static HttpsURLConnection openFollowingHttpsRedirects(String url, int maxRedirects) throws IOException {
        String current = url;
        for (int i = 0; i <= maxRedirects; i++) {
            HttpsURLConnection conn = openGet(current, "application/octet-stream", 15000, 30000, false);
            int code = conn.getResponseCode();
            if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
                String next = conn.getHeaderField("Location");
                conn.disconnect();
                if (next == null || !next.startsWith("https://")) {
                    throw new IOException("Invalid redirect");
                }
                current = next;
                continue;
            }
            return conn;
        }
        throw new IOException("Too many redirects");
    }

    private static HttpsURLConnection openGet(String url, String accept, int connectMs, int readMs, boolean redirects) throws IOException {
        HttpsURLConnection conn = (HttpsURLConnection) URI.create(url).toURL().openConnection();
        conn.setConnectTimeout(connectMs);
        conn.setReadTimeout(readMs);
        conn.setInstanceFollowRedirects(redirects);
        conn.setUseCaches(false);
        conn.setRequestMethod("GET");
        conn.setRequestProperty("Accept", accept);
        conn.setRequestProperty("User-Agent", "MiauDuo-Android");
        return conn;
    }

    private static byte[] readBounded(InputStream in, int maxBytes) throws IOException {
        try (InputStream stream = in; ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            byte[] buf = new byte[4096];
            for (int n; (n = stream.read(buf)) != -1; ) {
                if (out.size() + n > maxBytes) {
                    throw new IOException("Response too large");
                }
                out.write(buf, 0, n);
            }
            return out.toByteArray();
        }
    }
}
