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
    // Keep exact UUID + SHA-256 receipts for the epoch, without storing the
    // textual encoding or deleting completed receipts on a timer. The replay
    // budget is a byte budget separate from ciphertext queue capacity.
    private static final int LEGACY_MAX_SEEN=4096;
    private static final int RECEIPT_BYTES=16+32;
    private static final int MAX_LEDGER_BYTES=4*1024*1024;
    static final int MAX_BYTES=MAX_ITEMS*(BackgroundEnvelope.MAX_PACKET+64)+MAX_LEDGER_BYTES+2048;
    private static final int LEGACY_MAGIC=0x4d434d31; // MCM1
    private static final int MAGIC=0x4d434d32; // MCM2 compact receipts
    interface Disk {
        byte[] read()throws Exception; // null only for explicitly new mailbox
        void commit(byte[] candidate)throws Exception;
    }
    static final class ReplayBudgetExceeded extends IOException {
        ReplayBudgetExceeded(){super("Mailbox replay storage exhausted; preserve receipts");}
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
    private record State(LinkedHashMap<String,byte[]> pending,LinkedHashMap<UUID,byte[]> seen){}
    private static byte[] digest(byte[] packet)throws Exception{
        return MessageDigest.getInstance("SHA-256").digest(packet);
    }
    private static byte[] legacyHash(String text)throws IOException{
        if(!LanState.validPin(text))throw new IOException("Mailbox replay hash");
        byte[] bytes=new byte[32];
        for(int i=0;i<bytes.length;i++)
            bytes[i]=(byte)Integer.parseInt(text.substring(i*2,i*2+2),16);
        return bytes;
    }
    private State read()throws Exception{
        byte[] raw=disk.read();
        if(raw==null){
            if(!create)throw new IOException("Missing enrolled mailbox");
            return new State(new LinkedHashMap<>(),new LinkedHashMap<>());
        }
        if(raw.length>MAX_BYTES)throw new IOException("Mailbox size");
        try(DataInputStream in=new DataInputStream(new ByteArrayInputStream(raw))){
            int magic=in.readInt();
            if((magic!=MAGIC&&magic!=LEGACY_MAGIC)||!scope.epoch().equals(in.readUTF())||
                !scope.sender().equals(in.readUTF())||!scope.recipient().equals(in.readUTF()))
                throw new IOException("Mailbox scope");
            int count=in.readInt();
            if(count<0||(long)count*RECEIPT_BYTES>MAX_LEDGER_BYTES||
                (magic==LEGACY_MAGIC&&count>LEGACY_MAX_SEEN)||
                (magic==MAGIC&&(long)count*RECEIPT_BYTES+4>in.available()))
                throw new IOException("Mailbox replay size");
            var seen=new LinkedHashMap<UUID,byte[]>();
            for(int i=0;i<count;i++){
                UUID id;byte[] hash;
                if(magic==LEGACY_MAGIC){
                    String text=in.readUTF();
                    if(!LanState.validId(text))throw new IOException("Mailbox replay id");
                    id=UUID.fromString(text);hash=legacyHash(in.readUTF());
                }else{
                    id=new UUID(in.readLong(),in.readLong());
                    hash=new byte[32];in.readFully(hash);
                }
                if(seen.put(id,hash)!=null)throw new IOException("Mailbox replay entry");
            }
            count=in.readInt();
            if(count<0||count>MAX_ITEMS)throw new IOException("Mailbox queue bound");
            var pending=new LinkedHashMap<String,byte[]>();
            for(int i=0;i<count;i++){
                String id=in.readUTF();int n=in.readInt();
                if(!LanState.validId(id)||n<1||n>BackgroundEnvelope.MAX_PACKET)throw new IOException("Mailbox item");
                byte[] packet=new byte[n];in.readFully(packet);
                var verified=BackgroundEnvelope.verify(packet,scope,sender);
                if(!id.equals(verified.id())||!Arrays.equals(digest(packet),seen.get(UUID.fromString(id)))||pending.put(id,packet)!=null)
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
            if((long)state.seen().size()*RECEIPT_BYTES>MAX_LEDGER_BYTES)
                throw new ReplayBudgetExceeded();
            out.writeInt(state.seen().size());
            for(var entry:state.seen().entrySet()){
                out.writeLong(entry.getKey().getMostSignificantBits());
                out.writeLong(entry.getKey().getLeastSignificantBits());
                out.write(entry.getValue());
            }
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
        State state=read();UUID id=UUID.fromString(verified.id());
        byte[] hash=digest(stable),known=state.seen().get(id);
        if(known!=null){
            if(!Arrays.equals(known,hash))throw new IOException("Conflicting envelope identity");
            return Arrival.DUPLICATE;
        }
        if(state.pending().size()>=MAX_ITEMS)
            throw new IOException("Mailbox queue full; preserve pending envelopes");
        if(((long)state.seen().size()+1)*RECEIPT_BYTES>MAX_LEDGER_BYTES)
            throw new ReplayBudgetExceeded();
        state.seen().put(id,hash);state.pending().put(verified.id(),stable);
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
