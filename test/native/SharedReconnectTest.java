package br.com.miauapps.miau_couple;

import java.io.*;
import java.net.*;
import java.security.*;
import java.security.cert.X509Certificate;
import java.util.concurrent.*;
import javax.net.ssl.SSLSocket;

final class SharedReconnectTest {
    static final String EPOCH="141e388e-9ccf-43d6-8016-a9039c3c2787";
    static final String OTHER="341e388e-9ccf-43d6-8016-a9039c3c2787";
    static int checks;
    static void check(boolean ok,String why){if(!ok)throw new AssertionError(why);checks++;}
    interface Attempt{void run()throws Exception;}
    static void reject(Attempt a,String why){try{a.run();}catch(Exception expected){checks++;return;}throw new AssertionError(why);}
    static LanTls.Identity load(String path)throws Exception {
        KeyStore store=KeyStore.getInstance("PKCS12");
        try(var in=new FileInputStream(path)){store.load(in,"fixture-only".toCharArray());}
        return new LanTls.Identity((PrivateKey)store.getKey("fixture","fixture-only".toCharArray()),
          (X509Certificate)store.getCertificate("fixture"));
    }
    static void metadata()throws Exception {
        String own="1".repeat(64),peer="2".repeat(64);
        var fresh=new SharedJournal(EPOCH,own,peer);
        var ready=fresh.rememberReconnectHost("192.168.1.22");
        check(fresh.reconnectHost().isEmpty(),"endpoint not default");
        var decoded=SharedJournal.decode(ready.encode(),EPOCH,own,peer);
        check(decoded.reconnectHost().equals("192.168.1.22")&&!decoded.reconnectPaused(),"encrypted journal endpoint roundtrip");
        var paused=SharedJournal.decode(decoded.pauseReconnect(true).encode(),EPOCH,own,peer);
        check(paused.reconnectPaused()&&paused.reconnectHost().equals("192.168.1.22"),"pause persists");
        check(!paused.pauseReconnect(false).reconnectPaused(),"explicit resume");
        for(String bad:new String[]{"8.8.8.8","127.0.0.1","169.254.1.1","localhost","[::1]","192.168.01.2","192.168.1.999"})
          reject(()->fresh.rememberReconnectHost(bad),"reject noncanonical/nonprivate "+bad);
        check(SharedReconnect.serverRole(own,peer)&&!SharedReconnect.serverRole(peer,own),"deterministic role");
        byte[] bad=java.util.Arrays.copyOf(ready.encode(),ready.encode().length+4);
        reject(()->SharedJournal.decode(bad,EPOCH,own,peer),"trailing metadata rejected");
    }
    record Result(boolean server,boolean client,int exchanged){}
    static Result exchange(LanTls.Identity a,LanTls.Identity b,String clientEpoch,boolean lockClient,boolean wrongPin)throws Exception{
        String p=LanTls.fingerprint(a.certificate()),q=LanTls.fingerprint(b.certificate());
        LanTls.Identity server=SharedReconnect.serverRole(p,q)?a:b;
        LanTls.Identity client=server==a?b:a;
        String own=LanTls.fingerprint(server.certificate()),peer=LanTls.fingerprint(client.certificate());
        ExecutorService pool=Executors.newSingleThreadExecutor();
        java.util.concurrent.atomic.AtomicInteger exchanged=new java.util.concurrent.atomic.AtomicInteger();
        try(ServerSocket listener=new ServerSocket(0,1,InetAddress.getLoopbackAddress())){
            listener.setSoTimeout(5000);
            Future<Boolean> result=pool.submit(()->{
                try(Socket raw=listener.accept()){
                    raw.setSoTimeout(5000);
                    try(SSLSocket tls=LanTls.secure(raw,server,peer,true)){
                        tls.setSoTimeout(5000);
                        var in=new DataInputStream(tls.getInputStream());var out=new DataOutputStream(tls.getOutputStream());
                        SharedReconnect.server(in,out,EPOCH,own,peer,LanTls.peerPin(tls),()->{});
                        // No data is touched until exact epoch/challenge/peer complete.
                        if(in.readInt()!=42)throw new IOException("Fixture frame");
                        out.writeInt(43);out.flush();exchanged.incrementAndGet();return true;
                    }
                }catch(Exception e){return false;}
            });
            boolean clientOk=false;
            try(Socket raw=new Socket(InetAddress.getLoopbackAddress(),listener.getLocalPort())){
                raw.setSoTimeout(5000);
                try(SSLSocket tls=LanTls.secure(raw,client,wrongPin?"f".repeat(64):own,false)){
                    tls.setSoTimeout(5000);
                    var in=new DataInputStream(tls.getInputStream());var out=new DataOutputStream(tls.getOutputStream());
                    SharedReconnect.client(in,out,clientEpoch,peer,own,LanTls.peerPin(tls),()->{
                        if(lockClient)throw new IOException("Synthetic cofre locked");
                    });
                    out.writeInt(42);out.flush();
                    if(in.readInt()!=43)throw new IOException("Fixture ACK");
                    exchanged.incrementAndGet();clientOk=true;
                }
            }catch(Exception ignored){}
            return new Result(result.get(8,TimeUnit.SECONDS),clientOk,exchanged.get());
        }finally{pool.shutdownNow();}
    }
    static void retryPolicy()throws Exception {
        var retry=new SharedReconnect.Retry();
        check(retry.due(0),"initial paired foreground reconciliation");
        retry.attempted(0);check(!retry.due(14999)&&retry.due(15000),"first retry waits 15s");
        retry.attempted(15000);check(!retry.due(59999)&&retry.due(60000),"second retry waits 45s");
        retry.attempted(60000);check(!retry.due(179999)&&retry.due(180000),"third retry waits 120s");
        retry.attempted(180000);check(!retry.due(299999)&&retry.due(300000),"late peer can reopen after third attempt");
        retry.attempted(300000);check(!retry.due(419999)&&retry.due(420000),"backoff saturates, no busy loop");
        retry.completedRound(310000);check(!retry.due(324999)&&retry.due(325000),"fully reconciled peer resets backoff");
        retry.attempted(325000);check(!retry.due(339999)&&retry.due(340000),"post-success first retry bounded");
        retry.block();retry.restartIfActive();check(!retry.due(Long.MAX_VALUE),"canceled flow not resumed by local save");
        retry.reset();check(retry.due(0),"explicit resume can restore scheduling");
        check(SharedReconnect.authenticationFailure(new SharedReconnect.AuthenticationFailure("Wrong epoch")),"invalid reconnect proof blocks retry");
        check(SharedReconnect.authenticationFailure(new javax.net.ssl.SSLHandshakeException("Bad certificate")),"TLS authentication blocks retry");
        check(!SharedReconnect.authenticationFailure(new IOException("Peer stopped",new EOFException())),"ordinary transport loss may retry");
        var transientHandshake=new javax.net.ssl.SSLHandshakeException("Connection closed");
        transientHandshake.initCause(new EOFException());
        check(!SharedReconnect.authenticationFailure(transientHandshake),"peer activity closes socket, not a pin mismatch");
        String own="1".repeat(64),peer="2".repeat(64);
        var journal=new SharedJournal(EPOCH,own,peer);
        check(!SharedReconnect.needsReconciliation(journal,false),"no grants or control need means idle");
        check(SharedReconnect.needsReconciliation(journal,true),"first foreground control reconcile");
        var enabled=journal.allow(SharedJournal.Category.MEMORY,true);
        check(SharedReconnect.needsReconciliation(enabled,false),"granted category can receive peer updates");
        check(!SharedReconnect.needsReconciliation(enabled.pauseReconnect(true),true),"explicit durable pause always wins");
    }
    public static void main(String[] args)throws Exception{
        metadata();retryPolicy();
        var a=load(args[0]);var b=load(args[1]);
        var ok=exchange(a,b,EPOCH,false,false);
        check(ok.server()&&ok.client()&&ok.exchanged()==2,"pinned TLS reconnect no new QR");
        var epoch=exchange(a,b,OTHER,false,false);
        check(!epoch.server()&&!epoch.client()&&epoch.exchanged()==0,"wrong epoch no data");
        var locked=exchange(a,b,EPOCH,true,false);
        check(!locked.server()&&!locked.client()&&locked.exchanged()==0,"locked generation no data");
        var pin=exchange(a,b,EPOCH,false,true);
        check(!pin.server()&&!pin.client()&&pin.exchanged()==0,"wrong pinned identity no data");
        System.out.println("Shared reconnect endpoint/pinned TLS synthetic checks: "+checks+" passed");
    }
}
