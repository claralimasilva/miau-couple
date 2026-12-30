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

    /** In-memory monotonic foreground retry schedule. Cap delay, not the
     * lifetime count: a confirmed partner may reopen much later. A canceled
     * or unauthenticated session is not a network-availability retry. */
    static final class Retry {
        private int consecutive;
        private long after;
        boolean due(long now){return after!=Long.MAX_VALUE&&now>=after;}
        void reset(){consecutive=0;after=0;}
        void restartIfActive(){if(after!=Long.MAX_VALUE)reset();}
        void block(){after=Long.MAX_VALUE;}
        void attempted(long now){
            if(!due(now))throw new IllegalStateException("Reconnect not due");
            consecutive=Math.min(3,consecutive+1);
            after=now+(consecutive==1?15000:consecutive==2?45000:120000);
        }
        // A full authenticated data/reconciliation round, not merely TLS.
        void completedRound(long now){consecutive=0;after=now+15000;}
    }
    static boolean needsReconciliation(SharedJournal journal,boolean controlPending) {
        if(journal.reconnectPaused())return false;
        if(controlPending||!journal.pending().isEmpty()||journal.waitingAnswerCount()>0)return true;
        for(var category:SharedJournal.Category.values())
            if(journal.localConsent(category).allowed()||journal.remoteConsent(category).allowed())return true;
        return false;
    }
    static final class AuthenticationFailure extends IOException {
        AuthenticationFailure(String message){super(message);}
    }
    static boolean authenticationFailure(Throwable error) {
        boolean handshake=false,transport=false;
        for(Throwable cause=error;cause!=null;cause=cause.getCause()) {
            if(cause instanceof AuthenticationFailure||cause instanceof java.security.cert.CertificateException||
                    cause instanceof javax.net.ssl.SSLPeerUnverifiedException)return true;
            if(cause instanceof javax.net.ssl.SSLHandshakeException)handshake=true;
            if(cause instanceof EOFException||cause instanceof java.net.SocketException||
                    cause instanceof java.net.SocketTimeoutException)transport=true;
        }
        return handshake&&!transport;
    }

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
            throw new AuthenticationFailure("Reconnect identity or role");
    }
    private static byte[] nonce(){byte[] b=new byte[NONCE];new SecureRandom().nextBytes(b);return b;}
    private static void header(DataOutputStream out,int type,String epoch)throws IOException {
        out.writeInt(MAGIC);out.writeByte(type);out.write(epoch.getBytes(StandardCharsets.US_ASCII));
    }
    private static void readHeader(DataInputStream in,int type,String epoch)throws IOException {
        if(in.readInt()!=MAGIC||in.readUnsignedByte()!=type)throw new AuthenticationFailure("Reconnect frame");
        byte[] b=new byte[36];in.readFully(b);
        if(!MessageDigest.isEqual(b,epoch.getBytes(StandardCharsets.US_ASCII)))throw new AuthenticationFailure("Reconnect epoch");
    }
    private static byte[] readNonce(DataInputStream in)throws IOException{byte[] b=new byte[NONCE];in.readFully(b);return b;}
    static void server(DataInputStream in,DataOutputStream out,String epoch,String own,String peer,
                       String observed,Current current)throws Exception {
        current.check();scope(epoch,own,peer,observed,true);
        byte[] challenge=nonce();
        header(out,1,epoch);out.write(challenge);out.flush();
        current.check();readHeader(in,2,epoch);
        if(!MessageDigest.isEqual(challenge,readNonce(in)))throw new AuthenticationFailure("Reconnect stale challenge");
        byte[] client=readNonce(in);
        current.check();header(out,3,epoch);out.write(client);out.flush();
        current.check();readHeader(in,4,epoch);
        if(!MessageDigest.isEqual(challenge,readNonce(in)))throw new AuthenticationFailure("Reconnect missing acknowledgement");
        current.check();
    }
    static void client(DataInputStream in,DataOutputStream out,String epoch,String own,String peer,
                       String observed,Current current)throws Exception {
        current.check();scope(epoch,own,peer,observed,false);
        readHeader(in,1,epoch);byte[] challenge=readNonce(in),client=nonce();
        current.check();header(out,2,epoch);out.write(challenge);out.write(client);out.flush();
        current.check();readHeader(in,3,epoch);
        if(!MessageDigest.isEqual(client,readNonce(in)))throw new AuthenticationFailure("Reconnect stale server");
        current.check();header(out,4,epoch);out.write(challenge);out.flush();
        current.check();
    }
}
