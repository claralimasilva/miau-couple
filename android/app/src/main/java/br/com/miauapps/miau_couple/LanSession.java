package br.com.miauapps.miau_couple;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.SystemClock;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import com.google.zxing.BarcodeFormat;
import com.google.zxing.EncodeHintType;
import com.google.zxing.qrcode.QRCodeWriter;
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.security.spec.ECGenParameterSpec;
import java.util.Date;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import javax.net.ssl.SSLSocket;
import javax.security.auth.x500.X500Principal;

/** One foreground Wi-Fi session. No discovery, relay, background job or public endpoint. */
final class LanSession {
    private static final String KEY = "miau-couple-lan-identity-v1";
    private static final long INVITE_MS = 120_000;
    private static final String VERSION = "miau-couple-lan-v1";
    private final Context context;
    private final VaultStorage vault;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private long serial;
    private boolean foreground, accepted;
    private String phase = "offline", message = "", qr = "", matrix = "", code = "";
    private Socket activeSocket;
    private ServerSocket activeListener;

    LanSession(Context context, VaultStorage vault) {
        this.context = context.getApplicationContext();
        this.vault = vault;
    }

    synchronized void foreground(boolean value) {
        foreground = value;
        if (!value) stop();
    }

    synchronized void stop() {
        serial++;
        accepted = false;
        phase = "offline";
        message = "";
        qr = "";
        matrix = "";
        code = "";
        close(activeSocket);
        close(activeListener);
        activeSocket = null;
        activeListener = null;
        notifyAll();
    }

    synchronized void destroy() {
        stop();
        worker.shutdownNow();
    }

    private static void close(java.io.Closeable object) {
        if (object != null) try { object.close(); } catch (IOException ignored) {}
    }

    private void requireAccess() {
        if (!foreground || !vault.isUnlocked())
            throw new IllegalStateException("LAN session not available");
    }

    private synchronized void current(long generation) throws IOException {
        if (generation != serial || !foreground || !vault.isUnlocked())
            throw new IOException("Session closed");
    }

    private synchronized LanState state(long generation) throws Exception {
        current(generation);
        return vault.readLan();
    }

    private synchronized void persistPair(long generation, String peer, String epoch) throws Exception {
        current(generation);
        LanState state = vault.readLan();
        LanState next = state.pair(peer, epoch);
        if (!next.equals(state)) vault.saveLan(next);
    }

    private synchronized LanState.Frame frame(long generation) throws Exception {
        return state(generation).frame();
    }

    private synchronized void receive(long generation, LanState.Frame frame) throws Exception {
        current(generation);
        LanState previous = vault.readLan();
        LanState next = previous.receive(frame, System.currentTimeMillis());
        if (!next.equals(previous)) vault.saveLan(next);
        // Only expose a newly received mood after its durable authenticated write.
        if (next.received() > previous.received()) message = "Humor recebido.";
    }

    synchronized Map<String, Object> status() throws Exception {
        requireAccess();
        LanState state = vault.readLan();
        Map<String, Object> result = new HashMap<>();
        result.put("phase", phase);
        result.put("message", message);
        result.put("qr", qr);
        result.put("matrix", matrix);
        result.put("code", code);
        result.put("paired", state.paired());
        result.put("pending", state.pending() != 0);
        result.put("peerMood", state.peerMood());
        result.put("receivedAt", state.receivedAt());
        result.put("receivedSequence", state.received());
        return result;
    }

    synchronized void queueMood(String value) throws Exception {
        requireAccess();
        vault.saveLan(vault.readLan().queue(value));
        message = "Humor salvo para envio.";
    }

    synchronized void forget() throws Exception {
        requireAccess();
        stop();
        // Durable revocation. The retired epoch cannot be reused; the other
        // device must explicitly forget the old pairing before a fresh one.
        vault.saveLan(LanState.EMPTY);
        message = "Vínculo e humor recebido removidos neste aparelho.";
    }

    synchronized void confirm() {
        requireAccess();
        if (!phase.equals("confirm") || code.isEmpty()) throw new IllegalStateException("No confirmation");
        accepted = true;
        phase = "waiting";
        message = "Aguardando a confirmação da outra pessoa.";
        notifyAll();
    }

    synchronized void invite() throws Exception {
        requireAccess();
        vault.readLan(); // Fail closed if encrypted state cannot be opened.
        stop();
        long generation = serial;
        phase = "starting";
        worker.execute(() -> run(generation, null));
    }

