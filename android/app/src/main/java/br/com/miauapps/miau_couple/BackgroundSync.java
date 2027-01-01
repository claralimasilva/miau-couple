package br.com.miauapps.miau_couple;

import android.content.Context;
import android.os.SystemClock;
import java.io.*;
import java.net.*;
import java.security.*;
import java.security.cert.*;
import java.security.spec.*;
import java.util.*;

/** Unlocked side of the service. Key material and retry metadata live in
 * separately authenticated, epoch-specific vault files, never in an Intent. */
final class BackgroundSync {
    private static final String PRIVATE="private", PEER="peer", QUEUE="queue";
    private final Context context;
    private final VaultStorage vault;
    private final LanTls.Identity identity;
    private final BackgroundEnvelope.Scope scope;

    BackgroundSync(Context context,VaultStorage vault,SharedJournal journal,LanTls.Identity identity){
        this.context=context;this.vault=vault;this.identity=identity;
        scope=new BackgroundEnvelope.Scope(journal.epoch(),journal.own(),journal.peer());
    }
    private byte[] read(String kind)throws Exception{return vault.background(scope.epoch(),kind,null);}
    private void write(String kind,byte[] bytes)throws Exception{vault.background(scope.epoch(),kind,bytes);}
    private KeyPair keys(boolean create)throws Exception{
        byte[] encoded=read(PRIVATE);
        if(encoded==null){
            if(!create||read(PEER)!=null)throw new IOException("Missing enrollment");
            var pair=BackgroundEnvelope.encryptionKey();
            encoded=pair.getPrivate().getEncoded();
            try{write(PRIVATE,encoded);}finally{Arrays.fill(encoded,(byte)0);}
            return pair;
        }
        try{
            var factory=KeyFactory.getInstance("RSA");
            var key=(java.security.interfaces.RSAPrivateCrtKey)factory.generatePrivate(new PKCS8EncodedKeySpec(encoded));
            return new KeyPair(factory.generatePublic(new RSAPublicKeySpec(key.getModulus(),key.getPublicExponent())),key);
        }finally{Arrays.fill(encoded,(byte)0);}
    }
    private BackgroundService.Session session(BackgroundService.Route route,byte[] binding)throws Exception{
        var in=new DataInputStream(new ByteArrayInputStream(binding));
        int size=in.readInt();
        if(size<1||size>8192)throw new IOException("Certificate size");
        byte[] bytes=new byte[size];in.readFully(bytes);
        var cert=(X509Certificate)CertificateFactory.getInstance("X.509")
            .generateCertificate(new ByteArrayInputStream(bytes));
        if(!scope.recipient().equals(LanTls.fingerprint(cert)))throw new IOException("Wrong peer");
        byte[] publicBytes=new byte[in.available()];in.readFully(publicBytes);
        PublicKey peer=KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(publicBytes));
        var inbox=new BackgroundAtomicInbox(context.getNoBackupFilesDir(),scope.reversed(),cert);
        return new BackgroundService.Session(route,identity,scope,inbox,peer);
    }

    // Called only over the mutually confirmed, pinned QR connection.
    void bindInternet(javax.net.ssl.SSLSocket tls,DataInputStream in,DataOutputStream out,
                      SharedReconnect.Current gate)throws Exception{
        bindInternet((X509Certificate)tls.getSession().getPeerCertificates()[0],in,out,gate);
    }
    void bindInternet(X509Certificate certificate,DataInputStream in,DataOutputStream out,
                      SharedReconnect.Current gate)throws Exception{
        gate.check();
        if(!scope.recipient().equals(LanTls.fingerprint(certificate)))throw new IOException("Unexpected peer");
        var remote=BackgroundOutbox.exchange(in,out,keys(true).getPublic());
        byte[] cert=certificate.getEncoded();
        var buffer=new ByteArrayOutputStream();
        var data=new DataOutputStream(buffer);
        data.writeInt(cert.length);data.write(cert);data.write(remote.getEncoded());
        byte[] binding=buffer.toByteArray();
        gate.check();
        var s=session(null,binding);
        byte[] old=read(PEER);
        if(old==null){
            s.inbox.initialize();
            write(PEER,binding);
        }else if(!Arrays.equals(binding,old))throw new IOException("Enrollment changed");
        byte[] previous=read("relay");
        byte[] local=previous==null?new byte[32]:Arrays.copyOf(previous,32);
        if(previous==null){
            byte[] derived=BuildConfig.MIAU_COUPLE_OFFICIAL?BackgroundService.deriveIncomingCap(context):null;
            if(derived!=null&&derived.length==32)local=derived;
            else new SecureRandom().nextBytes(local);
        }
        byte[] tokens=InternetRelay.exchange(in,out,local);
        gate.check();
        // A peer may have lost the final write. Only the confirmed TLS
        // session can replace that peer's routing capability.
        write("relay",tokens);
        out.writeInt(0x4d434f4b);out.flush();
        if(in.readInt()!=0x4d434f4b)throw new IOException("Binding not confirmed");
    }
    String incomingCapOrNull()throws Exception{
        byte[] relay=read("relay");
        if(relay==null||relay.length!=64)return null;
        return LanState.hex(Arrays.copyOf(relay,32),32);
    }
    BackgroundService.Session internet()throws Exception{
        byte[] binding=read(PEER),tokens=read("relay");
        if(binding==null||tokens==null)throw new IOException("Repeat QR pairing");
        var s=session(null,binding);
        s.inbox.pending();
        s.tokens=tokens;
        s.relay=new InternetRelay(tokens,InternetRelay::https);
        return s;
    }

    BackgroundService.Session enroll(String vpnHost,SharedReconnect.Current gate)throws Exception{
        gate.check();
        String epoch=scope.epoch(),own=scope.sender(),peer=scope.recipient();
        var journal=vault.openShared(epoch,own,peer);
        boolean vpn=!vpnHost.isEmpty();
        var route=BackgroundService.Route.select(context,vpn?vpnHost:journal.reconnectHost(),vpn);
        boolean server=SharedReconnect.serverRole(own,peer);
        PublicKey key=keys(true).getPublic();
        long deadline=SystemClock.elapsedRealtime()+45000;
        while(SystemClock.elapsedRealtime()<deadline){
            gate.check();
            try(ServerSocket listener=server?route.listen(BackgroundService.SETUP):null;
                Socket raw=server?listener.accept():route.connect(BackgroundService.SETUP)){
                if(!raw.getInetAddress().equals(route.remote()))continue;
                try(var tls=LanTls.secure(raw,identity,peer,server)){
                    var in=new DataInputStream(tls.getInputStream());
                    var out=new DataOutputStream(tls.getOutputStream());
                    String pin=LanTls.peerPin(tls);
                    if(server)SharedReconnect.server(in,out,epoch,own,peer,pin,gate);
                    else SharedReconnect.client(in,out,epoch,own,peer,pin,gate);
                    var remote=BackgroundOutbox.exchange(in,out,key);
                    byte[] cert=tls.getSession().getPeerCertificates()[0].getEncoded();
                    var buffer=new ByteArrayOutputStream();
                    var data=new DataOutputStream(buffer);
                    data.writeInt(cert.length);data.write(cert);data.write(remote.getEncoded());
                    byte[] binding=buffer.toByteArray();
                    gate.check();
                    var s=session(route,binding);
                    byte[] old=read(PEER);
                    if(old==null){
                        s.inbox.initialize();
                        write(PEER,binding);
                    }else{
                        if(!Arrays.equals(binding,old))throw new IOException("Enrollment changed");
                        s.inbox.pending();
                    }
                    gate.check();
                    return s;
                }
            }catch(ConnectException|SocketTimeoutException unavailable){Thread.sleep(700);}
        }
        throw new IOException("Enrollment timeout");
    }

    void prepare(BackgroundService.Session s,SharedJournal current,SharedJournal.Receipt receipt)throws Exception{
        if(!scope.equals(s.scope)||!scope.epoch().equals(current.epoch())||
           !scope.recipient().equals(current.peer())||!scope.sender().equals(current.own()))
            throw new IOException("Enrollment retired");
        byte[] data=read(QUEUE);
        BackgroundOutbox queue;
        try{queue=BackgroundOutbox.decode(data);}finally{if(data!=null)Arrays.fill(data,(byte)0);}
        var packets=queue.prepare(current,identity,s.peerKey,s.stored,receipt,s.relay!=null);
        byte[] next=queue.encode();
        try{write(QUEUE,next);}finally{Arrays.fill(next,(byte)0);}
        s.packets=packets;
        BackgroundService.wake();
        JobCache.save(context,s);
    }

    interface Imported {
        void record(String envelope,SharedJournal.Receipt receipt)throws Exception;
    }
    void drain(BackgroundImport.Journal journal,Imported imported)throws Exception{
        byte[] binding=read(PEER);
        if(binding==null)return;
        var s=BackgroundService.active;
        if(s==null||!scope.equals(s.scope))s=session(null,binding);
        var target=s;
        var items=s.inbox.pending();
        if(items.isEmpty())return;
        var key=keys(false).getPrivate();
        boolean failed=false;
        for(var item:items){
            journal.current();
            try{
                BackgroundImport.apply(item,scope.reversed(),target.inbox.sender(),key,journal,
                    (current,receipt)->{
                        prepare(target,journal.read(),receipt);
                        imported.record(item.id(),receipt);
                    },target.inbox::applied);
            }catch(Exception preserve){failed=true;}
        }
        if(failed)throw new IOException("Pending encrypted items");
        context.getSystemService(android.app.NotificationManager.class).cancel(902);
    }
}
