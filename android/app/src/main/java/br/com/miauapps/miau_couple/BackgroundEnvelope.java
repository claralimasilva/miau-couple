package br.com.miauapps.miau_couple;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.cert.X509Certificate;
import java.security.interfaces.RSAKey;
import java.security.spec.MGF1ParameterSpec;
import java.util.*;
import javax.crypto.*;
import javax.crypto.spec.*;

/** Opaque transport envelope. No personal vault key, category, subject or
 * plaintext is present in the transport header. Public keys MUST be bound
 * to the existing human-confirmed mutual TLS pairing before enrollment. */
final class BackgroundEnvelope {
    private static final int MAGIC=0x4d434231; // MCB1
    static final int MAX_PLAIN=256*1024;
    static final int MAX_PACKET=MAX_PLAIN+2048;
    private static final int NONCE=12;
    private static final OAEPParameterSpec OAEP=new OAEPParameterSpec(
        "SHA-256","MGF1",MGF1ParameterSpec.SHA256,PSource.PSpecified.DEFAULT);
    private static final SecureRandom RNG=new SecureRandom();
    private BackgroundEnvelope(){}

    record Scope(String epoch,String sender,String recipient) {
        Scope {
            if(!LanState.validId(epoch)||!LanState.validPin(sender)||
                !LanState.validPin(recipient)||sender.equals(recipient))
                throw new IllegalArgumentException("Background scope");
        }
        Scope reversed(){return new Scope(epoch,recipient,sender);}
    }
    record Verified(Scope scope,String id,byte[] packet) {
        Verified {packet=packet.clone();}
        @Override public byte[] packet(){return packet.clone();}
    }
    private record Parts(Scope scope,String id,byte[] header,byte[] wrapped,
                         byte[] nonce,byte[] encrypted,byte[] signature,byte[] signed) {}

