package br.com.miauapps.miau_couple;

import android.content.Context;
import android.security.keystore.*;
import android.util.AtomicFile;
import java.io.*;
import java.security.*;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.util.*;
import javax.crypto.*;
import javax.crypto.spec.GCMParameterSpec;

/** Only relay capabilities, a public certificate and already sealed packets.
 * Never stores the RSA decryption key, profile, history or journal. */
final class JobCache {
    private static final String ALIAS="couple-transport-job-v1";
    private static final int MAX=9*1024*1024;
    private static AtomicFile file(Context c){
        return new AtomicFile(new File(c.getNoBackupFilesDir(),"delivery.job"));
    }
    private static SecretKey key(boolean create)throws Exception{
        var store=KeyStore.getInstance("AndroidKeyStore");store.load(null);
        if(!store.containsAlias(ALIAS)&&create){
            var g=KeyGenerator.getInstance("AES","AndroidKeyStore");
            g.init(new KeyGenParameterSpec.Builder(ALIAS,KeyProperties.PURPOSE_ENCRYPT|KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
            return g.generateKey();
        }
        return (SecretKey)store.getKey(ALIAS,null);
    }
    static synchronized void clear(Context c){
        file(c).delete();
    }
    static synchronized void save(Context c,BackgroundService.Session s)throws Exception{
        if(s.relay==null||s!=BackgroundService.active)return;
        var bytes=new ByteArrayOutputStream();
        try(var out=new DataOutputStream(bytes)){
            out.writeUTF(s.scope.epoch());out.writeUTF(s.scope.sender());out.writeUTF(s.scope.recipient());
            out.write(s.tokens);
            byte[] cert=s.inbox.sender().getEncoded();
            out.writeInt(cert.length);out.write(cert);
            var packets=s.packets;
            out.writeInt(packets.size());
            for(var item:packets.entrySet()){
                out.writeUTF(item.getKey());out.writeInt(item.getValue().length);out.write(item.getValue());
            }
        }
        if(bytes.size()>MAX-28)throw new IOException("Job size");
        var cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,key(true));
        var f=file(c);
        var output=f.startWrite();
        try{
            output.write(cipher.getIV());output.write(cipher.doFinal(bytes.toByteArray()));
            output.getFD().sync();f.finishWrite(output);
        }catch(Exception failure){f.failWrite(output);throw failure;}
    }
    static synchronized BackgroundService.Session restore(Context c)throws Exception{
        var f=file(c);
        if(!f.getBaseFile().exists())return null;
        byte[] data;
        try(var stream=f.openRead()){
            long length=stream.getChannel().size();
            if(length<28||length>MAX)throw new IOException("Job length");
            data=new byte[(int)length];new DataInputStream(stream).readFully(data);
        }
        var cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE,key(false),new GCMParameterSpec(128,data,0,12));
        try(var in=new DataInputStream(new ByteArrayInputStream(cipher.doFinal(data,12,data.length-12)))){
            var scope=new BackgroundEnvelope.Scope(in.readUTF(),in.readUTF(),in.readUTF());
            if(!BackgroundService.remembered(c,scope.epoch()))return null;
            byte[] tokens=new byte[64];in.readFully(tokens);
            int size=in.readInt();
            if(size<1||size>8192)throw new IOException("Certificate length");
            byte[] encoded=new byte[size];in.readFully(encoded);
            var cert=(X509Certificate)CertificateFactory.getInstance("X.509").generateCertificate(new ByteArrayInputStream(encoded));
            if(!scope.recipient().equals(LanTls.fingerprint(cert)))throw new IOException("Peer changed");
            var inbox=new BackgroundAtomicInbox(c.getNoBackupFilesDir(),scope.reversed(),cert);
            var s=new BackgroundService.Session(null,null,scope,inbox,null);
            s.relay=new InternetRelay(tokens,InternetRelay::https);
            int count=in.readInt();
            if(count<0||count>32)throw new IOException("Queue bound");
            var packets=new LinkedHashMap<String,byte[]>();
            for(int i=0;i<count;i++){
                String id=in.readUTF();int n=in.readInt();
                if(!LanState.validId(id)||n<1||n>BackgroundEnvelope.MAX_PACKET)throw new IOException("Invalid packet");
                byte[] packet=new byte[n];in.readFully(packet);packets.put(id,packet);
            }
            if(in.read()!=-1)throw new IOException("Trailing job bytes");
            s.packets=packets;
            return s;
        }
    }
}
