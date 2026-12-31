package br.com.miauapps.miau_couple;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.util.UUID;
import java.util.function.LongSupplier;

/**
 * Actual invitation and mutual human-confirmation protocol, shared by the
 * Android socket session and the synthetic JVM TLS fixtures.
 * A connection may exchange mood frames only after these methods return.
 */
final class LanPairing {
    static final String VERSION = "miau-couple-lan-v1";
    static final String SHARED_VERSION = "miau-couple-lan-v2";

    // Keep platform exceptions and invitation contents out of UI and logs.
    static String failureMessage(Exception failure,String phase){
        String reason=String.valueOf(failure.getMessage());
        if("connected".equals(phase))return "O vínculo foi salvo. A conexão Wi-Fi foi interrompida.";
        if("offering".equals(phase)||"Confirmation closed".equals(reason)||"Pairing expired".equals(reason))
            return "O convite expirou. Gere um novo QR e confirme nos dois celulares em até 2 minutos.";
        if("Wrong Wi-Fi subnet".equals(reason)||"Wrong subnet".equals(reason))
            return "O outro celular está fora desta rede. Conectem os dois ao mesmo Wi-Fi e gerem um novo QR.";
        if("No private Wi-Fi IPv4".equals(reason)||"No Wi-Fi".equals(reason))
            return "Nenhuma rede Wi-Fi local disponível. Conecte o celular ao Wi-Fi e tente novamente.";
        if("Old pairing".equals(reason)||"Wrong epoch".equals(reason)||"Wrong peer identity".equals(reason))
            return "Os vínculos salvos nos celulares não correspondem. Confira Conexão e privacidade nos dois aparelhos.";
        if(failure instanceof javax.net.ssl.SSLException||failure instanceof java.security.GeneralSecurityException)
            return "Não foi possível verificar a identidade do outro celular. Confira o vínculo e a data e hora nos dois aparelhos.";
        if(failure instanceof java.net.SocketTimeoutException||failure instanceof java.net.ConnectException||
           failure instanceof java.net.NoRouteToHostException)
            return "O celular não respondeu. Mantenham o app aberto no mesmo Wi-Fi, fora da rede de convidados, e gerem outro QR.";
        return "A conexão foi interrompida. Mantenham os dois celulares desbloqueados e gerem um novo QR.";
    }

    enum Protocol {
        LEGACY(VERSION), SHARED(SHARED_VERSION);
        final String wire;
        Protocol(String wire) { this.wire = wire; }
        static Protocol parse(String wire) throws IOException {
            for (Protocol p : values()) if (p.wire.equals(wire)) return p;
            throw new IOException("Unsupported protocol");
        }
    }

    record Display(String token, String code) {
        String proof() { return token + ":" + code; }
    }

    static final class Confirmation {
        private final Display display;
        private final long deadline;
        private boolean accepted, cancelled;

        Confirmation(String code, long deadline) {
            if (!code.matches("[0-9A-F]{5} [0-9A-F]{5}"))
                throw new IllegalArgumentException("Invalid displayed code");
            this.display = new Display(UUID.randomUUID().toString(), code);
            this.deadline = deadline;
        }

        Display display() { return display; }

        synchronized void confirm(String expectedProof, long now) throws IOException {
            if (cancelled || accepted || now >= deadline ||
                !display.proof().equals(expectedProof))
                throw new IOException("Wrong, stale or expired confirmation");
            accepted = true;
            notifyAll();
        }

        synchronized void await(LongSupplier clock) throws IOException, InterruptedException {
            for (;;) {
                long remaining = deadline - clock.getAsLong();
                if (cancelled || remaining <= 0) throw new IOException("Confirmation closed");
                if (accepted) return;
                wait(Math.min(remaining, 1000));
            }
        }

        synchronized void cancel() {
            cancelled = true;
            accepted = false;
            notifyAll();
        }
    }

    static final class Invitation {
        private final String id;
        private final long deadline;
        private boolean claimed, verified, cancelled;

        Invitation(String id, long deadline) {
            if (!LanState.validId(id)) throw new IllegalArgumentException("Invalid invitation");
            this.id = id;
            this.deadline = deadline;
        }

        String id() { return id; }
        long deadline() { return deadline; }

        synchronized void claim(long now) throws IOException {
            if (cancelled || claimed || now >= deadline)
                throw new IOException("Invitation already used or expired");
            claimed = true;
        }

        synchronized void verify(String supplied, long now) throws IOException {
            if (cancelled || !claimed || verified || now >= deadline)
                throw new IOException("Invitation closed");
            verified = true; // Even a wrong invitation consumes the claim.
            if (!id.equals(supplied)) throw new IOException("Wrong invitation");
        }

        synchronized void cancel() { cancelled = true; }
    }

    interface Hooks {
        long now();
        void current() throws Exception;
        void confirmHuman(String code, long deadline) throws Exception;
        void persist(String peer, String epoch) throws Exception;
    }

