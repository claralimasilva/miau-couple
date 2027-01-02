package br.com.miauapps.miau_couple;

import android.app.*;
import android.content.*;
import android.net.*;
import android.app.job.*;
import android.os.SystemClock;
import java.io.*;
import java.net.*;
import java.security.PublicKey;

import java.util.*;
import java.util.concurrent.*;

/** Bounded scheduled delivery and fast foreground sync. No vault reference, decryption key or record text. */
public final class BackgroundService extends JobService {
    static final int SETUP=47287, DELIVERY=47288;
    static final String ALERT="couple.arrival";
    static volatile Session active;
    static final java.util.concurrent.atomic.AtomicLong arrivals=new java.util.concurrent.atomic.AtomicLong();
    private static final int JOB=49302, JOB_NOW=49303;
    private static final ExecutorService pool=Executors.newCachedThreadPool();
    // Serialize token writes/clears so a pause cannot erase a registration
    // that belongs to a subsequently resumed session.
    private static final ExecutorService pushTokens=Executors.newSingleThreadExecutor();
    private static volatile boolean visible;
    private static volatile long until;
    private static volatile long generation;
    private volatile JobParameters job;
    private static boolean permitted(){return visible||SystemClock.elapsedRealtime()<until;}
    private static final Object window=new Object();
    static volatile Runnable onArrival;
    static void wake(){synchronized(window){window.notifyAll();}}
    static void scheduleNow(Context context,boolean highPriority){
        if(!BuildConfig.MIAU_COUPLE_SYNC)return;
        try{
            Context app=context.getApplicationContext();
            var scheduler=app.getSystemService(JobScheduler.class);
            // A content-free high-priority FCM wake is time-sensitive. Use
            // expedited quota when allowed, otherwise the existing bounded job.
            if(highPriority&&android.os.Build.VERSION.SDK_INT>=31){
                try{
                    var urgent=new JobInfo.Builder(JOB_NOW,new ComponentName(app,BackgroundService.class))
                        .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setExpedited(true).build();
                    if(scheduler.schedule(urgent)==JobScheduler.RESULT_SUCCESS)return;
                }catch(RuntimeException unavailable){/* fall back below */}
            }
            var info=new JobInfo.Builder(JOB_NOW,new ComponentName(app,BackgroundService.class))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .build();
            scheduler.schedule(info);
        }catch(RuntimeException ignored){}
    }
    static synchronized String pushAuth(Context context){
        var prefs=context.getSharedPreferences("delivery",MODE_PRIVATE);
        String existing=prefs.getString("push_auth","");
        if(existing.matches("[a-f0-9]{64}"))return existing;
        byte[] bytes=new byte[32];
        new java.security.SecureRandom().nextBytes(bytes);
        String generated=LanState.hex(bytes,32);
        if(!prefs.edit().putString("push_auth",generated).commit())return "";
        return generated;
    }
    private static byte[] hexToBytes(String hex){
        byte[] raw=new byte[hex.length()/2];
        for(int i=0;i<raw.length;i++)raw[i]=(byte)Integer.parseInt(hex.substring(i*2,i*2+2),16);
        return raw;
    }
    static String pushAuthHash(Context context){
        try{
            String auth=pushAuth(context);
            if(auth.length()!=64)return "";
            return LanState.hex(java.security.MessageDigest.getInstance("SHA-256")
                .digest(hexToBytes(auth)),32);
        }catch(Exception ignored){return "";}
    }
    static synchronized String boxNonce(Context context){
        var prefs=context.getSharedPreferences("delivery",MODE_PRIVATE);
        String existing=prefs.getString("box_nonce","");
        if(existing.matches("[a-f0-9]{64}"))return existing;
        byte[] bytes=new byte[32];
        new java.security.SecureRandom().nextBytes(bytes);
        String generated=LanState.hex(bytes,32);
        if(!prefs.edit().putString("box_nonce",generated).commit())return "";
        return generated;
    }
    static synchronized byte[] deriveIncomingCap(Context context){
        try{
            String authHash=pushAuthHash(context);
            String nonce=boxNonce(context);
            if(authHash.length()!=64||nonce.length()!=64)return null;
            var md=java.security.MessageDigest.getInstance("SHA-256");
            md.update("miau-box-v1:".getBytes(java.nio.charset.StandardCharsets.UTF_8));
            md.update(hexToBytes(authHash));
            md.update(hexToBytes(nonce));
            return md.digest();
        }catch(Exception ignored){return null;}
    }
    private static final ScheduledExecutorService bindScheduler=Executors.newSingleThreadScheduledExecutor();
    private static final java.util.concurrent.atomic.AtomicLong pushSessionEpoch=new java.util.concurrent.atomic.AtomicLong(1L);
    private static PushBindRetry pushRetry;
    private static synchronized PushBindRetry pushRetry(Context context){
        if(pushRetry!=null)return pushRetry;
        Context app=context.getApplicationContext();
        var prefs=app.getSharedPreferences("delivery",MODE_PRIVATE);
        PushBindRetry.Store store=new PushBindRetry.Store(){
            @Override public PushBindRetry.Pending load(){
                String cap=prefs.getString("pending_bind_cap","");
                if(cap.isEmpty())return null;
                return new PushBindRetry.Pending(
                    prefs.getString("pending_bind_pair_cap",""),
                    prefs.getString("pending_bind_pair_actor",""),
                    cap,
                    prefs.getString("pending_bind_auth_hash",""),
                    prefs.getString("pending_bind_nonce",""),
                    prefs.getInt("pending_bind_attempts",0),
                    prefs.getLong("pending_bind_next_ms",0L),
                    prefs.getLong("pending_bind_expires_ms",0L),
                    prefs.getLong("pending_bind_session",0L)
                );
            }
            @Override public void save(PushBindRetry.Pending p){
                prefs.edit()
                    .putString("pending_bind_pair_cap",p.pairCap())
                    .putString("pending_bind_pair_actor",p.pairActor())
                    .putString("pending_bind_cap",p.cap())
                    .putString("pending_bind_auth_hash",p.authHash())
                    .putString("pending_bind_nonce",p.boxNonce())
                    .putInt("pending_bind_attempts",p.attempts())
                    .putLong("pending_bind_next_ms",p.nextRetryMs())
                    .putLong("pending_bind_expires_ms",p.expiresMs())
                    .putLong("pending_bind_session",p.sessionToken())
                    .apply();
            }
            @Override public void clear(){
                prefs.edit()
                    .remove("pending_bind_pair_cap")
                    .remove("pending_bind_pair_actor")
                    .remove("pending_bind_cap")
                    .remove("pending_bind_auth_hash")
                    .remove("pending_bind_nonce")
                    .remove("pending_bind_attempts")
                    .remove("pending_bind_next_ms")
                    .remove("pending_bind_expires_ms")
                    .remove("pending_bind_session")
                    .apply();
            }
        };
        pushRetry=new PushBindRetry(
            store,
            p->InternetRelay.bindPush(p.pairCap(),p.pairActor(),p.cap(),p.authHash(),p.boxNonce()),
            (delayMs,task)->{
                var future=bindScheduler.schedule(task,delayMs,TimeUnit.MILLISECONDS);
                return ()->future.cancel(false);
            },
            System::currentTimeMillis,
            tok->tok==pushSessionEpoch.get(),
            cap->{
                String cachedToken=prefs.getString("fcm_token","");
                if(!cachedToken.isEmpty())syncPushToken(app,cachedToken);
            }
        );
        return pushRetry;
    }
    private static void clearPendingBind(Context context){
        pushSessionEpoch.incrementAndGet();
        pushRetry(context).cancel();
    }
    static void bindPushWithRetry(Context context,String pairCap,String pairActor,
            String cap,String authHash,String boxNonce){
        if(!BuildConfig.MIAU_COUPLE_OFFICIAL)return;
        long token=pushSessionEpoch.get();
        pushRetry(context).start(pairCap,pairActor,cap,authHash,boxNonce,token);
    }
    static void retryPendingBind(Context context){
        if(!BuildConfig.MIAU_COUPLE_OFFICIAL)return;
        pushRetry(context).resume();
    }
    static void syncPushToken(Context context,String token){
        if(!BuildConfig.MIAU_COUPLE_OFFICIAL||token==null||token.isEmpty())return;
        retryPendingBind(context);
        Session s=active;
        if(s==null||s.relay==null)return;
        String cap=s.relay.incomingCap();
        byte[] derived=deriveIncomingCap(context);
        if(derived==null){s.pushRegistration=InternetRelay.Registration.PENDING;return;}
        if(!cap.equals(LanState.hex(derived,32))){
            s.pushRegistration=InternetRelay.Registration.REPAIR;return;
        }
        String auth=pushAuth(context);
        pushTokens.execute(()->{
            if(active!=s)return;
            var registration=InternetRelay.registerPushToken(cap,auth,token);
            if(active==s)s.pushRegistration=registration;
        });
    }
    static String pushStatus(Context context,Session s){
        if(!BuildConfig.MIAU_COUPLE_OFFICIAL)return "internet";
        var nm=context.getSystemService(NotificationManager.class);
        var channel=nm==null?null:nm.getNotificationChannel(ALERT);
        if(nm==null||!nm.areNotificationsEnabled()||
                (channel!=null&&channel.getImportance()==NotificationManager.IMPORTANCE_NONE))
            return "internetNotifDenied";
        byte[] derived=deriveIncomingCap(context);
        if(derived!=null&&!s.relay.incomingCap().equals(LanState.hex(derived,32)))
            return "internetPushRepair";
        return switch(s.pushRegistration){
            case READY -> "internetPushReady";
            case REPAIR -> "internetPushRepair";
            case PENDING -> "internetPushPending";
        };
    }
    private static boolean awaitWindow(Session session){
        synchronized(window){
            try{
                while(active==session&&!permitted())window.wait();
                return active==session;
            }catch(InterruptedException e){Thread.currentThread().interrupt();return false;}
        }
    }
    static void visible(boolean value){
        visible=value;
        if(!value)until=SystemClock.elapsedRealtime()+12000;
        wake();
    }
    static String latest(Context c){
        return c.getSharedPreferences("delivery",MODE_PRIVATE).getString("latest","");
    }
    static synchronized void invalidate(Context c){
        generation++;
        JobCache.clear(c);
    }

