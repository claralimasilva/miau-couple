package br.com.miauapps.miau_couple;

import java.io.*;
import java.security.MessageDigest;
import java.util.*;

/** Legacy atomic file at the old replay limit, plus real authenticated
 * envelopes across migration, application, commit failure and restart. */
final class BackgroundMailboxLifetimeTest {
    static void check(boolean ok) { if(!ok)throw new AssertionError(); }
    static String hash(byte[] packet)throws Exception{
        return LanState.hex(MessageDigest.getInstance("SHA-256").digest(packet),32);
    }
    static void reject(BackgroundTransportTest.Action action)throws Exception{
        try{action.run();}catch(Exception expected){return;}
        throw new AssertionError("Expected failure");
    }
    public static void main(String[] args)throws Exception{
        var a=BackgroundTransportTest.identity(args[0]);
        var b=BackgroundTransportTest.identity(args[1]);
        var scope=new BackgroundEnvelope.Scope(UUID.randomUUID().toString(),
                LanTls.fingerprint(a.certificate()),LanTls.fingerprint(b.certificate()));
        var key=BackgroundEnvelope.encryptionKey();
        String oldId=UUID.randomUUID().toString(),unreadId=UUID.randomUUID().toString();
        byte[] old=BackgroundEnvelope.seal(scope,oldId,new byte[]{1},key.getPublic(),a);
        byte[] unread=BackgroundEnvelope.seal(scope,unreadId,new byte[]{2},key.getPublic(),a);
        var disk=new BackgroundTransportTest.Disk();
        // Synthetic completed receipts model a pair at the v1 lifetime cap.
        // Two real signed packets permit checks of exact duplicates and pending data.
        var bytes=new ByteArrayOutputStream();
        try(var out=new DataOutputStream(bytes)){
            out.writeInt(0x4d434d31);
            out.writeUTF(scope.epoch());out.writeUTF(scope.sender());out.writeUTF(scope.recipient());
            out.writeInt(4096);
            out.writeUTF(oldId);out.writeUTF(hash(old));
            out.writeUTF(unreadId);out.writeUTF(hash(unread));
            for(int i=0;i<4094;i++){
                out.writeUTF(new UUID(0,i).toString());out.writeUTF("0".repeat(64));
            }
            out.writeInt(1);out.writeUTF(unreadId);out.writeInt(unread.length);out.write(unread);
        }
        disk.value=bytes.toByteArray();
        byte[] legacy=disk.value.clone();
        var first=new BackgroundMailbox(disk,scope,a.certificate(),false);
        check(first.pending().size()==1 && Arrays.equals(first.pending().get(0).packet(),unread));
        check(first.receive(old)==BackgroundMailbox.Arrival.DUPLICATE);
        byte[] fresh=BackgroundEnvelope.seal(scope,UUID.randomUUID().toString(),new byte[]{3},key.getPublic(),a);
        disk.fail=true;
        reject(()->first.receive(fresh));
        check(Arrays.equals(legacy,disk.value));
        disk.fail=false;
        check(first.receive(fresh)==BackgroundMailbox.Arrival.STORED);
        check(disk.value.length<legacy.length);
        var inbox=new BackgroundMailbox(disk,scope,a.certificate(),false);
        check(inbox.pending().size()==2);
        check(Arrays.equals(inbox.pending().get(0).packet(),unread));
        for(var item:inbox.pending())inbox.applied(item);
        check(inbox.pending().isEmpty());
        for(int i=0;i<20;i++){
            var packet=BackgroundEnvelope.seal(scope,UUID.randomUUID().toString(),new byte[]{4},key.getPublic(),a);
            check(inbox.receive(packet)==BackgroundMailbox.Arrival.STORED);
            inbox.applied(inbox.pending().get(0));
        }
        inbox=new BackgroundMailbox(disk,scope,a.certificate(),false);
        check(inbox.pending().isEmpty());
        check(inbox.receive(old)==BackgroundMailbox.Arrival.DUPLICATE);
        check(inbox.receive(unread)==BackgroundMailbox.Arrival.DUPLICATE);
        check(inbox.receive(fresh)==BackgroundMailbox.Arrival.DUPLICATE);
        byte[] conflict=BackgroundEnvelope.seal(scope,oldId,new byte[]{5},key.getPublic(),a);
        final var restarted=inbox;
        reject(()->restarted.receive(conflict));
        // Truncated ledger, duplicate UUID and incorrect epoch remain fail closed.
        byte[] saved=disk.value.clone();
        disk.value=Arrays.copyOf(saved,saved.length-1);
        reject(restarted::pending);disk.value=saved;
        int start;
        try(var in=new DataInputStream(new ByteArrayInputStream(saved))){
            check(in.readInt()==0x4d434d32);
            in.readUTF();in.readUTF();in.readUTF();
            check(in.readInt()==4117);
            start=saved.length-in.available();
        }
        byte[] duplicate=saved.clone();
        System.arraycopy(duplicate,start,duplicate,start+48,16);
        disk.value=duplicate;reject(restarted::pending);disk.value=saved;
        reject(()->new BackgroundMailbox(disk,scope.reversed(),a.certificate(),false).pending());
        // At the true byte budget, duplicates remain idempotent and
        // fresh arrivals fail closed without evicting exact replay history.
        var full=new ByteArrayOutputStream();
        try(var out=new DataOutputStream(full)){
            out.writeInt(0x4d434d32);out.writeUTF(scope.epoch());
            out.writeUTF(scope.sender());out.writeUTF(scope.recipient());
            int count=(4*1024*1024)/48;
            out.writeInt(count);
            UUID id=UUID.fromString(oldId);
            out.writeLong(id.getMostSignificantBits());out.writeLong(id.getLeastSignificantBits());
            out.write(MessageDigest.getInstance("SHA-256").digest(old));
            for(int i=1;i<count;i++){
                out.writeLong(0);out.writeLong(i);out.write(new byte[32]);
            }
            out.writeInt(0);
        }
        disk.value=full.toByteArray();
        check(restarted.receive(old)==BackgroundMailbox.Arrival.DUPLICATE);
        byte[] fullBytes=disk.value.clone();
        reject(()->restarted.receive(fresh));
        check(Arrays.equals(fullBytes,disk.value)&&restarted.pending().isEmpty());
        System.out.println("Mailbox lifetime migration: 4117 exact receipts, empty queue, restart, replay, conflict and byte-budget checks passed");
    }
}
