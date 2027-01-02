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

/** Foreground Wi-Fi pairing and opt-in handoff to the isolated background transport. */
final class LanSession implements SharedBridge.Session {
    private static final String KEY = "miau-couple-lan-identity-v1";
    private static final long INVITE_MS = 120_000;
    private LanPairing.Protocol activeProtocol = LanPairing.Protocol.LEGACY;
    private final Context context;
    private final VaultStorage vault;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private long serial;
    private boolean foreground;
    private LanPairing.Confirmation confirmation;
    private LanPairing.Invitation activeInvitation;
    private String phase = "offline", message = "", qr = "", matrix = "", code = "";
    private Socket activeSocket;
    private ServerSocket activeListener;
    private boolean automaticSession;
    private final SharedReconnect.Retry reconnectRetry=new SharedReconnect.Retry();
    private boolean reconcileNeeded=true;

    LanSession(Context context, VaultStorage vault) {
        this.context = context.getApplicationContext();
        this.vault = vault;
    }

    private long setupTicket;
    private boolean importPending,queuePending;

    private void endBackground(){endBackground(false);}
    private void endBackground(boolean forgetPush){
        setupTicket++;
        BackgroundService.end(context,forgetPush);
        queuePending=false;
    }

    private SharedJournal shareCurrentProfile(SharedJournal before,SharedJournal next){
        // Seed only the two displayed profile values at first mutual consent.
        // A revoked or previously edited value is never re-seeded.
        for(var c:new SharedJournal.Category[]{SharedJournal.Category.NAME,SharedJournal.Category.DATES}){
            if(before.mutuallyAllowed(c)||!next.mutuallyAllowed(c)||next.localConsent(c).number()!=1||
               next.remoteConsent(c).number()!=1||next.profileSeeded(c))continue;
            try{
                var saved=vault.pendingSnapshot();
                if(saved==null||saved.pending()!=null)continue;
                var json=new org.json.JSONObject(saved.personal());
                if(json.getInt("version")!=1)continue;
                if(c==SharedJournal.Category.DATES&&json.isNull("start"))continue;
                var fields=c==SharedJournal.Category.NAME?
                    java.util.List.of(json.getJSONObject("profile").getString("name").trim()):
                    java.util.List.of(json.getString("mode"),json.getString("start"),json.optString("wedding",""));
                next=next.seedCurrentProfile(java.util.List.of(
                    new SharedJournal.ProfileSeed(c,fields,next.currentProof(c,""))));
            }catch(Exception unavailable){/* Missing optional data stays local. */}
        }
        return next;
    }

    private void saveShared(SharedJournal next,String own)throws Exception{
        var s=BackgroundService.active;
        if(next.reconnectPaused())endBackground();
        if(BuildConfig.MIAU_COUPLE_SYNC){
            var before=vault.openShared(next.epoch(),own,next.peer());
            if(before.remoteConsent(SharedJournal.Category.ANSWER).number()==0)
                next=next.automaticAnswersOnFirstGrant();
            next=shareCurrentProfile(before,next);
        }
        if(s!=null)s.invalidate();
        if(BuildConfig.MIAU_COUPLE_SYNC)BackgroundService.invalidate(context);
        vault.saveShared(next,own);
        EventReminders.shared(context,next);
        if(s!=null&&s==BackgroundService.active){
            try{
                new BackgroundSync(context,vault,next,s.identity).prepare(s,next,null);
                queuePending=false;
            }catch(Exception failure){queuePending=true;}
        }
    }

    synchronized String backgroundStatus(String epoch,String peer,boolean stop)throws Exception{
        localShared(epoch,peer);
        if(stop)endBackground();
        var active=BackgroundService.active;
        if(active!=null&&active.replayStorageFull)return "storage";
        if(importPending)return BackgroundService.active==null?"import":"onImport";
        var s=BackgroundService.active;
        if(s==null)return vault.background(epoch,"relay",null)==null?"localOnly":"off";
        if(queuePending)return "pending";
        if(s.listenerUnavailable)return "network";
        if(s.offline)return "offline";
        return s.relay==null?"on":BackgroundService.pushStatus(context,s);
    }
    synchronized long startSetup(String epoch,String peer)throws Exception{
        if(localShared(epoch,peer).reconnectPaused()||BackgroundService.active!=null)
            throw new IOException("Unavailable");
        return ++setupTicket;
    }
    private synchronized SharedJournal checkSetup(long ticket,String epoch,String peer)throws Exception{
        if(ticket!=setupTicket)throw new IOException("Setup canceled");
        var journal=localShared(epoch,peer);
        if(journal.reconnectPaused())throw new IOException("Paused");
        return journal;
    }
    void enroll(long ticket,String epoch,String peer,String host)throws Exception{
        var sync=new BackgroundSync(context,vault,checkSetup(ticket,epoch,peer),identity());
        var session="internet".equals(host)?sync.internet():sync.enroll(host,()->checkSetup(ticket,epoch,peer));
        synchronized(this){
            sync.prepare(session,checkSetup(ticket,epoch,peer),null);
            queuePending=false;
            BackgroundService.begin(context,session);
            BackgroundService.remember(context,session.relay!=null?epoch:"");
        }
    }

    synchronized void restoreEventReminders(){
        try{
            if(foreground && vault.isUnlocked())
                EventReminders.shared(context,vault.readLan().sharedReady()?localShared():null);
        }catch(Exception unavailable){/* Keep the previous verified schedule until unlock. */}
    }

    synchronized void resumeInternet(){
        if(!BuildConfig.MIAU_COUPLE_SYNC||!foreground||!vault.isUnlocked()||
            BackgroundService.active!=null)return;
        try{
            if(!vault.readLan().sharedReady())return;
            var j=localShared();
            if(j.reconnectPaused()||!BackgroundService.remembered(context,j.epoch()))return;
            enroll(startSetup(j.epoch(),j.peer()),j.epoch(),j.peer(),"internet");
        }catch(Exception unavailable){queuePending=true;}
    }

    /** Re-enter an existing, explicitly enabled internet session after
     * unlock/resume. Retry durable local intents and preparation, independently
     * of receiving. Never re-pair or renew a revoked authorization. */
    synchronized void refreshBackground(){
        if(!BuildConfig.MIAU_COUPLE_SYNC||!foreground||!vault.isUnlocked())return;
        try{drainAutomatic();}catch(Exception preserved){/* Retry on the next refresh. */}
        resumeInternet();
        if(queuePending){
            try{
                var j=localShared();
                var s=BackgroundService.active;
                if(s!=null&&!j.reconnectPaused()&&
                   s.scope.equals(new BackgroundEnvelope.Scope(j.epoch(),j.own(),j.peer()))){
                    new BackgroundSync(context,vault,j,s.identity).prepare(s,j,null);
                    queuePending=false;
                }
            }catch(Exception preserved){/* Durable journal remains authoritative. */}
        }
        importBackground(); // A failed send/preparation must not block receive.
        BackgroundService.wake();
    }

