package br.com.miauapps.miau_couple;

import java.io.*;
import java.nio.ByteBuffer;
import java.security.SecureRandom;
import java.security.cert.X509Certificate;
import java.util.*;
import javax.net.ssl.*;

/** Short-lived ordered transport. The relay sees TLS records only.
 * The invitation UUID is exchanged inside TLS, never as a relay credential. */
final class PairTunnel {
    static final String PREFIX="miau-duo-v1:";
    static final String LINK_PREFIX="miau-duo://conectar/";
    record Invite(String pin,String id,String room){
        Invite {
            if(!LanState.validPin(pin)||!LanState.validId(id)||!LanState.validPin(room))
                throw new IllegalArgumentException("Invalid QR");
        }
        String qr(){return PREFIX+pin+":"+id+":"+room;}
        String link(){return LINK_PREFIX+pin+"/"+id+"/"+room;}
        static Invite parse(String text){
            if(text==null)throw new IllegalArgumentException();
            String value=text.trim();
            if(value.length()>200)throw new IllegalArgumentException();
            if(value.startsWith(PREFIX)){
                String[] parts=value.substring(PREFIX.length()).split(":",-1);
                if(parts.length!=3)throw new IllegalArgumentException();
                return new Invite(parts[0],parts[1],parts[2]);
            }
            if(value.startsWith(LINK_PREFIX)){
                String rest=value.substring(LINK_PREFIX.length());
                if(rest.endsWith("/"))rest=rest.substring(0,rest.length()-1);
                String[] parts=rest.split("/",-1);
                if(parts.length!=3)throw new IllegalArgumentException();
                return new Invite(parts[0],parts[1],parts[2]);
            }
            throw new IllegalArgumentException();
        }
    }
    static String token(){
        byte[] b=new byte[32];new SecureRandom().nextBytes(b);
        return LanState.hex(b,32);
    }
    interface Check {void run() throws Exception;}
    private final String room,actor=token();
    String room(){return room;}
    String actor(){return actor;}
    private final InternetRelay.Rpc rpc;
    private final Check check;
    private final SSLEngine engine;
    private final ByteBuffer encrypted=ByteBuffer.allocate(32768);
    private final ByteBuffer clear=ByteBuffer.allocate(32768);
    private final ByteBuffer empty=ByteBuffer.allocate(0);
    private int sent,received;
    private boolean opened;
    private final int interval;

    PairTunnel(boolean host,Invite invite,LanTls.Identity identity,String pin,
               InternetRelay.Rpc rpc,Check check,int interval)throws Exception{
        room=invite.room();this.rpc=rpc;this.check=check;this.interval=interval;
        if(!host&&!invite.pin().equals(pin))throw new IOException("Wrong server");
        engine=LanTls.context(identity,pin).createSSLEngine();
        engine.setUseClientMode(!host);
        if(host)engine.setNeedClientAuth(true);
        engine.setEnabledProtocols(new String[]{"TLSv1.3"});
        clear.limit(0);
    }

    private String call(String op,String payload)throws IOException{
        try{
            check.run();
            String reply=rpc.call(op,room,actor,payload);
            check.run();
            if("expired".equals(reply))throw new IOException("Expired QR");
            if("used".equals(reply))throw new IOException("Used QR");
            return reply;
        }catch(IOException e){throw e;}
        catch(Exception e){throw new IOException("Pairing interrupted",e);}
    }
    void open()throws IOException{
        if(!"ok".equals(call(engine.getUseClientMode()?"join":"open","")))throw new IOException("Relay unavailable");
        opened=true;
    }
    void cancel(){
        if(opened)try{rpc.call("cancel",room,actor,"");}catch(Exception ignored){}
    }
    private void wrap(ByteBuffer plain)throws IOException{
        encrypted.clear();
        SSLEngineResult result=engine.wrap(plain,encrypted);
        if(result.getStatus()!=SSLEngineResult.Status.OK)throw new IOException("TLS write failed");
        if(encrypted.position()==0)return;
        String body=Base64.getEncoder().encodeToString(Arrays.copyOf(encrypted.array(),encrypted.position()));
        if(!"ok".equals(call("w"+sent++,body)))throw new IOException("Relay write failed");
    }
    private void unwrap()throws IOException{
        String response;
        while("empty".equals(response=call("r"+received,""))){
            try{Thread.sleep(interval);}catch(InterruptedException stop){Thread.currentThread().interrupt();throw new IOException(stop);}
        }
        received++;
        byte[] bytes=Base64.getDecoder().decode(response);
        if(bytes.length<5||bytes.length>32768)throw new IOException("Invalid TLS flight");
        ByteBuffer input=ByteBuffer.wrap(bytes);
        clear.clear();
        while(input.hasRemaining()){
            var result=engine.unwrap(input,clear);
            if(result.getStatus()!=SSLEngineResult.Status.OK||result.bytesConsumed()==0)
                throw new IOException("TLS read failed");
            tasks();
        }
        clear.flip();
    }
    private void tasks(){
        Runnable task;
        while((task=engine.getDelegatedTask())!=null)task.run();
    }
    X509Certificate handshake()throws IOException{
        engine.beginHandshake();
        for(int steps=0;steps<80;steps++){
            switch(engine.getHandshakeStatus()){
                case NEED_TASK -> tasks();
                case NEED_WRAP -> wrap(empty);
                case NEED_UNWRAP -> unwrap();
                case FINISHED, NOT_HANDSHAKING -> {
                    var session=engine.getSession();
                    if(!"TLSv1.3".equals(session.getProtocol()))throw new SSLException("Expected TLS 1.3");
                    return (X509Certificate)session.getPeerCertificates()[0];
                }
                default -> throw new SSLException("Unsupported handshake");
            }
        }
        throw new SSLException("Handshake limit");
    }
    DataInputStream input(){
        return new DataInputStream(new InputStream(){
            @Override public int read()throws IOException{
                byte[] b=new byte[1];read(b,0,1);return b[0]&255;
            }
            @Override public int read(byte[] b,int offset,int size)throws IOException{
                if(size==0)return 0;
                while(!clear.hasRemaining()){
                    if(engine.getHandshakeStatus()==SSLEngineResult.HandshakeStatus.NEED_WRAP)wrap(empty);
                    else unwrap();
                }
                int length=Math.min(size,clear.remaining());
                clear.get(b,offset,length);return length;
            }
        });
    }
    DataOutputStream output(){
        return new DataOutputStream(new BufferedOutputStream(new OutputStream(){
            @Override public void write(int b)throws IOException{write(new byte[]{(byte)b},0,1);}
            @Override public void write(byte[] b,int offset,int size)throws IOException{
                ByteBuffer plain=ByteBuffer.wrap(b,offset,size);
                while(plain.hasRemaining()){
                    int before=plain.position();wrap(plain);
                    if(plain.position()==before)throw new SSLException("TLS write stalled");
                }
            }
        }));
    }
}
