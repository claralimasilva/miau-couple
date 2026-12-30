package br.com.miauapps.miau_couple;

import android.app.*;
import android.content.*;
import android.net.*;
import android.os.IBinder;
import java.io.*;
import java.net.*;
import java.security.PublicKey;

import java.util.*;
import java.util.concurrent.*;

/** Explicit, process-lifetime transport. No vault reference, decryption key or record text. */
public final class BackgroundService extends Service {
    static final int SETUP=47287, DELIVERY=47288;
    static final String CHANNEL="couple.transport", ALERT="couple.arrival";
    static volatile Session active;
    private Session running;
    private final ExecutorService workers=Executors.newFixedThreadPool(2);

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
        final Route route;
        final LanTls.Identity identity;
        final BackgroundEnvelope.Scope scope;
        final BackgroundAtomicInbox inbox;
        final PublicKey peerKey;
        final Set<String> stored=ConcurrentHashMap.newKeySet();
        volatile Map<String,byte[]> packets=Map.of();
        volatile Socket sending,receiving;
        volatile ServerSocket listener;
        volatile boolean offline,listenerUnavailable;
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
    static synchronized void end(Context context){
        remember(context,"");
        Session old=active;
        active=null;
        if(old!=null){
            old.retire();
            if(old.relay!=null)new Thread(()->{
                try{if(active==null)old.relay.withdraw();}catch(Exception ignored){}
            },"couple-withdraw").start();
        }
        context.stopService(new Intent(context,BackgroundService.class));
        context.getSystemService(NotificationManager.class).cancel(902);
    }
    static synchronized void begin(Context context,Session session){
        if(active!=null)throw new IllegalStateException("Session active");
        active=session;
        try{context.startForegroundService(new Intent(context,BackgroundService.class));}
        catch(RuntimeException e){active=null;session.retire();throw e;}
    }
    private Notification notice(boolean arrival){
        Intent open=new Intent(this,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
        var tap=PendingIntent.getActivity(this,0,open,PendingIntent.FLAG_IMMUTABLE);
        var builder=new Notification.Builder(this,arrival?ALERT:CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setVisibility(Notification.VISIBILITY_SECRET).setContentIntent(tap)
            .setContentTitle("Miau Couple").setOnlyAlertOnce(true)
            .setContentText(arrival?"Abra o aplicativo para conferir novidades.":"Sincronização em segundo plano")
            .setOngoing(!arrival).setAutoCancel(arrival);
        if(!arrival)builder.addAction(new Notification.Action.Builder(
            android.graphics.drawable.Icon.createWithResource(this,android.R.drawable.ic_menu_close_clear_cancel),
            "Parar",PendingIntent.getService(this,1,new Intent(this,BackgroundService.class)
                .setAction("stop"),PendingIntent.FLAG_IMMUTABLE)).build());
        return builder.build();
    }
    @Override public IBinder onBind(Intent i){return null;}
    @Override public int onStartCommand(Intent i,int flags,int id){
        if(!BuildConfig.MIAU_COUPLE_SHARED_TEST||active==null||i==null||"stop".equals(i.getAction())){
            end(this);stopSelf();return START_NOT_STICKY;
        }
        NotificationManager nm=getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel(CHANNEL,"Sincronização",NotificationManager.IMPORTANCE_LOW));
        nm.createNotificationChannel(new NotificationChannel(ALERT,"Novidades",NotificationManager.IMPORTANCE_DEFAULT));
        startForeground(901,notice(false));
        Session s=active;
        if(running!=s){
            running=s;
            workers.execute(()->receive(s));
            workers.execute(()->send(s));
        }
        return START_NOT_STICKY;
    }
    private static boolean delay(long ms){
        try{Thread.sleep(ms);return true;}catch(InterruptedException stop){return false;}
    }
    private void receive(Session s){
        if(s.relay!=null){
            while(active==s){
                try{
                    BackgroundWire.Current gate=()->s.check(this);
                    boolean more=s.relay.receive(s.scope.reversed(),s.inbox.sender(),
                        packet->s.inbox.receive(packet,gate),gate,()->{
                            if(active==s)getSystemService(NotificationManager.class).notify(902,notice(true));
                        });
                    s.listenerUnavailable=false;
                    if(!more&&!delay(30000))return;
                }catch(Exception retry){s.listenerUnavailable=true;if(!delay(60000))return;}
            }
            return;
        }
        while(active==s){
            try{
                s.check(this);
                try(ServerSocket listener=s.route.listen(DELIVERY)){
                    s.listener=listener;
                    s.listenerUnavailable=false;
                    while(active==s){
                        try(Socket raw=listener.accept()){
                            s.receiving=raw;
                            if(!raw.getInetAddress().equals(s.route.remote))continue;
                            BackgroundWire.Current gate=()->s.check(this);
                            BackgroundWire.receive(raw,s.identity,s.scope.reversed(),
                                packet->s.inbox.receive(packet,gate),gate,()->{
                                    if(active==s)getSystemService(NotificationManager.class).notify(902,notice(true));
                                });
                        }catch(SocketTimeoutException timeout){s.check(this);}
                    }
                }
            }catch(Exception unavailable){s.listenerUnavailable=true;if(!delay(3000))return;}
        }
    }
    private void send(Session s){
        long retry=2000;
        while(active==s){
            var batch=s.packets;
            try{
                if(s.relay!=null){
                    s.relay.send(batch,s.stored,()->{
                        s.check(this);
                        if(batch!=s.packets)throw new IOException("Queue replaced");
                    },android.os.SystemClock.elapsedRealtime());
                    s.offline=false;
                    retry=3000;
                    if(!delay(retry))return;
                    continue;
                }
                for(var item:batch.entrySet()){
                    if(s.stored.contains(item.getKey()))continue;
                    BackgroundWire.Current gate=()->{
                        s.check(this);
                        if(batch!=s.packets)throw new IOException("Queue replaced");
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
            }catch(Exception unavailable){s.offline=true;retry=Math.min(60000,retry*2);}
            if(!delay(retry))return;
        }
    }
    @Override public void onTimeout(int startId,int type){stopSelf();}
    @Override public void onDestroy(){
        synchronized(BackgroundService.class){
            if(active==running)active=null;
            if(running!=null)running.retire();
        }
        workers.shutdownNow();super.onDestroy();
    }
}