    synchronized void connect(String value) throws Exception {
        requireAccess();
        Invitation invitation = Invitation.parse(value);
        LanState state = vault.readLan();
        if (state.paired() && !state.pin().equals(invitation.pin()))
            throw new IllegalArgumentException("Different paired device");
        stop();
        long generation = serial;
        phase = "starting";
        worker.execute(() -> run(generation, invitation));
    }

    private void run(long generation, Invitation target) {
        try {
            if (target == null) server(generation);
            else client(generation, target);
        } catch (Exception failure) {
            synchronized (this) {
                if (generation == serial && foreground && vault.isUnlocked()) {
                    phase = "error";
                    message = "Conexão encerrada. Confira o Wi-Fi, o vínculo e o código nos dois aparelhos.";
                }
            }
        } finally {
            synchronized (this) {
                if (generation == serial) {
                    close(activeSocket);
                    close(activeListener);
                    activeSocket = null;
                    activeListener = null;
                    qr = "";
                    matrix = "";
                    code = "";
                    accepted = false;
                    if (!phase.equals("error")) phase = "offline";
                }
            }
        }
    }

    private synchronized void register(long generation, Socket socket) throws IOException {
        try { current(generation); activeSocket = socket; }
        catch (IOException failure) { close(socket); throw failure; }
    }

    private synchronized void register(long generation, ServerSocket socket) throws IOException {
        try { current(generation); activeListener = socket; }
        catch (IOException failure) { close(socket); throw failure; }
    }

    private synchronized void offer(long generation, Invitation invitation) throws Exception {
        current(generation);
        qr = invitation.encode();
        var bits = new QRCodeWriter().encode(qr, BarcodeFormat.QR_CODE, 0, 0,
            Map.of(EncodeHintType.MARGIN, 4, EncodeHintType.ERROR_CORRECTION, ErrorCorrectionLevel.M));
        if (bits.getWidth() != bits.getHeight() || bits.getWidth() > 100)
            throw new IOException("QR size limit");
        StringBuilder pixels = new StringBuilder(bits.getWidth() * bits.getHeight());
        for (int y = 0; y < bits.getHeight(); y++)
            for (int x = 0; x < bits.getWidth(); x++) pixels.append(bits.get(x, y) ? '1' : '0');
        matrix = pixels.toString();
        phase = "offering";
        message = "Mostre este QR no outro aparelho. Válido por 2 minutos.";
    }

    private synchronized void showCode(long generation, String value) throws Exception {
        current(generation);
        qr = "";
        matrix = "";
        code = value;
        phase = "confirm";
        message = "Compare o código nos dois aparelhos antes de confirmar.";
    }

    private synchronized void awaitConfirmation(long generation, long deadline) throws Exception {
        while (!accepted) {
            current(generation);
            long remaining = deadline - SystemClock.elapsedRealtime();
            if (remaining <= 0) throw new IOException("Confirmation expired");
            wait(Math.min(remaining, 1000));
        }
        current(generation);
        if (SystemClock.elapsedRealtime() >= deadline) throw new IOException("Confirmation expired");
    }

    private synchronized void connected(long generation) throws Exception {
        current(generation);
        code = "";
        qr = "";
        matrix = "";
        phase = "connected";
        message = "Conectado pela rede Wi-Fi.";
    }

    private static LanTls.Identity identity() throws Exception {
        KeyStore keyStore = KeyStore.getInstance("AndroidKeyStore");
        keyStore.load(null);
        if (!keyStore.containsAlias(KEY)) {
            long today = System.currentTimeMillis();
            KeyPairGenerator generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore");
            generator.initialize(new KeyGenParameterSpec.Builder(KEY,
                KeyProperties.PURPOSE_SIGN | KeyProperties.PURPOSE_VERIFY)
                .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                // TLS providers may sign a digest they computed themselves.
                .setDigests(KeyProperties.DIGEST_NONE, KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_SHA384)
                .setCertificateSubject(new X500Principal("CN=Miau Couple LAN"))
                .setCertificateNotBefore(new Date(today - 86_400_000L))
                .setCertificateNotAfter(new Date(today + 315_360_000_000L))
                .setUserAuthenticationRequired(false)
                .build());
            generator.generateKeyPair();
        }
        // The private key never leaves AndroidKeyStore. Foreground and unlocked
        // vault gates are checked independently before every protocol action.
        return new LanTls.Identity((PrivateKey) keyStore.getKey(KEY, null),
            (X509Certificate) keyStore.getCertificate(KEY));
    }

