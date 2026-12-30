package br.com.miauapps.miau_couple;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.*;

/** Reconnect handshake inside already peer-pinned mutual TLS only.
 * No discovery broadcast, public IP, new invitation or new enrollment. */
final class SharedReconnect {
    static final int PORT=47286;
    private static final int MAGIC=0x4d435243;
    private static final int NONCE=32;
    interface Current {void check() throws Exception;}
    static boolean validPrivateHost(String value) {
        if(value==null||value.length()>15)return false;
        String[] parts=value.split("\\.",-1);if(parts.length!=4)return false;
        int[] ip=new int[4];
        for(int i=0;i<4;i++){
            if(!parts[i].matches("0|[1-9][0-9]{0,2}"))return false;
            ip[i]=Integer.parseInt(parts[i]);if(ip[i]>255)return false;
        }
        return ip[0]==10||(ip[0]==172&&ip[1]>=16&&ip[1]<=31)||(ip[0]==192&&ip[1]==168);
    }
    static boolean serverRole(String own,String peer){
        if(!LanState.validPin(own)||!LanState.validPin(peer)||own.equals(peer))throw new IllegalArgumentException("Peer identity");
        return own.compareTo(peer)<0;
    }
    private static void scope(String epoch,String own,String peer,String observed,boolean server)throws IOException {
        if(!LanState.validId(epoch)||!peer.equals(observed)||serverRole(own,peer)!=server)
            throw new IOException("Reconnect identity or role");
    }
    private static byte[] nonce(){byte[] b=new byte[NONCE];new SecureRandom().nextBytes(b);return b;}
    private static void header(DataOutputStream out,int type,String epoch)throws IOException {
        out.writeInt(MAGIC);out.writeByte(type);out.write(epoch.getBytes(StandardCharsets.US_ASCII));
    }
    private static void readHeader(DataInputStream in,int type,String epoch)throws IOException {
        if(in.readInt()!=MAGIC||in.readUnsignedByte()!=type)throw new IOException("Reconnect frame");
        byte[] b=new byte[36];in.readFully(b);
        if(!MessageDigest.isEqual(b,epoch.getBytes(StandardCharsets.US_ASCII)))throw new IOException("Reconnect epoch");
    }
    private static byte[] readNonce(DataInputStream in)throws IOException{byte[] b=new byte[NONCE];in.readFully(b);return b;}
    static void server(DataInputStream in,DataOutputStream out,String epoch,String own,String peer,
                       String observed,Current current)throws Exception {
        current.check();scope(epoch,own,peer,observed,true);
        byte[] challenge=nonce();
        header(out,1,epoch);out.write(challenge);out.flush();
        current.check();readHeader(in,2,epoch);
        if(!MessageDigest.isEqual(challenge,readNonce(in)))throw new IOException("Reconnect stale challenge");
        byte[] client=readNonce(in);
        current.check();header(out,3,epoch);out.write(client);out.flush();
        current.check();readHeader(in,4,epoch);
        if(!MessageDigest.isEqual(challenge,readNonce(in)))throw new IOException("Reconnect missing acknowledgement");
        current.check();
    }
    static void client(DataInputStream in,DataOutputStream out,String epoch,String own,String peer,
                       String observed,Current current)throws Exception {
        current.check();scope(epoch,own,peer,observed,false);
        readHeader(in,1,epoch);byte[] challenge=readNonce(in),client=nonce();
        current.check();header(out,2,epoch);out.write(challenge);out.write(client);out.flush();
        current.check();readHeader(in,3,epoch);
        if(!MessageDigest.isEqual(client,readNonce(in)))throw new IOException("Reconnect stale server");
        current.check();header(out,4,epoch);out.write(challenge);out.flush();
        current.check();
    }
}
