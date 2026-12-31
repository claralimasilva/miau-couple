package br.com.miauapps.miau_couple;

import java.io.*;
import java.security.MessageDigest;
import java.security.cert.X509Certificate;
import java.util.*;

/** Bounded durable ciphertext inbox. A transport receipt is NOT a journal
 * acknowledgement. The unlocked importer removes an item only after its
 * application transaction is durable. Store implementations must serialize
 * all access to one mailbox and verify the exact committed bytes. */
final class BackgroundMailbox {
    static final int MAX_ITEMS=16;
    static final int MAX_SEEN=4096;
    static final int MAX_BYTES=MAX_ITEMS*BackgroundEnvelope.MAX_PACKET+MAX_SEEN*128+2048;
    private static final int MAGIC=0x4d434d31;
    interface Disk {
        byte[] read()throws Exception; // null only for explicitly new mailbox
        void commit(byte[] candidate)throws Exception;
    }
    enum Arrival { STORED, DUPLICATE }
    record Item(String id,byte[] packet){
        Item{packet=packet.clone();}
        @Override public byte[] packet(){return packet.clone();}
    }
    private final Disk disk;
    private final BackgroundEnvelope.Scope scope;
    private final X509Certificate sender;
    private final boolean create;

    BackgroundMailbox(Disk disk,BackgroundEnvelope.Scope scope,X509Certificate sender,boolean create){
        this.disk=disk;this.scope=scope;this.sender=sender;this.create=create;
    }
    private record State(LinkedHashMap<String,byte[]> pending,LinkedHashMap<String,String> seen){}
    private static String digest(byte[] packet)throws Exception{
        return LanState.hex(MessageDigest.getInstance("SHA-256").digest(packet),32);
    }
    private State read()throws Exception{
        byte[] raw=disk.read();
        if(raw==null){
            if(!create)throw new IOException("Missing enrolled mailbox");
            return new State(new LinkedHashMap<>(),new LinkedHashMap<>());
        }
        if(raw.length>MAX_BYTES)throw new IOException("Mailbox size");
        try(DataInputStream in=new DataInputStream(new ByteArrayInputStream(raw))){
            if(in.readInt()!=MAGIC||!scope.epoch().equals(in.readUTF())||
                !scope.sender().equals(in.readUTF())||!scope.recipient().equals(in.readUTF()))
                throw new IOException("Mailbox scope");
            int count=in.readInt();
            if(count<0||count>MAX_SEEN)throw new IOException("Mailbox replay bound");
            var seen=new LinkedHashMap<String,String>();
            for(int i=0;i<count;i++){
                String id=in.readUTF(),hash=in.readUTF();
                if(!LanState.validId(id)||!LanState.validPin(hash)||seen.put(id,hash)!=null)
                    throw new IOException("Mailbox replay entry");
            }
            count=in.readInt();
            if(count<0||count>MAX_ITEMS)throw new IOException("Mailbox queue bound");
            var pending=new LinkedHashMap<String,byte[]>();
            for(int i=0;i<count;i++){
                String id=in.readUTF();int n=in.readInt();
                if(!LanState.validId(id)||n<1||n>BackgroundEnvelope.MAX_PACKET)throw new IOException("Mailbox item");
                byte[] packet=new byte[n];in.readFully(packet);
                var verified=BackgroundEnvelope.verify(packet,scope,sender);
                if(!id.equals(verified.id())||!digest(packet).equals(seen.get(id))||pending.put(id,packet)!=null)
                    throw new IOException("Mailbox authentication");
            }
            if(in.read()!=-1)throw new IOException("Mailbox trailing bytes");
            return new State(pending,seen);
        }
    }
    private void commit(State state)throws Exception{
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();
        try(DataOutputStream out=new DataOutputStream(bytes)){
            out.writeInt(MAGIC);out.writeUTF(scope.epoch());out.writeUTF(scope.sender());out.writeUTF(scope.recipient());
            out.writeInt(state.seen().size());
            for(var entry:state.seen().entrySet()){out.writeUTF(entry.getKey());out.writeUTF(entry.getValue());}
            out.writeInt(state.pending().size());
            for(var entry:state.pending().entrySet()){
                out.writeUTF(entry.getKey());out.writeInt(entry.getValue().length);out.write(entry.getValue());
            }
        }
        byte[] raw=bytes.toByteArray();
        if(raw.length>MAX_BYTES)throw new IOException("Mailbox size");
        disk.commit(raw);
        if(!Arrays.equals(raw,disk.read()))throw new IOException("Mailbox commit not confirmed");
    }
    synchronized void initialize()throws Exception{
        State state=read();if(disk.read()==null)commit(state);
    }
    synchronized Arrival receive(byte[] packet)throws Exception{
        var verified=BackgroundEnvelope.verify(packet,scope,sender);
        byte[] stable=verified.packet();
        State state=read();String hash=digest(stable),known=state.seen().get(verified.id());
        if(known!=null){
            if(!known.equals(hash))throw new IOException("Conflicting envelope identity");
            return Arrival.DUPLICATE;
        }
        if(state.pending().size()>=MAX_ITEMS||state.seen().size()>=MAX_SEEN)
            throw new IOException("Mailbox full; preserve pending envelopes");
        state.seen().put(verified.id(),hash);state.pending().put(verified.id(),stable);
        commit(state);
        return Arrival.STORED;
    }
    synchronized List<Item> pending()throws Exception{
        List<Item> result=new ArrayList<>();
        for(var entry:read().pending().entrySet())result.add(new Item(entry.getKey(),entry.getValue()));
        return List.copyOf(result);
    }
    /** Called only after durable authorized application, never on download. */
    synchronized void applied(Item item)throws Exception{
        State state=read();byte[] existing=state.pending().get(item.id());
        if(existing==null)return;
        if(!Arrays.equals(existing,item.packet()))throw new IOException("Mailbox item changed");
        state.pending().remove(item.id());commit(state);
    }
}
