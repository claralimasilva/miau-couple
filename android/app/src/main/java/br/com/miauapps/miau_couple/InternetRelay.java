package br.com.miauapps.miau_couple;

import java.io.*;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;
import javax.net.ssl.HttpsURLConnection;

/** No plaintext messages, profile, vault keys or login credentials cross this API. */
final class InternetRelay {
    private static final String URL_RPC="https://gpdlrimrskohvgcanuod.supabase.co/rest/v1/rpc/couple_mail_v1";
    private static final String URL_PUSH="https://gpdlrimrskohvgcanuod.supabase.co/rest/v1/rpc/couple_push_v1";
    private static final String URL_PUSH_BIND="https://gpdlrimrskohvgcanuod.supabase.co/functions/v1/push-bind";
    private static final String URL_PUSH_NOTIFY="https://gpdlrimrskohvgcanuod.supabase.co/functions/v1/push-notify";
    // Supabase public project identifier. Mailbox access requires a separate random capability.
    private static final String PUBLISHABLE="sb_publishable_s_rss8MaInl5RhnhbaltRQ_ey0oqBMM";
    interface Rpc { String call(String operation,String capability,String id,String body)throws Exception; }
    interface Wake { void notify(String capability,String id); }
    private final String incoming,outgoing;
    private final Rpc rpc;
    private final Wake wake;
    private final Map<String,Long> retryAt=new HashMap<>();
    private Map<String,byte[]> last;