    record Route(Network network, InetAddress local, InetAddress remote, boolean vpn) {
        static Route select(Context context,String host,boolean vpn)throws Exception {
            if(!SharedReconnect.validPrivateHost(host) && !(vpn && vpnAddress(host)))
                throw new IOException("Private IPv4 required");
            var remote=InetAddress.getByName(host);
            var cm=context.getSystemService(ConnectivityManager.class);
            for(Network network:cm.getAllNetworks()){
                var caps=cm.getNetworkCapabilities(network);
                var props=cm.getLinkProperties(network);
                if(caps==null||props==null||caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)!=vpn ||
                   (!vpn&&!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)))continue;
                for(var link:props.getLinkAddresses()){
                    if(!(link.getAddress() instanceof Inet4Address local)||local.equals(remote))continue;
                    if(vpn){
                        if(!props.getRoutes().stream().anyMatch(r->r.matches(remote)))continue;
                    }else if(link.getPrefixLength()<8||link.getPrefixLength()>30||
                        !new LanSession.Wifi(network,local,link.getPrefixLength()).contains(remote))continue;
                    return new Route(network,local,remote,vpn);
                }
            }
            throw new IOException("Network unavailable");
        }
        static boolean vpnAddress(String host){
            if(host==null||!host.matches("100(\\.(0|[1-9][0-9]{0,2})){3}"))return false;
            String[] octets=host.split("\\.");
            int b=Integer.parseInt(octets[1]);
            return b>=64&&b<=127&&Integer.parseInt(octets[2])<=255&&Integer.parseInt(octets[3])<=255;
        }
        ServerSocket listen(int port)throws Exception {
            ServerSocket socket=new ServerSocket();
            try{
                socket.setReuseAddress(true);
                socket.bind(new InetSocketAddress(local,port),2);
                socket.setSoTimeout(3000);
                return socket;
            }catch(Exception e){socket.close();throw e;}
        }
        Socket connect(int port)throws Exception {
            Socket socket=new Socket();
            try{
                if(!vpn)network.bindSocket(socket);
                socket.bind(new InetSocketAddress(local,0));
                socket.connect(new InetSocketAddress(remote,port),4000);
                return socket;
            }catch(Exception e){socket.close();throw e;}
        }
    }
    static final class Session {
        InternetRelay relay;
        byte[] tokens;
        final Route route;
        final LanTls.Identity identity;
        final BackgroundEnvelope.Scope scope;
        final BackgroundAtomicInbox inbox;
        final PublicKey peerKey;
        final Set<String> stored=ConcurrentHashMap.newKeySet();
        volatile Map<String,byte[]> packets=Map.of();
        volatile Socket sending,receiving;
        volatile ServerSocket listener;
        volatile boolean offline,listenerUnavailable,replayStorageFull;
        volatile InternetRelay.Registration pushRegistration=InternetRelay.Registration.PENDING;
        Session(Route route,LanTls.Identity identity,BackgroundEnvelope.Scope scope,
                BackgroundAtomicInbox inbox,PublicKey peerKey){
            this.route=route;this.identity=identity;this.scope=scope;this.inbox=inbox;this.peerKey=peerKey;
        }
        void invalidate(){
            packets=Map.of();
            close(sending);
        }
        void retire(){
            invalidate();close(receiving);close(listener);
        }
        void check(Context context)throws Exception{
            if(active!=this||(relay==null&&!route.equals(Route.select(context,route.remote.getHostAddress(),route.vpn))))
                throw new IOException("Session or network changed");
        }
    }
    static void close(Closeable c){if(c!=null)try{c.close();}catch(IOException ignored){}}
    static boolean remembered(Context context,String epoch){
        return context.getSharedPreferences("couple-sync",MODE_PRIVATE).getBoolean(epoch,false);
    }
    static void remember(Context context,String epoch){
        var editor=context.getSharedPreferences("couple-sync",MODE_PRIVATE).edit().clear();
        if(!epoch.isEmpty())editor.putBoolean(epoch,true);
        editor.apply();
    }
    static synchronized void suspendForRebind(Context context){
        invalidate(context);
        var scheduler=context.getSystemService(JobScheduler.class);
        scheduler.cancel(JOB);scheduler.cancel(JOB_NOW);
        clearPendingBind(context);
        Session old=active;
        active=null;until=0;
        if(old!=null)old.retire();
        wake();
    }
    static synchronized void end(Context context,boolean forgetPush){
        remember(context,"");
        invalidate(context);
        var scheduler=context.getSystemService(JobScheduler.class);
        scheduler.cancel(JOB);
        scheduler.cancel(JOB_NOW);
        clearPendingBind(context);
        var deliveryPrefs=context.getSharedPreferences("delivery",MODE_PRIVATE);
        String savedAuth=deliveryPrefs.getString("push_auth","");
        var edit=deliveryPrefs.edit().remove("latest");
        if(forgetPush)edit.remove("push_auth").remove("box_nonce");
        edit.commit();
        Session old=active;
        active=null;
        wake();
        long endToken=generation;
        if(old!=null){
            old.retire();
            if(old.relay!=null&&!savedAuth.isEmpty()){
                String cap=old.relay.incomingCap();
                pushTokens.execute(()->InternetRelay.clearPushToken(cap,savedAuth));
                pool.execute(()->{
                    try{if(active==null&&generation==endToken)old.relay.withdraw();}catch(Exception ignored){}
                });
            }else if(old.relay!=null)pool.execute(()->{
                try{if(active==null&&generation==endToken)old.relay.withdraw();}catch(Exception ignored){}
            });
        }

        context.getSystemService(NotificationManager.class).cancel(902);
    }
    static synchronized void begin(Context context,Session session)throws Exception{
        if(active!=null||!BuildConfig.MIAU_COUPLE_SYNC)throw new IllegalStateException("Session unavailable");
        Context app=context.getApplicationContext();
        generation++;
        active=session;
        try{
            JobCache.save(app,session);
            var info=new JobInfo.Builder(JOB,new ComponentName(app,BackgroundService.class))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setPeriodic(JobInfo.getMinPeriodMillis()).build();
            if(app.getSystemService(JobScheduler.class).schedule(info)!=JobScheduler.RESULT_SUCCESS)
                throw new IOException("Cannot schedule transport");
            if(session.relay!=null)retryPendingBind(app);
            String cachedToken=app.getSharedPreferences("delivery",MODE_PRIVATE).getString("fcm_token","");
            if(session.relay!=null&&!cachedToken.isEmpty())syncPushToken(app,cachedToken);
            pool.execute(()->receive(app,session));
            pool.execute(()->send(app,session));
        }catch(Exception e){active=null;session.retire();invalidate(app);throw e;}
    }
    static void ensureChannel(Context context){
        var nm=context.getSystemService(NotificationManager.class);
        if(nm!=null)nm.createNotificationChannel(
            new NotificationChannel(ALERT,"Novidades",NotificationManager.IMPORTANCE_DEFAULT));
    }
    private static BackgroundMailbox.Arrival store(Context context,Session s,byte[] packet,
            BackgroundWire.Current gate)throws Exception{
        BackgroundMailbox.Arrival result;
        try{result=s.inbox.receive(packet,gate);}
        catch(BackgroundMailbox.ReplayBudgetExceeded full){s.replayStorageFull=true;throw full;}
        gate.check();
        if(result!=BackgroundMailbox.Arrival.STORED)return result;
        String id=BackgroundEnvelope.verify(packet,s.scope.reversed(),s.inbox.sender()).id();
        arrivals.incrementAndGet();
        Runnable callback=onArrival;
        if(callback!=null)callback.run();
        if(visible||UUID.fromString(id).version()!=4)return result;
        context.getSharedPreferences("delivery",MODE_PRIVATE).edit().putString("latest",id).apply();

        try{
            ensureChannel(context);
            var nm=context.getSystemService(NotificationManager.class);
            Intent open=new Intent(context,MainActivity.class).setAction("br.com.miauapps.OPEN_UPDATE")
                .putExtra("envelope",id).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
            var tap=PendingIntent.getActivity(context,902,open,PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
            nm.notify(902,new Notification.Builder(context,ALERT)
                .setSmallIcon(R.drawable.ic_duo_heart)
                .setVisibility(Notification.VISIBILITY_PRIVATE).setContentIntent(tap)
                .setContentTitle(BuildConfig.MIAU_COUPLE_OFFICIAL ? "Miau Duo" : "Miau Couple").setContentText("Seu par compartilhou uma novidade.")
                .setAutoCancel(true).build());
        }catch(RuntimeException ignored){/* Notification denial never reverses delivery. */}
        return result;
    }
    @Override public synchronized boolean onStartJob(JobParameters params){
        if(!BuildConfig.MIAU_COUPLE_SYNC||visible)return false;
        // The periodic job and a push may arrive together. Let the current
        // bounded receive window finish instead of replacing its parameters.
        if(job!=null&&permitted()){wake();return false;}
        job=params;
        long token=generation;
        until=SystemClock.elapsedRealtime()+20000;
        wake();
        pool.execute(()->{
            boolean retry=false;
            try{
                if(active!=null){
                    // Wake both local and internet workers for this scheduled window.
                    synchronized(window){
                        while(job==params&&!visible&&permitted()&&active!=null)
                            window.wait(Math.max(1,until-SystemClock.elapsedRealtime()));
                    }
                }else{
                    var s=JobCache.restore(this);
                    if(s!=null){
                        BackgroundWire.Current gate=()->{
                            if(job!=params||token!=generation||active!=null||!permitted())
                                throw new IOException("Scheduled session retired");
                        };
                        gate.check();
                        try{
                            s.relay.send(s.packets,s.stored,gate,SystemClock.elapsedRealtime());
                        }catch(java.security.GeneralSecurityException|EOFException|IllegalArgumentException ignored){
                            // Keep receiving even when a cached outgoing packet cannot be sent.
                        }catch(Exception unavailable){
                            retry=true;
                        }
                        gate.check();
                        for(int i=0;i<16;i++)
                            if(!s.relay.receive(s.scope.reversed(),s.inbox.sender(),
                              packet->store(this,s,packet,gate),gate,()->{}))break;
                    }
                }
            }catch(java.security.GeneralSecurityException|EOFException|IllegalArgumentException permanent){
                retry=false;
            }catch(Exception unavailable){retry=true;}
            synchronized(this){
                if(job==params){job=null;jobFinished(params,retry);}
            }
        });
        return true;
    }
    @Override public synchronized boolean onStopJob(JobParameters params){
        if(job==params){job=null;until=0;wake();}
        return false;
    }
    private static boolean delay(long ms){
        try{Thread.sleep(ms);return true;}catch(InterruptedException stop){return false;}
    }
    private static void receive(Context context,Session s){
        int empty=0;
        while(active==s){
            if(!awaitWindow(s))return;
            try{
                BackgroundWire.Current gate=()->{
                    s.check(context);if(!permitted())throw new IOException("Window ended");
                };
                gate.check();
                if(s.relay!=null){
                    boolean more=s.relay.receive(s.scope.reversed(),s.inbox.sender(),
                        packet->store(context,s,packet,gate),gate,()->{});
                    s.listenerUnavailable=false;
                    if(more){empty=0;continue;}
                    synchronized(window){
                        if(active!=s)return;
                        window.wait(visible?(++empty<=4?2000:empty<=10?6000:15000):21000);
                    }
                }else{
                    try(ServerSocket listener=s.route.listen(DELIVERY)){
                        s.listener=listener;s.listenerUnavailable=false;
                        while(active==s&&permitted()){
                            try(Socket raw=listener.accept()){
                                s.receiving=raw;
                                if(raw.getInetAddress().equals(s.route.remote))
                                    BackgroundWire.receive(raw,s.identity,s.scope.reversed(),
                                        packet->store(context,s,packet,gate),gate,()->{});
                            }catch(SocketTimeoutException timeout){gate.check();}
                        }
                    }
                }
            }catch(Exception unavailable){
                if(permitted())s.listenerUnavailable=true;
                if(!delay(visible?4000:6000))return;
            }
        }
    }
    private static void send(Context context,Session s){
        long retry=2000;
        while(active==s){
            if(!awaitWindow(s))return;
            var batch=s.packets;
            try{
                if(s.relay!=null){
                    s.relay.send(batch,s.stored,()->{
                        s.check(context);
                        if(!permitted()||batch!=s.packets)throw new IOException("Queue replaced");
                    },android.os.SystemClock.elapsedRealtime());
                    s.offline=false;
                    retry=2000;
                    synchronized(window){
                        if(active==s&&batch==s.packets)window.wait(s.stored.containsAll(batch.keySet())?0:30000);
                    }
                    continue;
                }
                for(var item:batch.entrySet()){
                    if(s.stored.contains(item.getKey()))continue;
                    BackgroundWire.Current gate=()->{
                        s.check(context);
                        if(!permitted()||batch!=s.packets)throw new IOException("Queue replaced");
                    };
                    gate.check();
                    try(Socket raw=s.route.connect(DELIVERY)){
                        s.sending=raw;
                        BackgroundWire.send(raw,s.identity,s.scope,item.getValue(),gate);
                        s.stored.add(item.getKey());
                        s.offline=false;
                    }
                }
                retry=2000;
            }catch(Exception unavailable){s.offline=true;retry=Math.min(visible?5000:30000,retry*2);}
            synchronized(window){
                try{if(active==s&&batch==s.packets)window.wait(!s.offline&&s.stored.containsAll(batch.keySet())?0:retry);}
                catch(InterruptedException stop){return;}
            }
        }
    }
}