    static KeyPair encryptionKey() throws GeneralSecurityException {
        KeyPairGenerator generator=KeyPairGenerator.getInstance("RSA");
        generator.initialize(3072,RNG);
        return generator.generateKeyPair();
    }
    private static void rsa(Key key) throws GeneralSecurityException {
        if(!(key instanceof RSAKey r)||r.getModulus().bitLength()!=3072)
            throw new GeneralSecurityException("Background RSA key");
    }
    private static byte[] random(int count){byte[] b=new byte[count];RNG.nextBytes(b);return b;}
    private static void fixed(DataOutputStream out,String value)throws IOException{
        out.write(value.getBytes(StandardCharsets.US_ASCII));
    }
    private static String fixed(DataInputStream in,int size)throws IOException{
        byte[] b=new byte[size];in.readFully(b);return new String(b,StandardCharsets.US_ASCII);
    }
    private static byte[] field(DataInputStream in,int min,int max)throws IOException{
        int n=in.readInt();if(n<min||n>max)throw new IOException("Background field length");
        byte[] b=new byte[n];in.readFully(b);return b;
    }
    private static void field(DataOutputStream out,byte[] value)throws IOException{
        out.writeInt(value.length);out.write(value);
    }
    private static byte[] header(Scope scope,String id)throws IOException{
        if(!LanState.validId(id))throw new IOException("Background envelope identity");
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();
        try(DataOutputStream out=new DataOutputStream(bytes)){
            out.writeInt(MAGIC);fixed(out,scope.epoch());fixed(out,scope.sender());
            fixed(out,scope.recipient());fixed(out,id);
        }
        return bytes.toByteArray();
    }
    private static byte[] signed(byte[] header,byte[] wrapped,byte[] nonce,byte[] encrypted)throws IOException{
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();
        try(DataOutputStream out=new DataOutputStream(bytes)){
            out.write(header);field(out,wrapped);out.write(nonce);field(out,encrypted);
        }
        return bytes.toByteArray();
    }
    static byte[] seal(Scope scope,String id,byte[] plain,PublicKey recipientKey,
                       LanTls.Identity signer)throws Exception {
        if(plain==null||plain.length==0||plain.length>MAX_PLAIN)
            throw new IOException("Background payload size");
        if(!scope.sender().equals(LanTls.fingerprint(signer.certificate())))
            throw new GeneralSecurityException("Wrong local signer");
        rsa(recipientKey);
        byte[] key=random(32);
        try{
            byte[] h=header(scope,id),nonce=random(NONCE);
            Cipher wrap=Cipher.getInstance("RSA/ECB/OAEPPadding");
            wrap.init(Cipher.ENCRYPT_MODE,recipientKey,OAEP,RNG);
            byte[] wrapped=wrap.doFinal(key);
            Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE,new SecretKeySpec(key,"AES"),new GCMParameterSpec(128,nonce));
            cipher.updateAAD(h);
            byte[] encrypted=cipher.doFinal(plain), signed=signed(h,wrapped,nonce,encrypted);
            Signature signature=Signature.getInstance("SHA256withECDSA");
            signature.initSign(signer.key(),RNG);signature.update(signed);
            ByteArrayOutputStream bytes=new ByteArrayOutputStream();
            try(DataOutputStream out=new DataOutputStream(bytes)){
                out.write(signed);field(out,signature.sign());
            }
            byte[] packet=bytes.toByteArray();
            if(packet.length>MAX_PACKET)throw new IOException("Background packet size");
            return packet;
        }finally{Arrays.fill(key,(byte)0);}
    }
    private static Parts parse(byte[] packet)throws IOException{
        if(packet==null||packet.length>MAX_PACKET)throw new IOException("Background packet size");
        try(DataInputStream in=new DataInputStream(new ByteArrayInputStream(packet))){
            if(in.readInt()!=MAGIC)throw new IOException("Background protocol");
            Scope scope=new Scope(fixed(in,36),fixed(in,64),fixed(in,64));
            String id=fixed(in,36);
            byte[] h=header(scope,id),wrapped=field(in,384,384),nonce=new byte[NONCE];
            in.readFully(nonce);
            byte[] encrypted=field(in,17,MAX_PLAIN+16),sig=field(in,8,144);
            if(in.read()!=-1)throw new IOException("Trailing background packet");
            return new Parts(scope,id,h,wrapped,nonce,encrypted,sig,signed(h,wrapped,nonce,encrypted));
        }catch(IllegalArgumentException invalid){throw new IOException("Invalid background scope",invalid);}
    }
    private static Parts authenticate(byte[] packet,Scope expected,X509Certificate sender)throws Exception{
        Parts p=parse(packet);
        if(!expected.equals(p.scope()))throw new GeneralSecurityException("Wrong background pair");
        LanTls.verifyCertificate(new X509Certificate[]{sender},expected.sender());
        Signature sig=Signature.getInstance("SHA256withECDSA");
        sig.initVerify(sender.getPublicKey());sig.update(p.signed());
        if(!sig.verify(p.signature()))throw new GeneralSecurityException("Invalid background signature");
        return p;
    }
    /** The locked receiver checks authenticity without any decryption key. */
    static Verified verify(byte[] packet,Scope expected,X509Certificate sender)throws Exception{
        byte[] stable=packet.clone();
        Parts p=authenticate(stable,expected,sender);
        return new Verified(p.scope(),p.id(),stable);
    }
    /** This method must be called only with the private key opened by the vault. */
    static byte[] open(byte[] packet,Scope expected,X509Certificate sender,PrivateKey recipientKey)throws Exception{
        Parts p=authenticate(packet.clone(),expected,sender);
        rsa(recipientKey);
        Cipher wrap=Cipher.getInstance("RSA/ECB/OAEPPadding");
        wrap.init(Cipher.DECRYPT_MODE,recipientKey,OAEP);
        byte[] key=wrap.doFinal(p.wrapped());
        try{
            if(key.length!=32)throw new GeneralSecurityException("Invalid envelope key");
            Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE,new SecretKeySpec(key,"AES"),new GCMParameterSpec(128,p.nonce()));
            cipher.updateAAD(p.header());
            return cipher.doFinal(p.encrypted());
        }finally{Arrays.fill(key,(byte)0);}
    }
}
