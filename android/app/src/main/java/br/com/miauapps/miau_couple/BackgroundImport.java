package br.com.miauapps.miau_couple;

import java.io.IOException;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.util.Arrays;

/** The biometric-unlocked boundary. The service cannot call this without
 * the private decryption key and current vault transaction. A mailbox
 * item remains pending until the journal and (if needed) receipt are
 * durable. A repeated import is safe under the same grant/revision. */
final class BackgroundImport {
    private BackgroundImport() {}
    interface Journal {
        void current() throws Exception;
        SharedJournal read() throws Exception;
        void commit(SharedJournal next) throws Exception;
    }
    interface ReceiptQueue {
        // Must be idempotent for the exact epoch/record/revision/fence.
        void persist(SharedJournal current, SharedJournal.Receipt receipt) throws Exception;
    }
    interface Inbox {
        void applied(BackgroundMailbox.Item item) throws Exception;
    }
    static void apply(BackgroundMailbox.Item item, BackgroundEnvelope.Scope scope,
                      X509Certificate sender, PrivateKey key, Journal vault,
                      ReceiptQueue receipts, Inbox inbox) throws Exception {
        vault.current();
        SharedJournal before = vault.read();
        if (!scope.epoch().equals(before.epoch()) ||
                !scope.recipient().equals(before.own()) ||
                !scope.sender().equals(before.peer()) || before.reconnectPaused())
            throw new IOException("Background import no longer authorized");
        var verified = BackgroundEnvelope.verify(item.packet(), scope, sender);
        if (!verified.id().equals(item.id()))
            throw new IOException("Background inbox identity changed");
        byte[] plain = BackgroundEnvelope.open(verified.packet(), scope, sender, key);
        try {
            var candidate = BackgroundBatch.apply(before, plain);
            vault.current();
            if (candidate.next() != before) vault.commit(candidate.next());
            vault.current();
            if (candidate.receipt() != null)
                receipts.persist(candidate.next(), candidate.receipt());
            vault.current();
            inbox.applied(item);
        } finally {
            Arrays.fill(plain, (byte)0);
        }
    }
}