    private static void deadline(Hooks hooks, long deadline) throws Exception {
        hooks.current();
        if (hooks.now() >= deadline) throw new IOException("Pairing expired");
    }

    private static void checkIdentity(LanState initial, String own, String peer) throws IOException {
        if (!LanState.validPin(own) || !LanState.validPin(peer) || own.equals(peer) ||
            initial.retiring() || (initial.sharedRequired() && !initial.sharedOwn().equals(own)) ||
            (initial.paired() && !initial.pin().equals(peer)))
            throw new IOException("Wrong peer identity");
    }

    /**
     * The listener consumes its Invitation before TLS. The server then checks
     * the exact invite and epoch, shows the transcript-bound code, waits for
     * local and remote confirmation, and writes the pair only after client
     * reports its own durable commit. No application frame is read here.
     */
    static void server(DataInputStream in, DataOutputStream out, Invitation invitation,
                       LanState initial, String own, String peer, Hooks hooks) throws Exception {
        server(in, out, invitation, initial, own, peer, Protocol.LEGACY, hooks);
    }

    static void server(DataInputStream in, DataOutputStream out, Invitation invitation,
                       LanState initial, String own, String peer, Protocol protocol,
                       Hooks hooks) throws Exception {
        checkIdentity(initial, own, peer);
        if (initial.sharedRequired() && protocol != Protocol.SHARED)
            throw new IOException("Shared pairing cannot fall back to legacy");
        long end = invitation.deadline();
        deadline(hooks, end);
        if (!LanState.readField(in).equals(protocol.wire)) throw new IOException("Wrong protocol");
        invitation.verify(LanState.readField(in), hooks.now());
        String remoteEpoch = LanState.readField(in), clientNonce = LanState.readField(in);
        if (!remoteEpoch.equals(initial.epoch())) throw new IOException("Old pairing");
        String epoch = initial.paired() ? initial.epoch() : invitation.id();
        String serverNonce = LanState.nonce();
        String code = protocol == Protocol.SHARED
            ? LanState.sharedConfirmationCode(own, peer, invitation.id(), epoch, serverNonce, clientNonce)
            : LanState.confirmationCode(own, peer, invitation.id(), serverNonce, clientNonce);
        deadline(hooks, end);
        LanState.writeField(out, protocol.wire);
        LanState.writeField(out, epoch);
        LanState.writeField(out, serverNonce);
        out.flush();

        hooks.confirmHuman(code, end);
        deadline(hooks, end);
        if (in.readUnsignedByte() != 1) throw new IOException("Confirmation rejected");
        deadline(hooks, end);
        out.writeByte(1);
        out.flush();
        if (in.readUnsignedByte() != 2) throw new IOException("Pairing not committed");
        deadline(hooks, end);
        hooks.persist(peer, epoch);
        deadline(hooks, end);
        out.writeByte(2);
        out.flush();
    }

    /** Client counterpart; return only after server's durable commit ACK. */
    static void client(DataInputStream in, DataOutputStream out, String inviteId, long end,
                       LanState initial, String own, String peer, Hooks hooks) throws Exception {
        client(in, out, inviteId, end, initial, own, peer, Protocol.LEGACY, hooks);
    }

    static void client(DataInputStream in, DataOutputStream out, String inviteId, long end,
                       LanState initial, String own, String peer, Protocol protocol,
                       Hooks hooks) throws Exception {
        checkIdentity(initial, own, peer);
        if (initial.sharedRequired() && protocol != Protocol.SHARED)
            throw new IOException("Shared pairing cannot fall back to legacy");
        if (!LanState.validId(inviteId)) throw new IOException("Invalid invitation");
        String clientNonce = LanState.nonce();
        deadline(hooks, end);
        LanState.writeField(out, protocol.wire);
        LanState.writeField(out, inviteId);
        LanState.writeField(out, initial.epoch());
        LanState.writeField(out, clientNonce);
        out.flush();
        if (!LanState.readField(in).equals(protocol.wire)) throw new IOException("Wrong protocol");
        String epoch = LanState.readField(in), serverNonce = LanState.readField(in);
        if (!epoch.equals(initial.paired() ? initial.epoch() : inviteId))
            throw new IOException("Wrong epoch");
        String code = protocol == Protocol.SHARED
            ? LanState.sharedConfirmationCode(peer, own, inviteId, epoch, serverNonce, clientNonce)
            : LanState.confirmationCode(peer, own, inviteId, serverNonce, clientNonce);

        hooks.confirmHuman(code, end);
        deadline(hooks, end);
        out.writeByte(1);
        out.flush();
        if (in.readUnsignedByte() != 1) throw new IOException("Confirmation rejected");
        deadline(hooks, end);
        hooks.persist(peer, epoch);
        deadline(hooks, end);
        out.writeByte(2);
        out.flush();
        if (in.readUnsignedByte() != 2) throw new IOException("Pairing not committed");
        deadline(hooks, end);
    }
}
