package br.com.miauapps.miau_couple;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.cert.X509Certificate;
import java.util.*;

final class BackgroundTransportTest {
    static int count;
    static void ok(boolean value){count++;if(!value)throw new AssertionError("Background check "+count);}
    interface Action{void run()throws Exception;}
    static void reject(Action a)throws Exception{
        boolean rejected=false;try{a.run();}catch(Exception expected){rejected=true;}ok(rejected);
    }
    static LanTls.Identity identity(String path)throws Exception{
        KeyStore ks=KeyStore.getInstance("PKCS12");
        char[] pass="fixture-only".toCharArray();
        try(var in=new FileInputStream(path)){ks.load(in,pass);}
        return new LanTls.Identity((PrivateKey)ks.getKey("fixture",pass),(X509Certificate)ks.getCertificate("fixture"));
    }
    static final class Disk implements BackgroundMailbox.Disk{
        byte[] value;boolean fail;
        public byte[] read(){return value==null?null:value.clone();}
        public void commit(byte[] candidate)throws IOException{
            if(fail)throw new IOException("synthetic disk failure");
            value=candidate.clone();
        }
    }
    public static void main(String[] args)throws Exception{
        var a=identity(args[0]);var b=identity(args[1]);
        var scope=new BackgroundEnvelope.Scope(UUID.randomUUID().toString(),
                LanTls.fingerprint(a.certificate()),LanTls.fingerprint(b.certificate()));
        var key=BackgroundEnvelope.encryptionKey();
        String id=UUID.randomUUID().toString();
        byte[] plain="synthetic confidential payload".getBytes(StandardCharsets.UTF_8);
        byte[] packet=BackgroundEnvelope.seal(scope,id,plain,key.getPublic(),a);
        ok(!new String(packet,StandardCharsets.ISO_8859_1).contains("synthetic confidential payload"));
        ok(BackgroundEnvelope.verify(packet,scope,a.certificate()).id().equals(id));
        ok(Arrays.equals(plain,BackgroundEnvelope.open(packet,scope,a.certificate(),key.getPrivate())));
        reject(()->BackgroundEnvelope.verify(packet,scope.reversed(),a.certificate()));
        reject(()->BackgroundEnvelope.verify(packet,scope,b.certificate()));
        reject(()->BackgroundEnvelope.open(packet,scope,a.certificate(),BackgroundEnvelope.encryptionKey().getPrivate()));
        byte[] tampered=packet.clone();tampered[tampered.length-20]^=1;
        reject(()->BackgroundEnvelope.verify(tampered,scope,a.certificate()));
        reject(()->BackgroundEnvelope.verify(Arrays.copyOf(packet,packet.length+1),scope,a.certificate()));
        reject(()->BackgroundEnvelope.seal(scope,id,new byte[BackgroundEnvelope.MAX_PLAIN+1],key.getPublic(),a));
        var disk=new Disk();
        var inbox=new BackgroundMailbox(disk,scope,a.certificate(),true);
        inbox.initialize();
        ok(inbox.pending().isEmpty());
        disk.fail=true;reject(()->inbox.receive(packet));ok(inbox.pending().isEmpty());
        disk.fail=false;
        ok(inbox.receive(packet)==BackgroundMailbox.Arrival.STORED);
        ok(inbox.receive(packet)==BackgroundMailbox.Arrival.DUPLICATE);
        var restart=new BackgroundMailbox(disk,scope,a.certificate(),false);
        ok(restart.pending().size()==1);
        ok(Arrays.equals(restart.pending().get(0).packet(),packet));
        byte[] conflict=BackgroundEnvelope.seal(scope,id,plain,key.getPublic(),a);
        reject(()->restart.receive(conflict));
        reject(()->restart.receive(tampered));
        disk.fail=true;reject(()->restart.applied(restart.pending().get(0)));ok(restart.pending().size()==1);
        disk.fail=false;restart.applied(restart.pending().get(0));
        ok(restart.pending().isEmpty());ok(restart.receive(packet)==BackgroundMailbox.Arrival.DUPLICATE);
        reject(()->new BackgroundMailbox(new Disk(),scope,a.certificate(),false).pending());
        reject(()->new BackgroundMailbox(disk,scope.reversed(),a.certificate(),false).pending());
        byte[] saved=disk.value.clone();disk.value[0]^=1;reject(restart::pending);disk.value=saved;
        System.out.println("Background opaque transport: "+count+" checks passed");
    }
}
