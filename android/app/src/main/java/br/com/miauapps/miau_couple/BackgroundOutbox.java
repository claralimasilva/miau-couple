package br.com.miauapps.miau_couple;

import java.io.*;
import java.security.*;
import java.security.spec.X509EncodedKeySpec;
import java.util.*;

/** Only opened in the unlocked vault. The service gets sealed packets alone. */
final class BackgroundOutbox {
    record Entry(SharedJournal.Message message, byte[] digest, byte[] packet) {}
    final List<Entry> entries = new ArrayList<>();

    static PublicKey exchange(DataInputStream in, DataOutputStream out, PublicKey own)
            throws Exception {
        byte[] bytes = own.getEncoded();
        out.writeInt(0x4d434b31);
        out.writeInt(bytes.length);
        out.write(bytes);
        out.flush();
        if (in.readInt()!=0x4d434b31) throw new IOException("Wrong enrollment protocol");
        int length=in.readInt();
        if(length<384 || length>640) throw new IOException("Public key size");
        byte[] encoded=new byte[length];
        in.readFully(encoded);
        PublicKey peer=KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(encoded));
        if(!(peer instanceof java.security.interfaces.RSAPublicKey rsa) ||
           rsa.getModulus().bitLength()!=3072 || Arrays.equals(encoded,bytes))
            throw new IOException("Invalid recipient");
        return peer;
    }

    // Version 8 denotes silent control/receipt traffic. A signed opaque
    // UUID never contains a record ID, category or any user data.
    static String packetId(SharedJournal.Message msg) {
        String id=UUID.randomUUID().toString();
        if(msg instanceof SharedJournal.Change change && !change.deleted())return id;
        return id.substring(0,14)+"8"+id.substring(15);
    }

    static BackgroundOutbox decode(byte[] data)throws Exception {
        var queue=new BackgroundOutbox();
        if(data==null)return queue;
        try(var in=new DataInputStream(new ByteArrayInputStream(data))){
            int count=in.readInt();
            if(count<0||count>32)throw new IOException("Outbox limit");
            for(int i=0;i<count;i++){
                var msg=SharedJournal.readMessage(in);
                byte[] digest=new byte[32];in.readFully(digest);
                int n=in.readInt();
                if(n<1||n>BackgroundEnvelope.MAX_PACKET)throw new IOException("Packet size");
                byte[] packet=new byte[n];in.readFully(packet);
                queue.entries.add(new Entry(msg,digest,packet));
            }
            if(in.read()!=-1)throw new IOException("Outbox trailing bytes");
        }
        return queue;
    }
    byte[] encode()throws IOException {
        var buffer=new ByteArrayOutputStream();
        try(var out=new DataOutputStream(buffer)){
            out.writeInt(entries.size());
            for(var entry:entries){
                SharedJournal.writeMessage(out,entry.message());
                out.write(entry.digest());
                out.writeInt(entry.packet().length);out.write(entry.packet());
            }
        }
        return buffer.toByteArray();
    }
    private static boolean authorized(SharedJournal journal,SharedJournal.Receipt receipt){
        try{return journal.currentProof(receipt.category(),receipt.subject()).equals(receipt.fence());}
        catch(IllegalArgumentException retired){return false;}
    }
    // Durable journal is authoritative. Never recreate an old grant or revision.
    Map<String,byte[]> prepare(SharedJournal journal, LanTls.Identity identity,
            PublicKey peer, Set<String> stored, SharedJournal.Receipt receipt)throws Exception {
        return prepare(journal,identity,peer,stored,receipt,false);
    }
    Map<String,byte[]> prepare(SharedJournal journal,LanTls.Identity identity,
            PublicKey peer,Set<String> stored,SharedJournal.Receipt receipt,boolean internet)throws Exception {
        var scope=new BackgroundEnvelope.Scope(journal.epoch(),journal.own(),journal.peer());
        if(journal.reconnectPaused())throw new IOException("Paused");
        var pending=journal.pending();
        var packets=new LinkedHashMap<String,byte[]>();
        var wanted=new LinkedHashSet<SharedJournal.Message>();
        for(var entry:entries){
            if(entry.message() instanceof SharedJournal.Receipt r && authorized(journal,r)
                && !stored.contains(BackgroundEnvelope.verify(entry.packet(),scope,identity.certificate()).id()))
                wanted.add(r);
        }
        if(receipt!=null){
            if(!authorized(journal,receipt))throw new IOException("Receipt retired");
            wanted.add(receipt);
        }
        if(wanted.size()>16)throw new IOException("Pending receipts full");
        if(internet && wanted.isEmpty() && pending.isEmpty() &&
            journal.consentFrames().stream().anyMatch(c->c.value().number()>0))
            wanted.add(journal.consentFrames().get(0));
        for(var change:pending){
            if(wanted.size()>=32)break;
            wanted.add(change);
        }
        var next=new ArrayList<Entry>();
        for(var msg:wanted){
            byte[] packet=null;
            byte[] plain=BackgroundBatch.encode(journal,msg);
            byte[] digest;
            try{
                digest=MessageDigest.getInstance("SHA-256").digest(plain);
                for(var entry:entries)if(entry.message().equals(msg)&&Arrays.equals(digest,entry.digest()))
                    packet=entry.packet();
                if(packet==null)packet=BackgroundEnvelope.seal(scope,packetId(msg),plain,peer,identity);
            }finally{Arrays.fill(plain,(byte)0);}
            String id=BackgroundEnvelope.verify(packet,scope,identity.certificate()).id();
            next.add(new Entry(msg,digest,packet));
            if(!stored.contains(id))packets.put(id,packet);
        }
        entries.clear();entries.addAll(next);
        return packets;
    }
}