    InternetRelay(byte[] binding,Rpc rpc)throws IOException{
        this(binding,rpc,InternetRelay::notifyPush);
    }
    InternetRelay(byte[] binding,Rpc rpc,Wake wake)throws IOException{
        if(binding.length!=64)throw new IOException("Mailbox binding");
        incoming=LanState.hex(Arrays.copyOfRange(binding,0,32),32);
        outgoing=LanState.hex(Arrays.copyOfRange(binding,32,64),32);
        if(incoming.equals(outgoing))throw new IOException("Reflected mailbox");
        this.rpc=rpc;this.wake=Objects.requireNonNull(wake);
    }
    String incomingCap(){return incoming;}
    // Only an explicitly confirmed remote QR can replace a legacy random
    // mailbox capability with a capability derived from recipient-owned
    // push credentials. Routing changes, never the journal or encryption key.
    static byte[] incomingForPair(byte[] previous,byte[] derived,boolean remoteRepair)throws IOException{
        if(previous!=null&&previous.length!=64)throw new IOException("Mailbox binding");
        if(derived!=null&&derived.length!=32)throw new IOException("Push proof length");
        if(derived!=null&&(previous==null||remoteRepair))return derived.clone();
        if(previous!=null)return Arrays.copyOf(previous,32);
        byte[] local=new byte[32];new SecureRandom().nextBytes(local);return local;
    }
    enum Registration { READY, REPAIR, PENDING }
    static Registration registration(int code,String body){
        if(code!=200)return Registration.PENDING;
        String value=body==null?"":body.trim();
        if(value.equals("\"ok\""))return Registration.READY;
        if(value.equals("\"unbound\"")||value.equals("\"denied\""))return Registration.REPAIR;
        return Registration.PENDING;
    }
    static byte[] exchange(DataInputStream in,DataOutputStream out,byte[] local)throws Exception{
        if(local.length!=32)throw new IOException("Mailbox length");
        out.writeInt(0x4d435231);out.write(local);out.flush();
        if(in.readInt()!=0x4d435231)throw new IOException("Mailbox protocol");
        byte[] binding=Arrays.copyOf(local,64);in.readFully(binding,32,32);
        if(Arrays.equals(local,Arrays.copyOfRange(binding,32,64)))throw new IOException("Reflected mailbox");
        return binding;
    }
    static String https(String op,String cap,String id,String body)throws Exception{
        return request(URL_RPC,op,cap,id,body);
    }
    static String pairing(String op,String cap,String actor,String body)throws Exception{
        return request(URL_RPC.replace("couple_mail_v1","couple_pair_v1"),op,cap,actor,body);
    }
    static int bindPush(String pairCap,String pairActor,String cap,String authHash,String boxNonce){
        if(pairCap==null||pairActor==null||cap==null||authHash==null||boxNonce==null
            ||!pairCap.matches("[a-f0-9]{64}")||!pairActor.matches("[a-f0-9]{64}")
            ||!cap.matches("[a-f0-9]{64}")||!authHash.matches("[a-f0-9]{64}")
            ||!boxNonce.matches("[a-f0-9]{64}")
            ||pairCap.equals(pairActor))return -1;
        try{
            return postJson(URL_PUSH_BIND,
                "{\"pair_cap\":\""+pairCap+"\",\"pair_actor\":\""+pairActor
                +"\",\"cap\":\""+cap+"\",\"auth_hash\":\""+authHash
                +"\",\"box_nonce\":\""+boxNonce+"\"}");
        }catch(Exception ignored){return 0;}
    }
    static Registration registerPushToken(String cap,String auth,String token){
        if(cap==null||auth==null||token==null||auth.equals(cap)||
            !cap.matches("[a-f0-9]{64}")||!auth.matches("[a-f0-9]{64}")||
            !token.matches("[A-Za-z0-9_.:-]{32,4096}"))return Registration.PENDING;
        try{
            var reply=postJsonReply(URL_PUSH,"{\"op\":\"register\",\"cap\":\""+cap+"\",\"auth\":\""+auth+"\",\"token\":\""+token+"\"}",true);
            return registration(reply.code(),reply.body());
        }catch(Exception ignored){return Registration.PENDING;}
    }
    static void clearPushToken(String cap,String auth){
        if(cap==null||auth==null||auth.equals(cap))return;
        try{
            postJson(URL_PUSH,"{\"op\":\"clear\",\"cap\":\""+cap+"\",\"auth\":\""+auth+"\",\"token\":\"\"}");
        }catch(Exception ignored){/* Best-effort push cleanup. */}
    }
    private static void notifyPush(String cap,String mid){
        try{
            postJson(URL_PUSH_NOTIFY,"{\"cap\":\""+cap+"\",\"mid\":\""+mid+"\"}");
        }catch(Exception ignored){/* Delivery already succeeded; periodic sync remains active. */}
    }
    private record PostReply(int code,String body){}
    private static int postJson(String endpoint,String json)throws Exception{
        return postJsonReply(endpoint,json,false).code();
    }
    private static PostReply postJsonReply(String endpoint,String json,boolean readBody)throws Exception{
        byte[] bytes=json.getBytes(StandardCharsets.US_ASCII);
        HttpsURLConnection connection=(HttpsURLConnection)java.net.URI.create(endpoint).toURL().openConnection();
        try{
            connection.setConnectTimeout(5000);connection.setReadTimeout(5000);
            connection.setInstanceFollowRedirects(false);connection.setUseCaches(false);
            connection.setRequestMethod("POST");connection.setDoOutput(true);
            connection.setRequestProperty("Content-Type","application/json");
            connection.setRequestProperty("apikey",PUBLISHABLE);
            connection.setFixedLengthStreamingMode(bytes.length);
            try(OutputStream out=connection.getOutputStream()){out.write(bytes);}
            int status=connection.getResponseCode();
            if(!readBody||status!=200)return new PostReply(status,"");
            try(var in=connection.getInputStream()){
                var body=new ByteArrayOutputStream();
                byte[] buf=new byte[128];
                for(int n;(n=in.read(buf))!=-1;){
                    if(body.size()+n>256)return new PostReply(status,"");
                    body.write(buf,0,n);
                }
                return new PostReply(status,new String(body.toByteArray(),StandardCharsets.US_ASCII));
            }
        }finally{connection.disconnect();}
    }
    private static String request(String endpoint,String op,String cap,String id,String body)throws Exception{
        // Values are internally generated ASCII tokens, UUIDs or unwrapped Base64.
        String json="{\"op\":\""+op+"\",\"cap\":\""+cap+"\",\"mid\":\""+id+"\",\"body\":\""+body+"\"}";
        byte[] bytes=json.getBytes(StandardCharsets.US_ASCII);
        HttpsURLConnection connection=(HttpsURLConnection)java.net.URI.create(endpoint).toURL().openConnection();
        try{
            connection.setConnectTimeout(8000);connection.setReadTimeout(12000);
            connection.setInstanceFollowRedirects(false);connection.setUseCaches(false);
            connection.setRequestMethod("POST");connection.setDoOutput(true);
            connection.setRequestProperty("Content-Type","application/json");
            connection.setRequestProperty("apikey",PUBLISHABLE);
            connection.setFixedLengthStreamingMode(bytes.length);
            try(OutputStream out=connection.getOutputStream()){out.write(bytes);}
            if(connection.getResponseCode()!=200)throw new IOException("Relay unavailable");
            try(var stream=connection.getInputStream()){
                var result=new ByteArrayOutputStream();
                byte[] buf=new byte[4096];
                for(int n;(n=stream.read(buf))!=-1;){
                    if(result.size()+n>353000)throw new IOException("Response bound");
                    result.write(buf,0,n);
                }
                String value=new String(result.toByteArray(),StandardCharsets.US_ASCII).trim();
                if(value.length()<2||value.charAt(0)!='"'||value.charAt(value.length()-1)!='"')
                    throw new IOException("Relay response");
                return value.substring(1,value.length()-1).replace("\\/","/");
            }
        }finally{connection.disconnect();}
    }
    void send(Map<String,byte[]> packets,Set<String> stored,BackgroundWire.Current gate,long now)throws Exception{
        if(packets!=last){
            gate.check();
            if(!"ok".equals(rpc.call("trim",outgoing,"",String.join(",",packets.keySet()))))
                throw new IOException("Queue reconciliation failed");
            retryAt.keySet().retainAll(packets.keySet());
            last=packets;
        }
        for(var entry:packets.entrySet()){
            String id=entry.getKey();
            if(stored.contains(id)||retryAt.getOrDefault(id,0L)>now)continue;
            gate.check();
            String result=rpc.call("put",outgoing,id,Base64.getEncoder().encodeToString(entry.getValue()));
            gate.check();
            if("stored".equals(result))stored.add(id);
            else if("queued".equals(result)){
                retryAt.put(id,now+120000);
                if(UUID.fromString(id).version()==4)wake.notify(outgoing,id);
            }
            else throw new IOException("Upload deferred");
        }
    }
    boolean receive(BackgroundEnvelope.Scope scope,java.security.cert.X509Certificate sender,
             BackgroundWire.Inbox inbox,BackgroundWire.Current gate,BackgroundWire.Stored notice)throws Exception{
        gate.check();
        String data=rpc.call("next",incoming,"","");
        if("empty".equals(data))return false;
        if(data.length()>352256)throw new IOException("Relay packet size");
        byte[] packet=Base64.getDecoder().decode(data);
        var checked=BackgroundEnvelope.verify(packet,scope,sender);
        gate.check();
        var arrival=inbox.receive(packet);
        gate.check();
        if(arrival==BackgroundMailbox.Arrival.STORED){
            try{notice.newCiphertext();}catch(RuntimeException ignored){}
        }
        String digest=LanState.hex(MessageDigest.getInstance("SHA-256").digest(packet),32);
        if(!"ok".equals(rpc.call("ack",incoming,checked.id(),digest)))throw new IOException("Receipt deferred");
        return true;
    }
    void withdraw()throws Exception{rpc.call("trim",outgoing,"","");}
}
