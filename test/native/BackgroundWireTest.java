package br.com.miauapps.miau_couple;

import java.io.*;
import java.net.*;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;

final class BackgroundWireTest {
    static int checks;
    static void check(boolean value) {
        if (!value) throw new AssertionError("Background wire check " + checks);
        checks++;
    }
    static void rejects(BackgroundTransportTest.Action action) throws Exception {
        boolean rejected = false;
        try { action.run(); } catch (Exception expected) { rejected = true; }
        check(rejected);
    }
    static boolean round(LanTls.Identity a, LanTls.Identity b, BackgroundEnvelope.Scope scope,
                         byte[] packet, BackgroundMailbox inbox, AtomicInteger notifications,
                         BackgroundWire.Current gate) throws Exception {
        var pool = Executors.newSingleThreadExecutor();
        try (ServerSocket listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
            listener.setSoTimeout(15000);
            var server = pool.submit(() -> {
                try (Socket raw = listener.accept()) {
                    BackgroundWire.receive(raw,b,scope,inbox::receive,gate,notifications::incrementAndGet);
                    return true;
                } catch (Exception expected) { return false; }
            });
            boolean sent;
            try (Socket raw = new Socket(InetAddress.getLoopbackAddress(),listener.getLocalPort())) {
                BackgroundWire.send(raw,a,scope,packet,()->{});
                sent=true;
            } catch (Exception expected) { sent=false; }
            boolean stored=server.get(20,TimeUnit.SECONDS);
            check(sent==stored);
            return sent;
        } finally { pool.shutdownNow(); }
    }
    public static void main(String[] args) throws Exception {
        var a=BackgroundTransportTest.identity(args[0]);
        var b=BackgroundTransportTest.identity(args[1]);
        var scope=new BackgroundEnvelope.Scope(UUID.randomUUID().toString(),
            LanTls.fingerprint(a.certificate()),LanTls.fingerprint(b.certificate()));
        var key=BackgroundEnvelope.encryptionKey();
        var disk=new BackgroundTransportTest.Disk();
        var inbox=new BackgroundMailbox(disk,scope,a.certificate(),true);
        inbox.initialize();
        var notices=new AtomicInteger();
        var packet=BackgroundEnvelope.seal(scope,UUID.randomUUID().toString(),
            new byte[]{1,2,3},key.getPublic(),a);
        check(round(a,b,scope,packet,inbox,notices,()->{}));
        check(inbox.pending().size()==1 && notices.get()==1);
        check(round(a,b,scope,packet,inbox,notices,()->{}));
        check(inbox.pending().size()==1 && notices.get()==1);
        var next=BackgroundEnvelope.seal(scope,UUID.randomUUID().toString(),
            new byte[]{4,5,6},key.getPublic(),a);
        disk.fail=true;
        check(!round(a,b,scope,next,inbox,notices,()->{}));
        check(inbox.pending().size()==1 && notices.get()==1);
        disk.fail=false;
        check(round(a,b,scope,next,inbox,notices,()->{}));
        check(inbox.pending().size()==2 && notices.get()==2);

        // Import a real authorized journal change, not arbitrary bytes.
        var category=SharedJournal.Category.MOOD;
        var sender=new SharedJournal(scope.epoch(),scope.sender(),scope.recipient()).allow(category,true);
        var receiver=new SharedJournal(scope.epoch(),scope.recipient(),scope.sender()).allow(category,true);
        for(var consent:receiver.consentFrames())sender=sender.accept(consent);
        for(var consent:sender.consentFrames())receiver=receiver.accept(consent);
        sender=sender.queue(UUID.randomUUID().toString(),category,"",false,List.of("2026-12-30","happy"));
        var message=sender.pending().get(0);
        var envelope=BackgroundEnvelope.seal(scope,UUID.randomUUID().toString(),
                BackgroundBatch.encode(sender,message),key.getPublic(),a);
        var importDisk=new BackgroundTransportTest.Disk();
        var incoming=new BackgroundMailbox(importDisk,scope,a.certificate(),true);
        incoming.initialize();incoming.receive(envelope);
        var item=incoming.pending().get(0);
        final class Journal implements BackgroundImport.Journal {
            SharedJournal state;
            boolean locked,fail;
            Journal(SharedJournal state){this.state=state;}
            public void current()throws IOException{if(locked)throw new IOException("Locked");}
            public SharedJournal read(){return state;}
            public void commit(SharedJournal value)throws IOException{
                if(fail)throw new IOException("Synthetic commit failure");state=value;
            }
        }
        var vault=new Journal(receiver);
        var receipts=new ArrayList<SharedJournal.Receipt>();
        BackgroundImport.ReceiptQueue persist=(journal,receipt)->{
            if(!receipts.contains(receipt))receipts.add(receipt);
        };
        vault.locked=true;
        rejects(()->BackgroundImport.apply(item,scope,a.certificate(),key.getPrivate(),
            vault,persist,incoming::applied));
        check(receipts.isEmpty()&&incoming.pending().size()==1);
        vault.locked=false;vault.fail=true;
        rejects(()->BackgroundImport.apply(item,scope,a.certificate(),key.getPrivate(),
            vault,persist,incoming::applied));
        check(receipts.isEmpty()&&incoming.pending().size()==1);
        vault.fail=false;
        rejects(()->BackgroundImport.apply(item,scope,a.certificate(),key.getPrivate(),
            vault,(journal,receipt)->{throw new IOException("Receipt storage failed");},incoming::applied));
        check(receipts.isEmpty()&&incoming.pending().size()==1);
        BackgroundImport.apply(item,scope,a.certificate(),key.getPrivate(),
            vault,persist,incoming::applied);
        check(receipts.size()==1&&incoming.pending().isEmpty());
        check(sender.accept(receipts.get(0)).pending().isEmpty());

        check(UUID.fromString(BackgroundOutbox.packetId(message)).version()==4);
        check(UUID.fromString(BackgroundOutbox.packetId(receipts.get(0))).version()==8);
        check(UUID.fromString(BackgroundOutbox.packetId(sender.consentFrames().get(0))).version()==8);
        var outbox=new BackgroundOutbox();
        var first=outbox.prepare(sender,a,key.getPublic(),Set.of(),null);
        check(first.size()==1);
        var restored=BackgroundOutbox.decode(outbox.encode());
        var retry=restored.prepare(sender,a,key.getPublic(),Set.of(),null);
        check(retry.keySet().equals(first.keySet()));
        check(Arrays.equals(retry.values().iterator().next(),first.values().iterator().next()));
        check(restored.prepare(sender,a,key.getPublic(),first.keySet(),null).isEmpty());
        check(sender.pending().size()==1);
        var newControls=sender.allow(SharedJournal.Category.MEMORY,true);
        check(!restored.prepare(newControls,a,key.getPublic(),first.keySet(),null).isEmpty());
        check(restored.prepare(sender.allow(category,false),a,key.getPublic(),Set.of(),null).isEmpty());
        var paused=sender.pauseReconnect(true);
        rejects(()->outbox.prepare(paused,a,key.getPublic(),Set.of(),null));
        var ackBox=new BackgroundOutbox();
        var ack=ackBox.prepare(vault.state,b,key.getPublic(),Set.of(),receipts.get(0));
        check(ackBox.prepare(vault.state,b,key.getPublic(),Set.of(),receipts.get(0)).keySet().equals(ack.keySet()));
        check(ackBox.prepare(vault.state,b,key.getPublic(),ack.keySet(),null).isEmpty());
        check(ackBox.entries.isEmpty());
        var revokedState=receiver.allow(category,false);
        rejects(()->ackBox.prepare(revokedState,b,key.getPublic(),Set.of(),receipts.get(0)));
        var truncated=Arrays.copyOf(outbox.encode(),10);
        rejects(()->BackgroundOutbox.decode(truncated));
        var binding=new ByteArrayOutputStream();
        var writer=new DataOutputStream(binding);
        var bytes=key.getPublic().getEncoded();
        writer.writeInt(0x4d434b31);writer.writeInt(bytes.length);writer.write(bytes);
        var ownKey=BackgroundEnvelope.encryptionKey().getPublic();
        check(BackgroundOutbox.exchange(new DataInputStream(new ByteArrayInputStream(binding.toByteArray())),
            new DataOutputStream(new ByteArrayOutputStream()),ownKey).equals(key.getPublic()));
        rejects(()->BackgroundOutbox.exchange(new DataInputStream(new ByteArrayInputStream(binding.toByteArray())),
            new DataOutputStream(new ByteArrayOutputStream()),key.getPublic()));

        // Relay fixtures use the same signed ciphertext, never a personal vault.
        byte[] tokens=new byte[64];new SecureRandom().nextBytes(tokens);
        byte[] reversed=new byte[64];
        System.arraycopy(tokens,32,reversed,0,32);System.arraycopy(tokens,0,reversed,32,32);
        var remote=new HashMap<String,String>();
        InternetRelay.Rpc rpc=(op,cap,id,body)->{
            switch(op){
                case "put": remote.put(cap,body);return "queued";
                case "next": return remote.getOrDefault(cap,"empty");
                case "ack": remote.remove(cap);return "ok";
                case "trim": return "ok";
                default: throw new AssertionError();
            }
        };
        var tx=new InternetRelay(tokens,rpc);
        var rx=new InternetRelay(reversed,rpc);
        var stored=new HashSet<String>();
        tx.send(first,stored,()->{},0);
        check(stored.isEmpty() && remote.size()==1);
        var arrivals=new AtomicInteger();
        rejects(()->rx.receive(scope,a.certificate(),p->{throw new IOException("Full");},
            ()->{},arrivals::incrementAndGet));
        check(remote.size()==1 && arrivals.get()==0);
        var relayDisk=new BackgroundTransportTest.Disk();
        var relayInbox=new BackgroundMailbox(relayDisk,scope,a.certificate(),true);
        relayInbox.initialize();
        check(rx.receive(scope,a.certificate(),relayInbox::receive,()->{},arrivals::incrementAndGet));
        check(remote.isEmpty() && relayInbox.pending().size()==1 && arrivals.get()==1);
        tx.send(first,stored,()->{},121000);
        check(rx.receive(scope,a.certificate(),relayInbox::receive,()->{},arrivals::incrementAndGet));
        check(arrivals.get()==1 && relayInbox.pending().size()==1);
        rejects(()->tx.send(first,stored,()->{throw new IOException("Stopped");},250000));
        check(remote.isEmpty());
        rejects(()->new InternetRelay(new byte[64],rpc));
        var controls=new BackgroundOutbox();
        var changes=controls.prepare(revokedState,b,key.getPublic(),Set.of(),null,true);
        check(changes.size()==1);
        var plain=BackgroundEnvelope.open(changes.values().iterator().next(),scope.reversed(),b.certificate(),key.getPrivate());
        var updated=BackgroundBatch.apply(sender,plain);
        check(updated.receipt()==null && updated.next().pending().isEmpty());

        var revoked=new Journal(receiver.allow(category,false));
        var revokedDisk=new BackgroundTransportTest.Disk();
        var revokedInbox=new BackgroundMailbox(revokedDisk,scope,a.certificate(),true);
        revokedInbox.initialize();revokedInbox.receive(envelope);
        rejects(()->BackgroundImport.apply(revokedInbox.pending().get(0),scope,a.certificate(),
            key.getPrivate(),revoked,persist,revokedInbox::applied));
        check(revokedInbox.pending().size()==1);
        System.out.println("Background authenticated wire/import: "+checks+" checks passed");
    }
}