    synchronized void importBackground(){
        if(!BuildConfig.MIAU_COUPLE_SYNC||!foreground||!vault.isUnlocked())return;
        try{
            if(!vault.readLan().sharedReady())return;
            var journal=localShared();
            if(journal.reconnectPaused())return;
            var sync=new BackgroundSync(context,vault,journal,identity());
            sync.drain(new BackgroundImport.Journal(){
                public void current(){requireAccess();}
                public SharedJournal read()throws Exception{return localShared(journal.epoch(),journal.peer());}
                public void commit(SharedJournal next)throws Exception{saveShared(next,journal.own());}
            },(envelope,receipt)->{
                if(envelope.equals(BackgroundService.latest(context))){
                    String target=envelope+"|"+receipt.category().name()+"|"+receipt.id();
                    vault.background(journal.epoch(),"notice",target.getBytes(java.nio.charset.StandardCharsets.UTF_8));
                }
            });
            importPending=false;
        }catch(Exception preserved){importPending=true;}
    }

    synchronized Map<String,String> noticeTarget(String epoch,String peer,String envelope)throws Exception{
        var journal=localShared(epoch,peer);
        byte[] bytes=vault.background(epoch,"notice",null);
        if(bytes==null)return null;
        String[] fields=new String(bytes,java.nio.charset.StandardCharsets.UTF_8).split("[|]");
        if(fields.length!=3||!fields[0].equals(envelope))return null;
        for(var row:journal.peerProjection()){
            if(row.category().name().equals(fields[1])&&row.id().equals(fields[2]))
                return Map.of("category",fields[1],"id",fields[2]);
        }
        return Map.of();
    }

    synchronized boolean hasActiveHostOffer() {
        return activeProtocol == LanPairing.Protocol.SHARED &&
            "offering".equals(phase) &&
            activeInvitation != null &&
            SystemClock.elapsedRealtime() < activeInvitation.deadline();
    }

    synchronized void foreground(boolean value) {
        if(value&&!foreground){reconnectRetry.reset();reconcileNeeded=true;}
        foreground = value;
        if (!value) {
            setupTicket++;
            if (!hasActiveHostOffer()) stop();
        }
        notifyAll();
    }

    synchronized void pauseForLock() {
        if (!hasActiveHostOffer()) {
            stop();
        }
        notifyAll();
    }