    private record Wifi(Network network, Inet4Address address, int prefix) {
        boolean contains(InetAddress peer) {
            if (!(peer instanceof Inet4Address) || !privateIp(peer) || peer.equals(address)) return false;
            byte[] a = address.getAddress(), b = peer.getAddress();
            for (int i = 0; i < prefix; i++) {
                int mask = 128 >>> (i % 8);
                if ((a[i / 8] & mask) != (b[i / 8] & mask)) return false;
            }
            // Do not connect to a subnet network/broadcast address.
            boolean allZero = true, allOne = true;
            for (int i = prefix; i < 32; i++) {
                int bit = b[i / 8] & (128 >>> (i % 8));
                if (bit != 0) allZero = false; else allOne = false;
            }
            return !allZero && !allOne;
        }
    }

    private static boolean privateIp(InetAddress address) {
        if (!(address instanceof Inet4Address)) return false;
        byte[] b = address.getAddress();
        int a = b[0] & 255, second = b[1] & 255;
        return a == 10 || (a == 172 && second >= 16 && second <= 31) ||
            (a == 192 && second == 168);
    }

    private Wifi wifi() throws IOException {
        ConnectivityManager manager = context.getSystemService(ConnectivityManager.class);
        if (manager == null) throw new IOException("No Wi-Fi");
        for (Network network : manager.getAllNetworks()) {
            NetworkCapabilities caps = manager.getNetworkCapabilities(network);
            if (caps == null || !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue;
            var properties = manager.getLinkProperties(network);
            if (properties == null) continue;
            for (LinkAddress link : properties.getLinkAddresses()) {
                if (link.getAddress() instanceof Inet4Address ip && privateIp(ip) &&
                    link.getPrefixLength() >= 8 && link.getPrefixLength() <= 30)
                    return new Wifi(network, ip, link.getPrefixLength());
            }
        }
        throw new IOException("No private Wi-Fi IPv4");
    }

    private record Invitation(Inet4Address address, int port, String pin, String id) {
        String encode() {
            return VERSION + ":" + address.getHostAddress() + ":" + port + ":" + pin + ":" + id;
        }
        static Invitation parse(String value) throws Exception {
            if (value == null || value.length() > 200) throw new IOException("Invalid invitation");
            String[] p = value.split(":", -1);
            if (p.length != 5 || !p[0].equals(VERSION) || !LanState.validPin(p[3]) ||
                !LanState.validId(p[4]) || !p[2].matches("[0-9]{1,5}"))
                throw new IOException("Invalid invitation");
            int port = Integer.parseInt(p[2]);
            String[] octets = p[1].split("\\.", -1);
            if (port < 1024 || port > 65535 || octets.length != 4)
                throw new IOException("Invalid endpoint");
            byte[] ip = new byte[4];
            for (int i = 0; i < 4; i++) {
                if (!octets[i].matches("0|[1-9][0-9]{0,2}")) throw new IOException("Invalid address");
                int part = Integer.parseInt(octets[i]);
                if (part > 255) throw new IOException("Invalid address");
                ip[i] = (byte) part;
            }
            Inet4Address address = (Inet4Address) InetAddress.getByAddress(ip);
            if (!privateIp(address)) throw new IOException("Public address rejected");
            return new Invitation(address, port, p[3], p[4]);
        }
    }

    private void server(long generation) throws Exception {
        current(generation);
        Wifi wifi = wifi();
        LanTls.Identity identity = identity();
        String ownPin = LanTls.fingerprint(identity.certificate());
        LanState initial = state(generation);
        try (ServerSocket listener = new ServerSocket()) {
            register(generation, listener);
            listener.bind(new InetSocketAddress(wifi.address(), 0), 1);
            listener.setSoTimeout((int) INVITE_MS);
            Invitation invitation = new Invitation(wifi.address(), listener.getLocalPort(), ownPin, UUID.randomUUID().toString());
            long deadline = SystemClock.elapsedRealtime() + INVITE_MS;
            offer(generation, invitation);
            try (Socket raw = listener.accept()) {
                register(generation, raw);
                synchronized (this) {
                    current(generation);
                    qr = "";
                    matrix = "";
                    phase = "starting";
                }
                listener.close(); // Invitation is single use, even on rejection.
                if (!wifi.contains(raw.getInetAddress())) throw new IOException("Wrong subnet");
                try (SSLSocket tls = LanTls.secure(raw, identity, initial.paired() ? initial.pin() : null, true)) {
                    tls.setSoTimeout((int) INVITE_MS);
                    DataInputStream in = new DataInputStream(tls.getInputStream());
                    DataOutputStream out = new DataOutputStream(tls.getOutputStream());
                    String peer = LanTls.peerPin(tls);
                    if (!LanState.readField(in).equals(VERSION) ||
                        !LanState.readField(in).equals(invitation.id()) ||
                        SystemClock.elapsedRealtime() >= deadline)
                        throw new IOException("Expired or wrong invitation");
                    String remoteEpoch = LanState.readField(in), clientNonce = LanState.readField(in);
                    if (!remoteEpoch.equals(initial.epoch()) ||
                        (initial.paired() && !initial.pin().equals(peer)))
                        throw new IOException("Old or different pairing");
                    String epoch = initial.paired() ? initial.epoch() : invitation.id();
                    String serverNonce = LanState.nonce();
                    LanState.writeField(out, VERSION);
                    LanState.writeField(out, epoch);
                    LanState.writeField(out, serverNonce);
                    out.flush();
                    showCode(generation, LanState.confirmationCode(ownPin, peer, invitation.id(), serverNonce, clientNonce));
                    awaitConfirmation(generation, deadline);
                    if (in.readUnsignedByte() != 1 || SystemClock.elapsedRealtime() >= deadline)
                        throw new IOException("Confirmation rejected");
                    out.writeByte(1);
                    out.flush();
                    if (in.readUnsignedByte() != 2 || SystemClock.elapsedRealtime() >= deadline)
                        throw new IOException("Pairing not committed");
                    persistPair(generation, peer, epoch);
                    out.writeByte(2);
                    out.flush();
                    connected(generation);
                    tls.setSoTimeout(15000);
                    while (true) {
                        receive(generation, LanState.readFrame(in));
                        LanState.writeFrame(out, frame(generation));
                    }
                }
            }
        }
    }

    private void client(long generation, Invitation target) throws Exception {
        current(generation);
        Wifi wifi = wifi();
        if (!wifi.contains(target.address())) throw new IOException("Wrong Wi-Fi subnet");
        LanState initial = state(generation);
        if (initial.paired() && !initial.pin().equals(target.pin()))
            throw new IOException("Different paired device");
        LanTls.Identity identity = identity();
        String ownPin = LanTls.fingerprint(identity.certificate());
        try (Socket raw = wifi.network().getSocketFactory().createSocket()) {
            register(generation, raw);
            raw.connect(new InetSocketAddress(target.address(), target.port()), 10000);
            try (SSLSocket tls = LanTls.secure(raw, identity, target.pin(), false)) {
                tls.setSoTimeout((int) INVITE_MS);
                DataInputStream in = new DataInputStream(tls.getInputStream());
                DataOutputStream out = new DataOutputStream(tls.getOutputStream());
                String peer = LanTls.peerPin(tls);
                String clientNonce = LanState.nonce();
                LanState.writeField(out, VERSION);
                LanState.writeField(out, target.id());
                LanState.writeField(out, initial.epoch());
                LanState.writeField(out, clientNonce);
                out.flush();
                if (!LanState.readField(in).equals(VERSION)) throw new IOException("Wrong protocol");
                String epoch = LanState.readField(in), serverNonce = LanState.readField(in);
                if (!epoch.equals(initial.paired() ? initial.epoch() : target.id()))
                    throw new IOException("Wrong epoch");
                long deadline = SystemClock.elapsedRealtime() + INVITE_MS;
                showCode(generation, LanState.confirmationCode(peer, ownPin, target.id(), serverNonce, clientNonce));
                awaitConfirmation(generation, deadline);
                out.writeByte(1);
                out.flush();
                if (in.readUnsignedByte() != 1 || SystemClock.elapsedRealtime() >= deadline)
                    throw new IOException("Confirmation rejected");
                persistPair(generation, peer, epoch);
                out.writeByte(2);
                out.flush();
                if (in.readUnsignedByte() != 2 || SystemClock.elapsedRealtime() >= deadline)
                    throw new IOException("Pairing not committed");
                connected(generation);
                tls.setSoTimeout(15000);
                while (true) {
                    LanState.writeFrame(out, frame(generation));
                    receive(generation, LanState.readFrame(in));
                    Thread.sleep(1500);
                }
            }
        }
    }
}