    synchronized void stop() {
        serial++;
        if (confirmation != null) confirmation.cancel();
        if (activeInvitation != null) activeInvitation.cancel();
        confirmation = null;
        activeInvitation = null;
        phase = "offline";
        activeProtocol = LanPairing.Protocol.LEGACY;
        automaticSession=false;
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

    private synchronized LanState state(long generation, LanPairing.Protocol protocol) throws Exception {
        current(generation);
        if (activeProtocol != protocol) throw new IOException("Changed connection protocol");
        return vault.pairForProtocol(protocol);
    }

    private synchronized void persistPair(long generation, String own, String peer, String epoch,
                                          LanPairing.Protocol protocol) throws Exception {
        current(generation);
        if (activeProtocol != protocol) throw new IOException("Changed connection protocol");
        // The v2 hook durably writes PENDING + exact encrypted journal + READY
        // before LanPairing can acknowledge. Legacy has a separate fail-closed gate.
        vault.confirmPair(protocol, own, peer, epoch);
        if(protocol==LanPairing.Protocol.SHARED && BuildConfig.MIAU_COUPLE_SYNC){
            var original=vault.openShared(epoch,own,peer);
            var defaults=original.pairingDefaults();
            if(defaults!=original)saveShared(defaults,own);
        }
        current(generation);
    }

    private synchronized LanState.Frame frame(long generation) throws Exception {
        return state(generation, LanPairing.Protocol.LEGACY).frame();
    }

    private synchronized void receive(long generation, LanState.Frame frame) throws Exception {
        current(generation);
        LanState previous = state(generation, LanPairing.Protocol.LEGACY);
        LanState next = previous.receive(frame, System.currentTimeMillis());
        if (!next.equals(previous)) vault.saveLan(next);
        // Only expose a newly received mood after its durable authenticated write.
        if (next.received() > previous.received()) message = "Humor recebido.";
    }

    synchronized Map<String, Object> status() throws Exception {
        requireAccess();
        LanState state = vault.readLan();
        Map<String, Object> result = new HashMap<>();
        boolean artifact = vault.hasSharedArtifact();
        boolean sharedTransport = activeProtocol == LanPairing.Protocol.SHARED;
        boolean legacyBlocked = state.sharedRequired() || artifact || sharedTransport;
        SharedPairPersistence.LegacyMood legacyMood = SharedPairPersistence.legacyMood(state, artifact, sharedTransport);
        result.put("phase", phase);
        result.put("message", legacyBlocked && message.isEmpty()
                ? "Vínculo compartilhado: o humor antigo não será sincronizado." : message);
        result.put("qr", qr);
        result.put("matrix", matrix);
        result.put("code", code);
        result.put("confirmationToken", confirmation == null ? "" : confirmation.display().token());
        result.put("paired", state.paired());
        // Legacy UI never treats pre-upgrade mood/ACK as current shared data.
        // The typed v2 projection is separate, currently not exposed to Flutter.
        result.put("pending", legacyMood.pending());
        result.put("peerMood", legacyMood.peerMood());
        result.put("receivedAt", legacyMood.receivedAt());
        result.put("receivedSequence", legacyMood.receivedSequence());
        return result;
    }

    synchronized void queueMood(String value) throws Exception {
        requireAccess();
        if (!SharedBridge.legacyMethodAllowed(BuildConfig.MIAU_COUPLE_SYNC,"shareMood") ||
                activeProtocol == LanPairing.Protocol.SHARED) throw new IOException("Use shared mood consent");
        vault.saveLan(vault.pairForProtocol(LanPairing.Protocol.LEGACY).queue(value));
        message = "Humor salvo para envio.";
    }

    synchronized void forget() throws Exception {
        requireAccess();
        stop();
        // For v2, a durable RETIRING marker clears the active pair before
        // authenticating/deleting its exact old journal. A crash cannot leave
        // an unidentified journal accessible to v1 or a fresh pairing.
        LanState previous = vault.readLan();
        String own = previous.sharedRequired() || vault.hasSharedArtifact()
                ? LanTls.fingerprint(identity().certificate()) : "";
        if(BuildConfig.MIAU_COUPLE_SYNC)endBackground(true);
        vault.forgetPair(own);
        EventReminders.shared(context,null);
        vault.deleteBackground(previous.epoch());
        message = "Vínculo e dados recebidos removidos neste aparelho.";
    }

    synchronized void confirm(String expectedProof) throws IOException {
        confirm(expectedProof, LanPairing.Protocol.LEGACY);
    }

    @Override public synchronized void confirmShared(String expectedProof) throws IOException {
        confirm(expectedProof, LanPairing.Protocol.SHARED);
    }

    private void confirm(String expectedProof, LanPairing.Protocol protocol) throws IOException {
        requireAccess();
        if (!SharedBridge.protocolAllowed(BuildConfig.MIAU_COUPLE_SYNC,protocol) || activeProtocol != protocol) throw new IOException("Changed connection protocol");
        if (!phase.equals("confirm") || confirmation == null || code.isEmpty())
            throw new IllegalStateException("No confirmation");
        // The exact token and code rendered by Flutter identify this local attempt.
        confirmation.confirm(expectedProof, SystemClock.elapsedRealtime());
        phase = "waiting";
        message = "Aguardando a confirmação da outra pessoa.";
    }

    synchronized void invite() throws Exception {
        invite(LanPairing.Protocol.LEGACY);
    }

    // Reserved for the future explicit v2 UI. The existing MethodChannel
    // never invokes these methods, so a legacy UI cannot silently enable v2.
    @Override public synchronized void inviteShared() throws Exception {
        startRemote(null);
    }

    private void invite(LanPairing.Protocol protocol) throws Exception {
        requireAccess();
        if(!SharedBridge.protocolAllowed(BuildConfig.MIAU_COUPLE_SYNC,protocol))
            throw new IOException("Wrong build protocol");
        vault.pairForProtocol(protocol); // Orphan/retired journal also blocks legacy.
        stop();
        activeProtocol = protocol;
        long generation = serial;
        phase = "starting";
        worker.execute(() -> run(generation, null, protocol));
    }

    synchronized void connect(String value) throws Exception {
        connect(value, LanPairing.Protocol.LEGACY);
    }

    @Override public synchronized void connectShared(String value) throws Exception {
        PairTunnel.Invite invitation;
        try{invitation=PairTunnel.Invite.parse(value);}
        catch(IllegalArgumentException invalid){throw new InvalidInvite("Gere um novo QR com a mesma versão do app nos dois celulares.");}
        startRemote(invitation);
    }

    private void startRemote(PairTunnel.Invite target)throws Exception{
        requireAccess();
        if(!BuildConfig.MIAU_COUPLE_SYNC)throw new IOException("Shared test only");
        LanState initial=vault.pairForProtocol(LanPairing.Protocol.SHARED);
        if(target!=null&&initial.paired()&&!initial.pin().equals(target.pin()))
            throw new InvalidInvite("Este celular já tem outro vínculo. Confira Conexão e privacidade.");
        stop();
        activeProtocol=LanPairing.Protocol.SHARED;
        phase="starting";
        message=target==null?"Preparando o convite…":"QR lido. Conectando pela internet…";
        long generation=serial;
        worker.execute(()->remotePair(generation,target));
    }

    private void remotePair(long generation,PairTunnel.Invite target){
        PairTunnel tunnel=null;
        boolean complete=false;
        try{
            boolean host=target==null;
            var protocol=LanPairing.Protocol.SHARED;
            LanState initial=state(generation,protocol);
            var identity=identity();
            String own=LanTls.fingerprint(identity.certificate());
            var invite=host?new PairTunnel.Invite(own,UUID.randomUUID().toString(),PairTunnel.token()):target;
            long deadline=SystemClock.elapsedRealtime()+INVITE_MS;
            tunnel=new PairTunnel(host,invite,identity,host?(initial.paired()?initial.pin():null):invite.pin(),
                InternetRelay::pairing,()->{
                    if(host){
                        awaitHostForeground(generation,deadline);
                    }else{
                        current(generation);
                    }
                    if(SystemClock.elapsedRealtime()>=deadline)throw new IOException("Expired QR");
                },host?600:350);
            tunnel.open();
            var gate=new LanPairing.Invitation(invite.id(),deadline);
            if(host)synchronized(this){
                current(generation);activeInvitation=gate;
                drawQr(invite.qr());
            }
            X509Certificate cert=tunnel.handshake();
            String peer=LanTls.fingerprint(cert);
            var in=tunnel.input();
            var out=tunnel.output();
            if(host)awaitHostForeground(generation,deadline);
            synchronized(this){
                current(generation);
                qr="";matrix="";
                pairingProgress(generation);
            }
            if(host){
                gate.claim(SystemClock.elapsedRealtime());
                LanPairing.server(in,out,gate,initial,own,peer,protocol,hooks(generation,own,protocol));
            }else{
                LanPairing.client(in,out,invite.id(),deadline,initial,own,peer,protocol,hooks(generation,own,protocol));
            }
            SharedJournal journal;
            synchronized(this){
                current(generation);
                phase="starting";code="";confirmation=null;
                message="Confirmações recebidas. Preparando a sincronização…";
                journal=localShared();
                setupTicket++;
                BackgroundService.suspendForRebind(context);
            }
            var sync=new BackgroundSync(context,vault,journal,identity);
            sync.bindInternet(cert,in,out,()->{
                synchronized(this){checkShared(generation,journal.epoch(),journal.peer());}
            },true);
            if(BuildConfig.MIAU_COUPLE_OFFICIAL){
                String incomingCap=sync.incomingCapOrNull();
                byte[] derived=BackgroundService.deriveIncomingCap(context);
                if(incomingCap!=null&&derived!=null&&incomingCap.equals(LanState.hex(derived,32))){
                    BackgroundService.bindPushWithRetry(
                        context,
                        tunnel.room(),
                        tunnel.actor(),
                        incomingCap,
                        BackgroundService.pushAuthHash(context),
                        BackgroundService.boxNonce(context)
                    );
                }
            }
            SharedExchange.bootstrap(in,out,sharedStore(generation,own,peer));
            complete=true;
            synchronized(this){
                current(generation);
                if((!initial.paired()||BackgroundService.remembered(context,journal.epoch()))&&!journal.reconnectPaused()){
                    BackgroundService.remember(context,journal.epoch());
                    resumeInternet();
                }
                connected(generation);
                // The temporary TLS tunnel ends here. The encrypted mailbox takes over.
                phase="offline";
                message=BackgroundService.active!=null?"Vínculo confirmado. Sincronização pela internet ativa.":
                    "Vínculo confirmado. Ative a sincronização pela internet para receber as novidades.";
            }
        }catch(Exception failure){
            synchronized(this){
                if(generation==serial){
                    phase="error";code="";matrix="";qr="";
                    confirmation=null;activeInvitation=null;
                    reconnectRetry.block();
                    String reason=String.valueOf(failure.getMessage());
                    message=switch(reason){
                        case "Expired QR","Confirmation closed","Pairing expired","Invitation closed" ->
                            "O convite expirou. Peça um novo QR ou link ao seu par.";
                        case "Used QR" ->
                            "Este convite já foi usado ou cancelado. Peça um novo QR ou link ao seu par.";
                        case "Old pairing","Wrong peer identity","Wrong epoch" ->
                            "Os vínculos não correspondem. Confira Conexão e privacidade nos dois celulares.";
                        default -> "Não foi possível concluir o vínculo pela internet. Confira a conexão dos dois celulares e gere outro QR.";
                    };
                    // If rebind failed, retain the consent and durable queue;
                    // a repeated confirmed QR converges both routing capabilities.
                    resumeInternet();
                }
            }
        }finally{
            if(!complete&&tunnel!=null)tunnel.cancel();
        }
    }

    private synchronized void awaitHostForeground(long generation,long deadline) throws IOException {
        while(generation==serial){
            long remaining=deadline-SystemClock.elapsedRealtime();
            if(remaining<=0)throw new IOException("Expired QR");
            if(foreground&&vault.isUnlocked())return;
            if(!"offering".equals(phase))throw new IOException("Session closed");
            try{wait(Math.min(remaining,500));}
            catch(InterruptedException stop){Thread.currentThread().interrupt();throw new IOException("Session closed");}
        }
        throw new IOException("Session closed");
    }

    static final class InvalidInvite extends IOException {
        InvalidInvite(String reason){super(reason);}
    }

    private void connect(String value, LanPairing.Protocol expected) throws Exception {
        requireAccess();
        if(!SharedBridge.protocolAllowed(BuildConfig.MIAU_COUPLE_SYNC,expected))
            throw new IOException("Wrong build protocol");
        Invitation invitation;
        try{invitation=Invitation.parse(value);}
        catch(Exception invalid){throw new InvalidInvite("Convite inválido. Gere um novo QR no outro celular.");}
        if (invitation.protocol() != expected)
            throw new InvalidInvite("Instale a mesma versão do app nos dois celulares e gere um novo QR.");
        LanState state = vault.pairForProtocol(expected);
        if (state.paired() && !state.pin().equals(invitation.pin()))
            throw new InvalidInvite("Este aparelho já está vinculado a outra instalação. Confira o vínculo nos dois celulares.");
        stop();
        activeProtocol = expected;
        long generation = serial;
        phase = "starting";
        message = "Convite lido. Procurando o outro celular no Wi-Fi…";
        worker.execute(() -> run(generation, invitation, expected));
    }

    private synchronized void pairingProgress(long generation)throws IOException {
        current(generation);
        phase="starting";
        message="Celular encontrado. Verificando a conexão segura…";
    }

    private void run(long generation, Invitation target, LanPairing.Protocol protocol) {
        try {
            if (target == null) server(generation, protocol);
            else client(generation, target);
        } catch (Exception failure) {
            synchronized (this) {
                if (generation == serial && foreground && vault.isUnlocked()) {
                    message = LanPairing.failureMessage(failure, phase);
                    if(!phase.equals("connected"))reconnectRetry.block();
                    phase = "error";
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
                    if (confirmation != null) confirmation.cancel();
                    if (activeInvitation != null) activeInvitation.cancel();
                    confirmation = null;
                    activeInvitation = null;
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

    private synchronized void offer(long generation, Invitation invitation, LanPairing.Invitation gate) throws Exception {
        current(generation);
        activeInvitation = gate;
        drawQr(invitation.encode());
    }

    private synchronized void drawQr(String value)throws Exception{
        qr = value;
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

    private synchronized LanPairing.Confirmation showCode(long generation, String value, long deadline) throws Exception {
        current(generation);
        if (confirmation != null) confirmation.cancel();
        confirmation = new LanPairing.Confirmation(value, deadline);
        qr = "";
        matrix = "";
        code = confirmation.display().code();
        phase = "confirm";
        message = "Compare o código nos dois aparelhos antes de confirmar.";
        return confirmation;
    }

    private LanPairing.Hooks hooks(long generation, String own, LanPairing.Protocol protocol) {
        return new LanPairing.Hooks() {
            @Override public long now() { return SystemClock.elapsedRealtime(); }
            @Override public void current() throws Exception { LanSession.this.current(generation); }
            @Override public void confirmHuman(String value, long deadline) throws Exception {
                LanPairing.Confirmation gate = showCode(generation, value, deadline);
                // Gate wait does not hold the session lock; stop can cancel it immediately.
                gate.await(SystemClock::elapsedRealtime);
                LanSession.this.current(generation);
            }
            @Override public void persist(String peer, String epoch) throws Exception {
                persistPair(generation, own, peer, epoch, protocol);
            }
        };
    }

    private void bindInternet(long generation,SSLSocket tls,DataInputStream in,
            DataOutputStream out,LanTls.Identity identity)throws Exception{
        if(!BuildConfig.MIAU_COUPLE_SYNC)return;
        SharedJournal journal;
        synchronized(this){current(generation);journal=localShared();}
        new BackgroundSync(context,vault,journal,identity).bindInternet(tls,in,out,()->{
            synchronized(this){checkShared(generation,journal.epoch(),journal.peer());}
        });
    }
    private synchronized void connected(long generation) throws Exception {
        current(generation);
        if (confirmation != null) confirmation.cancel();
        if (activeInvitation != null) activeInvitation.cancel();
        confirmation = null;
        activeInvitation = null;
        code = "";
        qr = "";
        matrix = "";
        phase = "connected";
        message = "Conectado pela rede Wi-Fi.";
    }

    private synchronized SharedExchange.Store sharedStore(long generation, String own, String peer) throws Exception {
        current(generation);
        LanState initial = vault.readLan();
        if (!initial.paired() || !initial.sharedReady() || !initial.sharedOwn().equals(own)
                || !initial.pin().equals(peer) || activeProtocol != LanPairing.Protocol.SHARED)
            throw new IOException("Shared transport not confirmed");
        String epoch = initial.epoch();
        // Marker and exact journal already durable at the pairing ACK.
        // Read it again; missing/corrupt READY state never gets recreated.
        vault.openShared(epoch, own, peer);
        return new SharedExchange.Store() {
            @Override public void current() throws Exception {
                synchronized (LanSession.this) {
                    checkShared(generation, epoch, peer);
                }
            }
            @Override public SharedJournal read() throws Exception {
                synchronized (LanSession.this) {
                    checkShared(generation, epoch, peer);
                    if(BuildConfig.MIAU_COUPLE_SYNC)drainAutomatic();
                    checkShared(generation, epoch, peer);
                    return vault.openShared(epoch, own, peer);
                }
            }
            @Override public <T> T edit(SharedExchange.Edit<T> edit) throws Exception {
                synchronized (LanSession.this) {
                    checkShared(generation, epoch, peer);
                    SharedJournal before = vault.openShared(epoch, own, peer);
                    SharedExchange.Transition<T> candidate = edit.apply(before);
                    checkShared(generation, epoch, peer);
                    if (candidate.next() != before) saveShared(candidate.next(), own);
                    // No receipt/result is returned before the exact durable state.
                    return candidate.result();
                }
            }
        };
    }

    private void checkShared(long generation, String epoch, String peer) throws Exception {
        current(generation);
        LanState state = vault.readLan();
        if (activeProtocol != LanPairing.Protocol.SHARED || !state.sharedReady()
                || !state.paired() || !state.pin().equals(peer) || !state.epoch().equals(epoch))
            throw new IOException("Shared session retired");
    }

    private SharedJournal localShared() throws Exception {
        requireAccess();
        LanState state = vault.readLan();
        if (!state.paired() || !state.sharedReady())
            throw new IOException("Shared pairing not initialized");
        return vault.openShared(state.epoch(), LanTls.fingerprint(identity().certificate()), state.pin());
    }

    // Future UI must capture this exact current pairing identity/epoch when it
    // displays a confirmation. The mutation rejects stale views/repaired devices.
    private SharedJournal localShared(String expectedEpoch, String expectedPeer) throws Exception {
        SharedJournal journal = localShared();
        if (!journal.epoch().equals(expectedEpoch) || !journal.peer().equals(expectedPeer))
            throw new IOException("Shared pairing changed");
        return journal;
    }

    @Override public synchronized SharedBridge.Connection sharedConnection() throws Exception {
        requireAccess();
        if(BuildConfig.MIAU_COUPLE_SYNC)maybeAutoReconnect();
        LanState state = vault.readLan();
        boolean orphan = !state.sharedRequired() && vault.hasSharedArtifact();
        boolean isShared = activeProtocol == LanPairing.Protocol.SHARED;
        return new SharedBridge.Connection(phase, message, isShared ? qr : "", isShared ? matrix : "",
            isShared ? code : "", isShared && confirmation != null ? confirmation.display().token() : "",
            isShared,
            orphan ? "ORPHAN" : state.sharedPhase().name(),
            state.epoch(), state.pin(), state.sharedReady() && !orphan);
    }

    @Override public synchronized void cancelShared() throws Exception {
        requireAccess();
        if (activeProtocol != LanPairing.Protocol.SHARED) {
            if (phase.equals("offline") || phase.equals("error")) return;
            throw new IOException("Wrong connection protocol");
        }
        if(vault.readLan().sharedReady())reconnectRetry.block();
        stop();
    }

    @Override public synchronized void forgetShared(String epoch, String peer) throws Exception {
        requireAccess();
        LanState state = vault.readLan();
        if (!state.epoch().equals(epoch) || !state.pin().equals(peer))
            throw new IOException("Shared pair changed");
        forget(); // same durable RETIRING state machine, including pending recovery
    }

    synchronized void syncAgenda(DeviceAgenda agenda,String method,Map<String,Object> args)throws Exception{
        var journal=sharedProjection();
        if(method.equals("incoming")||method.equals("sync")&&agenda.needsRead()||method.equals("disconnect")){
            boolean stop=method.equals("disconnect")||Boolean.FALSE.equals(args.get("enabled"));
            var next=method.equals("disconnect")?journal.reconcileGoogle(Map.of()):agenda.incoming(journal,args);
            requireAccess();
            if(next!=journal)saveShared(next,journal.own());
            if(stop)agenda.stopImport();
            journal=next;
        }
        if(method.equals("sync")||method.equals("mirror"))agenda.mirror(journal,args);
    }

    @Override public synchronized SharedJournal sharedProjection() throws Exception {
        if(BuildConfig.MIAU_COUPLE_SYNC)drainAutomatic();
        return localShared();
    }

    /** Recover a write-ahead intent from the same encrypted personal save.
     * Pair and proof are rechecked before any new outbound data. A definite
     * revocation drops only the pending sharing intent, never personal JSON.
     * Unknown/corrupt state is not treated as successful or absent.
     */
    synchronized void drainAutomatic() throws Exception {
        requireAccess();
        AutoSnapshot.State saved=vault.pendingSnapshot();
        if(saved==null||saved.pending()==null)return;
        var batch=saved.pending();
        LanState pair=vault.readLan();
        if(!pair.sharedReady()) {
            if(!pair.sharedRequired()&&!vault.hasSharedArtifact()) {
                vault.writeAutoSnapshot(new AutoSnapshot.State(saved.personal(),null));
                return;
            }
            throw new IOException("Pending automatic intent awaits exact pair recovery");
        }
        SharedJournal journal=localShared();
        var recovery=AutoSnapshot.recover(journal,batch);
        if(recovery.discarded()) {
            // Consent or scope was retired. Do not try to refresh the proof.
            vault.writeAutoSnapshot(new AutoSnapshot.State(saved.personal(),null));
            message="Registro pessoal preservado; autorização compartilhada mudou.";
            return;
        }
        if(recovery.next()!=journal) {
            if (recovery.fenceSession()) {
                // No stale in-flight frame can outlive a reveal change caused
                // by waiting creation/removal. Recovery also fences sockets.
                stop();
                reconnectRetry.restartIfActive();reconcileNeeded=true;
            }
            saveShared(recovery.next(),journal.own());
        }
        // Journal receipt is durable before removing the snapshot intent.
        // If this final save fails, replay will be exactly idempotent.
        vault.writeAutoSnapshot(new AutoSnapshot.State(saved.personal(),null));
    }

    private static String answerString(org.json.JSONObject row,String key,boolean optional)throws Exception {
        Object value=row.opt(key);
        if(optional&&(value==null||value==org.json.JSONObject.NULL))return "";
        if(!(value instanceof String text))throw new IOException("Invalid answer snapshot field");
        return text;
    }

    private static java.util.List<AutoSnapshot.AnswerRow> answerRows(String personal)throws Exception {
        if(personal.isEmpty())return java.util.List.of();
        var snapshot=new org.json.JSONObject(personal);
        if(snapshot.getInt("version")!=1)throw new IOException("Unexpected personal snapshot version");
        var answers=snapshot.getJSONArray("answers");
        java.util.List<AutoSnapshot.AnswerRow> rows=new java.util.ArrayList<>();
        for(int i=0;i<answers.length();i++) {
            var row=answers.getJSONObject(i);
            Object rawPeer=row.opt("peerQuestion");
            if(rawPeer!=null&&rawPeer!=org.json.JSONObject.NULL&&!(rawPeer instanceof Boolean))
                throw new IOException("Invalid peer answer marker");
            rows.add(new AutoSnapshot.AnswerRow(answerString(row,"localId",true),
                    answerString(row,"questionId",false),answerString(row,"question",false),
                    answerString(row,"text",false),answerString(row,"when",false),
                    Boolean.TRUE.equals(rawPeer),answerString(row,"questionPeer",true),
                    answerString(row,"questionEpoch",true)));
        }
        return rows;
    }

    static java.util.List<String> moodFields(String personal,String day)throws Exception{
        var snapshot=new org.json.JSONObject(personal);
        if(snapshot.getInt("version")!=1)throw new IOException("Unexpected personal snapshot version");
        String primary=snapshot.getJSONObject("moods").getString(day);
        var detailMap=snapshot.optJSONObject("moodDetails");
        var detail=detailMap==null?null:detailMap.optJSONObject(day);
        String extras="",note="",needs="";
        if(detail!=null){
            note=answerString(detail,"note",true);
            extras=moodList(detail.optJSONArray("extras"));
            needs=moodList(detail.optJSONArray("needs"));
        }
        return extras.isEmpty()&&note.isEmpty()&&needs.isEmpty()
            ?java.util.List.of(day,primary):java.util.List.of(day,primary,extras,note,needs);
    }
    private static String moodList(org.json.JSONArray array)throws Exception{
        if(array==null)return "";
        var values=new java.util.ArrayList<String>();
        for(int i=0;i<array.length();i++){
            Object value=array.get(i);
            if(!(value instanceof String text))throw new IOException("Invalid mood field");
            values.add(text);
        }
        return String.join(",",values);
    }

    @Override public synchronized Map<String,Object> saveAutomatic(String expected,String personal,
            SharedJournal.AutoBatch batch) throws Exception {
        requireAccess();
        if(!BuildConfig.MIAU_COUPLE_SYNC)throw new IOException("Shared v2 disabled");
        drainAutomatic();
        AutoSnapshot.State previous=vault.pendingSnapshot();
        if(!expected.equals(previous==null?"":previous.personal()))
            throw new IOException("Personal snapshot changed");
        SharedJournal current=localShared(batch.epoch(),batch.peer());
        // Verify answer CREATE/UPDATE/DELETE against BOTH actual local snapshots,
        // including IDs absent from a previously recognized catalog projection.
        // No historical migration/restoration can turn into a new intent.
        if(batch.changes().stream().anyMatch(item->item.category()==SharedJournal.Category.ANSWER))
            AutoSnapshot.verifyAnswerChanges(batch,answerRows(expected),answerRows(personal));
        // Validate all fields, current fence, historical exclusion and bounds
        // before the atomic personal+intent commit. No outbound write here.
        if(batch.changes().stream().anyMatch(item->item.kind()==SharedJournal.AutoKind.PUBLISH_MOOD)){
            String today=java.time.LocalDate.now().toString();
            AutoSnapshot.verifyMoodPublication(batch,today,moodFields(personal,today));
        }
        AutoSnapshot.preflight(current,previous,batch);
        vault.writeAutoSnapshot(new AutoSnapshot.State(personal,batch));
        EventReminders.personal(context,personal);
        try {
            drainAutomatic();
            maybeAutoReconnect();
            return Map.of("saved",true,"pendingIntent",false);
        } catch(Exception pending) {
            // Personal save is already durable. Do NOT tell Flutter it failed,
            // and never resend the raw personal snapshot. Retry recovery later.
            return Map.of("saved",true,"pendingIntent",true);
        }
    }

    @Override public synchronized void allowSharedCategories(String epoch, String peer,
            Map<SharedJournal.Category, SharedJournal.GrantSelection> selection) throws Exception {
        if (selection.isEmpty() || selection.size() > SharedJournal.Category.values().length)
            throw new IOException("Invalid consent selection");
        SharedJournal before = localShared(epoch, peer);
        SharedJournal next = before.allowSelection(selection);
        if (next == before) return;
        // Close the connection before changing grant generations. A data frame
        // already received by the other person cannot be recalled.
        stop();
        saveShared(next, before.own());
        reconnectRetry.restartIfActive();reconcileNeeded=true;maybeAutoReconnect();
    }

    @Override public synchronized void seedCurrentProfile(String epoch,String peer,
            java.util.List<SharedJournal.ProfileSeed> seeds)throws Exception {
        SharedJournal before=localShared(epoch,peer);
        AutoSnapshot.State saved=vault.pendingSnapshot();
        if(saved==null||saved.pending()!=null)throw new IOException("Current personal snapshot unavailable");
        var personal=new org.json.JSONObject(saved.personal());
        if(personal.getInt("version")!=1)throw new IOException("Unexpected personal snapshot version");
        String name="",mode="",start="",wedding="";
        // Read only the selected singleton values, never pronouns/gender/
        // orientation or any answer/calendar/memory history.
        if(seeds.stream().anyMatch(seed->seed.category()==SharedJournal.Category.NAME)) {
            var profile=personal.optJSONObject("profile");
            if(profile==null)throw new IOException("Current display name unavailable");
            name=answerString(profile,"name",false);
        }
        if(seeds.stream().anyMatch(seed->seed.category()==SharedJournal.Category.DATES)) {
            mode=answerString(personal,"mode",false);
            start=answerString(personal,"start",false);
            wedding=answerString(personal,"wedding",true);
        }
        AutoSnapshot.verifyProfileSeed(seeds,new AutoSnapshot.CurrentProfile(name,mode,start,wedding));
        SharedJournal next=before.seedCurrentProfile(seeds);
        if(next!=before) {
            saveShared(next,before.own());
            maybeAutoReconnect();
        }
    }

    @Override public synchronized void selectAutoAnswers(String epoch,String peer,SharedJournal.Version expected,
            long ownConsent,long peerConsent,boolean enabled)throws Exception {
        SharedJournal before=localShared(epoch,peer);
        SharedJournal next=before.selectAutoAnswers(expected,ownConsent,peerConsent,enabled);
        if(next==before)return;
        stop();
        saveShared(next,before.own());
        reconnectRetry.restartIfActive();reconcileNeeded=true;maybeAutoReconnect();
    }

    @Override public synchronized void allowSharedAnswer(String epoch, String peer, String authorScope, String stableId,
                                        String displayedPrompt, boolean enabled,long localConsent,long peerConsent,long localRevision,long peerRevision) throws Exception {
        SharedJournal before = localShared(epoch, peer);
        String reference = SharedJournal.answerSubject(authorScope, stableId, displayedPrompt);
        SharedJournal next = before.allowRevealSelection(reference, enabled,localConsent,peerConsent,localRevision,peerRevision);
        if (next == before) return;
        stop();
        saveShared(next, before.own());
        reconnectRetry.restartIfActive();reconcileNeeded=true;maybeAutoReconnect();
    }

    // The stable source reservation, local sharing intent, daily assignment and
    // outbox are encrypted by the same journal commit. No second queue or
    // CoupleData snapshot is passed to this native API.
    @Override public synchronized SharedJournal.SourceBinding reserveSharedSource(String epoch,String peer,
            SharedJournal.Category category,String source,String subject) throws Exception {
        SharedJournal before=localShared(epoch,peer);
        var reserved=before.reserveSource(category,source,subject);
        if (reserved.next()!=before) saveShared(reserved.next(),before.own());
        return reserved.binding();
    }

    @Override public synchronized void shareSharedSource(String epoch,String peer,String id,
            SharedJournal.Category category,String source,String subject,boolean deleted,java.util.List<String> fields,SharedJournal.Fence expected) throws Exception {
        SharedJournal before=localShared(epoch,peer);
        SharedJournal next=deleted?before.retireSource(id,category,source,subject,expected)
            :before.shareSource(id,category,source,subject,fields,expected);
        if (next!=before) {
            if(deleted&&category==SharedJournal.Category.ANSWER) {
                stop();reconnectRetry.restartIfActive();reconcileNeeded=true;
            }
            saveShared(next,before.own());
            if(deleted&&category==SharedJournal.Category.ANSWER)maybeAutoReconnect();
        }
    }

    @Override public synchronized SharedJournal.DailyAssignment assignSharedDaily(String epoch,String peer,
            String day,java.util.List<String> eligible,String digest) throws Exception {
        SharedJournal before=localShared(epoch,peer);
        var result=before.assignDaily(day,eligible,digest);
        if (result.next()!=before) saveShared(result.next(),before.own());
        return result.assignment();
    }

    @Override public synchronized void pauseReconnect(String epoch,String peer,boolean expected,boolean paused)throws Exception {
        SharedJournal before=localShared(epoch,peer);
        if(before.reconnectPaused()!=expected)throw new IOException("Reconnect preference changed");
        SharedJournal next=before.pauseReconnect(paused);
        if(next==before)return;
        stop();
        saveShared(next,before.own());
        reconnectRetry.reset();reconcileNeeded=true;
        if(!paused)maybeAutoReconnect();
    }

    /** Only a previously human-confirmed QR/mTLS connection establishes a
     * private endpoint. No endpoint advertised by an untrusted frame. */
    private synchronized void rememberEndpoint(long generation,String own,String peer,InetAddress address) {
        try {
            current(generation);
            if(activeProtocol!=LanPairing.Protocol.SHARED||!privateIp(address))return;
            SharedJournal before=localShared();
            if(!before.own().equals(own)||!before.peer().equals(peer))return;
            SharedJournal next=before.rememberReconnectHost(address.getHostAddress());
            if(next!=before)saveShared(next,own);
            reconnectRetry.reset();reconcileNeeded=true;
        } catch(Exception unavailable) {
            // Endpoint is optional; already confirmed QR sharing remains valid.
        }
    }

    synchronized void maybeAutoReconnect() {
        if(!BuildConfig.MIAU_COUPLE_SYNC||!foreground||!vault.isUnlocked()||
           !(phase.equals("offline")||phase.equals("error"))||
           !reconnectRetry.due(SystemClock.elapsedRealtime()))return;
        try {
            LanState pair=vault.readLan();
            if(!pair.sharedReady())return;
            SharedJournal journal=localShared();
            if(!SharedReconnect.needsReconciliation(journal,reconcileNeeded)||journal.reconnectHost().isEmpty())return;
            // Schedule before checking the network so an absent Wi-Fi/subnet
            // also observes capped monotonic backoff instead of one check/sec.
            reconnectRetry.attempted(SystemClock.elapsedRealtime());
            String host=journal.reconnectHost();
            if(!SharedReconnect.validPrivateHost(host))return;
            // Numeric IPv4 only; no service lookup, discovery, broadcast or scan.
            InetAddress destination=InetAddress.getByName(host);
            Wifi network=wifi(destination);
            if(!network.contains(destination))return;
            stop();
            automaticSession=true;
            activeProtocol=LanPairing.Protocol.SHARED;
            long generation=serial;
            phase="starting";message="Aguardando meu par na rede Wi-Fi.";
            String epoch=journal.epoch(),own=journal.own(),peer=journal.peer();
            worker.execute(()->runReconnect(generation,epoch,own,peer,destination));
        } catch(Exception unavailable) {
            // An absent network/storage read is retried only under the
            // foreground paired policy, not on every status poll.
            long now=SystemClock.elapsedRealtime();
            if(reconnectRetry.due(now))reconnectRetry.attempted(now);
        }
    }

    private void reconnectCurrent(long generation,String epoch,String own,String peer)throws Exception {
        synchronized(this) {
            checkShared(generation,epoch,peer);
            SharedJournal current=localShared(epoch,peer);
            if(!current.own().equals(own)||current.reconnectPaused()||!automaticSession)
                throw new IOException("Reconnect retired");
        }
    }

    private void runReconnect(long generation,String epoch,String own,String peer,InetAddress destination) {
        try {
            reconnectCurrent(generation,epoch,own,peer);
            Wifi network=wifi(destination);
            if(!network.contains(destination))throw new IOException("Reconnect subnet changed");
            LanTls.Identity identity=identity();
            if(!LanTls.fingerprint(identity.certificate()).equals(own))throw new SharedReconnect.AuthenticationFailure("Local identity changed");
            boolean server=SharedReconnect.serverRole(own,peer);
            if(server) {
                try(ServerSocket listener=new ServerSocket()) {
                    register(generation,listener);listener.setReuseAddress(true);
                    listener.bind(new InetSocketAddress(network.address(),SharedReconnect.PORT),1);
                    // Bound the wait so a Wi-Fi switch cannot leave an old
                    // listener stuck in accept forever. Lock/stop still closes
                    // it immediately. No discovery or public endpoint.
                    listener.setSoTimeout(15000);
                    int failures=0;
                    while(failures<3) {
                        reconnectCurrent(generation,epoch,own,peer);
                        Wifi activeNetwork=wifi();
                        if(!network.equals(activeNetwork)||!activeNetwork.contains(destination))
                            throw new IOException("Reconnect Wi-Fi changed");
                        Socket accepted;
                        try { accepted=listener.accept(); }
                        catch(java.net.SocketTimeoutException timeout) {
                            // A quiet accept is not a failed TLS exchange.
                            // Recheck the active Wi-Fi before waiting again.
                            continue;
                        }
                        try(Socket raw=accepted) {
                            register(generation,raw);
                            if(!network.contains(raw.getInetAddress())||!destination.equals(raw.getInetAddress()))
                                throw new SharedReconnect.AuthenticationFailure("Unexpected reconnect address");
                            exchangeReconnect(generation,epoch,own,peer,identity,raw,true);
                        } catch(Exception failure) {
                            reconnectCurrent(generation,epoch,own,peer);
                            if(SharedReconnect.authenticationFailure(failure))throw failure;
                            failures++;
                            synchronized(this){phase="starting";message="Aguardando meu par na rede Wi-Fi.";}
                        }
                    }
                }
            } else {
                try(Socket raw=network.network().getSocketFactory().createSocket()) {
                    register(generation,raw);raw.connect(new InetSocketAddress(destination,SharedReconnect.PORT),5000);
                    exchangeReconnect(generation,epoch,own,peer,identity,raw,false);
                }
            }
        } catch(Exception unavailable) {
            synchronized(this) {
                if(generation==serial&&foreground&&vault.isUnlocked()) {
                    phase="offline";
                    if(SharedReconnect.authenticationFailure(unavailable)) {
                        // A verified mismatch is not an offline retry. Keep
                        // personal data and block further automatic attempts.
                        reconnectRetry.block();
                        message="Não foi possível confirmar o aparelho conhecido. Confira o vínculo e o QR.";
                        try {
                            SharedJournal journal=localShared(epoch,peer);
                            if(journal.own().equals(own)&&!journal.reconnectPaused())
                                saveShared(journal.pauseReconnect(true),own);
                        } catch(Exception ignored) { /* transient block remains */ }
                    } else {
                        message="Meu par está indisponível no Wi-Fi. O registro continua salvo.";
                    }
                }
            }
        } finally {
            synchronized(this) {
                if(generation==serial){
                    close(activeSocket);close(activeListener);activeSocket=null;activeListener=null;
                    phase="offline";automaticSession=false;
                }
            }
        }
    }

    private void pauseRound(int quietRounds,long expected)throws InterruptedException{
        synchronized(vault.roundSignal){
            if(vault.sharedVersion==expected)vault.roundSignal.wait(quietRounds<6?1000:quietRounds<12?3000:6000);
        }
    }

    private void exchangeReconnect(long generation,String epoch,String own,String peer,
            LanTls.Identity identity,Socket raw,boolean server)throws Exception {
        reconnectCurrent(generation,epoch,own,peer);
        raw.setSoTimeout(5000);
        try(SSLSocket tls=LanTls.secure(raw,identity,peer,server)) {
            tls.setSoTimeout(5000);
            String observed=LanTls.peerPin(tls);
            DataInputStream in=new DataInputStream(tls.getInputStream());
            DataOutputStream out=new DataOutputStream(tls.getOutputStream());
            SharedReconnect.Current gate=()->reconnectCurrent(generation,epoch,own,peer);
            if(server)SharedReconnect.server(in,out,epoch,own,peer,observed,gate);
            else SharedReconnect.client(in,out,epoch,own,peer,observed,gate);
            gate.check();
            SharedExchange.Store store=sharedStore(generation,own,peer);
            connected(generation);tls.setSoTimeout(15000);
            int quietRounds=0;
            while(true) {
                gate.check();
                long previous=vault.sharedVersion;
                if(server)SharedExchange.serverRound(in,out,store);
                else SharedExchange.clientRound(in,out,store);
                synchronized(this) {
                    reconnectCurrent(generation,epoch,own,peer);
                    reconnectRetry.completedRound(SystemClock.elapsedRealtime());
                    reconcileNeeded=false;
                }
                if(!server){
                    quietRounds=previous==vault.sharedVersion?quietRounds+1:0;
                    pauseRound(quietRounds,vault.sharedVersion);
                }
            }
        }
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

    record Wifi(Network network, Inet4Address address, int prefix) {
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

    private Wifi wifi() throws IOException {return wifi(null);}

    // Android can expose multiple concurrent Wi-Fi networks and IPv4 addresses.
    // Only choose a route matching the private address authenticated by the QR.
    private Wifi wifi(InetAddress destination) throws IOException {
        ConnectivityManager manager = context.getSystemService(ConnectivityManager.class);
        if (manager == null) throw new IOException("No Wi-Fi");
        Network primary=manager.getActiveNetwork();
        Wifi selected=null;
        boolean found=false;
        for (Network network : manager.getAllNetworks()) {
            NetworkCapabilities caps = manager.getNetworkCapabilities(network);
            if (caps == null || !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue;
            var properties = manager.getLinkProperties(network);
            if (properties == null) continue;
            for (LinkAddress link : properties.getLinkAddresses()) {
                if (link.getAddress() instanceof Inet4Address ip && privateIp(ip) &&
                    link.getPrefixLength() >= 8 && link.getPrefixLength() <= 30) {
                    found=true;
                    Wifi candidate=new Wifi(network,ip,link.getPrefixLength());
                    if(destination!=null&&!candidate.contains(destination))continue;
                    if(selected==null||network.equals(primary)&&!selected.network().equals(primary)||
                        network.equals(selected.network())&&candidate.prefix()>selected.prefix())selected=candidate;
                }
            }
        }
        if(selected!=null)return selected;
        if(found)throw new IOException("Wrong Wi-Fi subnet");
        throw new IOException("No private Wi-Fi IPv4");
    }

    private record Invitation(Inet4Address address, int port, String pin, String id,
                              LanPairing.Protocol protocol) {
        String encode() {
            return protocol.wire + ":" + address.getHostAddress() + ":" + port + ":" + pin + ":" + id;
        }
        static Invitation parse(String value) throws Exception {
            if (value == null || value.length() > 200) throw new IOException("Invalid invitation");
            String[] p = value.split(":", -1);
            if (p.length != 5 || !LanState.validPin(p[3]) ||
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
            return new Invitation(address, port, p[3], p[4], LanPairing.Protocol.parse(p[0]));
        }
    }

    private void server(long generation, LanPairing.Protocol protocol) throws Exception {
        current(generation);
        Wifi wifi = wifi();
        LanTls.Identity identity = identity();
        String ownPin = LanTls.fingerprint(identity.certificate());
        LanState initial = state(generation, protocol);
        try (ServerSocket listener = new ServerSocket()) {
            register(generation, listener);
            listener.bind(new InetSocketAddress(wifi.address(), 0), 1);
            listener.setSoTimeout((int) INVITE_MS);
            Invitation invitation = new Invitation(wifi.address(), listener.getLocalPort(), ownPin, UUID.randomUUID().toString(), protocol);
            long deadline = SystemClock.elapsedRealtime() + INVITE_MS;
            LanPairing.Invitation gate = new LanPairing.Invitation(invitation.id(), deadline);
            offer(generation, invitation, gate);
            try (Socket raw = listener.accept()) {
                register(generation, raw);
                gate.claim(SystemClock.elapsedRealtime());
                synchronized (this) {
                    pairingProgress(generation);
                    qr = "";
                    matrix = "";
                }
                listener.close(); // Invitation is single use, even on rejection.
                if (!wifi.contains(raw.getInetAddress())) throw new IOException("Wrong subnet");
                try (SSLSocket tls = LanTls.secure(raw, identity, initial.paired() ? initial.pin() : null, true)) {
                    tls.setSoTimeout((int) INVITE_MS);
                    DataInputStream in = new DataInputStream(tls.getInputStream());
                    DataOutputStream out = new DataOutputStream(tls.getOutputStream());
                    String peer = LanTls.peerPin(tls);
                    LanPairing.server(in, out, gate, initial, ownPin, peer, protocol, hooks(generation, ownPin, protocol));
                    if(protocol==LanPairing.Protocol.SHARED)rememberEndpoint(generation,ownPin,peer,raw.getInetAddress());
                    SharedExchange.Store store = protocol == LanPairing.Protocol.SHARED
                        ? sharedStore(generation, ownPin, peer) : null;
                    if(store!=null)bindInternet(generation,tls,in,out,identity);
                    connected(generation);
                    tls.setSoTimeout(15000);
                    while (true) {
                        current(generation);
                        if (store != null) SharedExchange.serverRound(in, out, store);
                        else {
                            receive(generation, LanState.readFrame(in));
                            LanState.writeFrame(out, frame(generation));
                        }
                    }
                }
            }
        }
    }

    private void client(long generation, Invitation target) throws Exception {
        current(generation);
        Wifi wifi = wifi(target.address());
        if (!wifi.contains(target.address())) throw new IOException("Wrong Wi-Fi subnet");
        LanState initial = state(generation, target.protocol());
        if (initial.paired() && !initial.pin().equals(target.pin()))
            throw new IOException("Different paired device");
        LanTls.Identity identity = identity();
        String ownPin = LanTls.fingerprint(identity.certificate());
        try (Socket raw = wifi.network().getSocketFactory().createSocket()) {
            register(generation, raw);
            raw.bind(new InetSocketAddress(wifi.address(),0));
            raw.connect(new InetSocketAddress(target.address(), target.port()), 10000);
            pairingProgress(generation);
            try (SSLSocket tls = LanTls.secure(raw, identity, target.pin(), false)) {
                tls.setSoTimeout((int) INVITE_MS);
                DataInputStream in = new DataInputStream(tls.getInputStream());
                DataOutputStream out = new DataOutputStream(tls.getOutputStream());
                String peer = LanTls.peerPin(tls);
                LanPairing.client(in, out, target.id(), SystemClock.elapsedRealtime() + INVITE_MS,
                    initial, ownPin, peer, target.protocol(), hooks(generation, ownPin, target.protocol()));
                if(target.protocol()==LanPairing.Protocol.SHARED)rememberEndpoint(generation,ownPin,peer,raw.getInetAddress());
                SharedExchange.Store store = target.protocol() == LanPairing.Protocol.SHARED
                    ? sharedStore(generation, ownPin, peer) : null;
                if(store!=null)bindInternet(generation,tls,in,out,identity);
                connected(generation);
                tls.setSoTimeout(15000);
                int quietRounds=0;
                while (true) {
                    current(generation);
                    long previous=vault.sharedVersion;
                    if (store != null) SharedExchange.clientRound(in, out, store);
                    else {
                        LanState.writeFrame(out, frame(generation));
                        receive(generation, LanState.readFrame(in));
                    }
                    if(store==null)Thread.sleep(1500);
                    else{
                        quietRounds=previous==vault.sharedVersion?quietRounds+1:0;
                        pauseRound(quietRounds,vault.sharedVersion);
                    }
                }
            }
        }
    }
}
