package br.com.miauapps.miau_couple;

import java.io.IOException;

/**
 * Durable v2 pair-marker/journal state machine shared by Android AtomicFile
 * adapter and JVM crash-boundary fixture. All calls are serialized inside
 * the unlocked vault. No ACK can precede successful confirmShared().
 */
final class SharedPairPersistence {
    private SharedPairPersistence() {}

    interface Disk {
        LanState readPair() throws Exception;
        void writePair(LanState state) throws Exception;
        /** True for committed, recoverable backup, or incomplete new artifact. */
        boolean hasJournalArtifact() throws Exception;
        SharedJournal readJournal(String epoch, String own, String peer) throws Exception;
        void writeJournal(SharedJournal journal) throws Exception;
        void deleteJournal() throws Exception;
    }

    static LanState legacy(Disk disk) throws Exception {
        LanState pair = disk.readPair();
        if (pair.sharedRequired() || disk.hasJournalArtifact())
            throw new IOException("Shared pairing blocks legacy");
        return pair;
    }

    record LegacyMood(boolean pending, String peerMood, long receivedAt, long receivedSequence) {}
    static LegacyMood legacyMood(LanState state, boolean orphanArtifact, boolean sharedTransport) {
        if (state.sharedRequired() || orphanArtifact || sharedTransport)
            return new LegacyMood(false, "", 0, 0);
        return new LegacyMood(state.pending() != 0, state.peerMood(), state.receivedAt(), state.received());
    }

    static LanState confirmLegacy(Disk disk, String own, String peer, String epoch) throws Exception {
        if (!LanState.validPin(own) || own.equals(peer)) throw new IOException("Wrong local identity");
        LanState before = legacy(disk);
        LanState next = before.pair(peer, epoch);
        if (!next.equals(before)) disk.writePair(next);
        return next;
    }

    /**
     * Called only after actual transcript-bound mutual human confirmation and
     * authenticated TLS peer, under the current generation. Marker is durable
     * BEFORE writing journal or pair ACK. Recovery requires a matching freshly
     * confirmed peer/epoch/local key and exact authenticated journal, if present.
     */
    static LanState confirmShared(Disk disk, String own, String peer, String epoch) throws Exception {
        if (!LanState.validPin(own) || own.equals(peer)) throw new IOException("Wrong local identity");
        LanState before = disk.readPair();
        if (before.retiring()) throw new IOException("Finish retiring old pairing");
        boolean exists = disk.hasJournalArtifact();
        if (!before.paired() && exists)
            throw new IOException("Unidentified orphan journal");
        LanState current = before.pair(peer, epoch);
        if (!current.sharedRequired()) {
            // An orphan from a prior interrupted format may be adopted only
            // after proving the already active legacy pair's exact binding.
            if (exists) requireJournal(disk, epoch, own, peer);
            current = current.markSharedPending(own);
            disk.writePair(current); // FIRST durable boundary, blocks legacy
        } else if (!current.sharedOwn().equals(own)) {
            throw new IOException("Shared local identity changed");
        }
        if (current.sharedReady()) {
            requireJournal(disk, epoch, own, peer);
            return current; // never create a missing READY journal
        }
        if (!current.sharedPending()) throw new IOException("Invalid shared phase");

        if (!disk.hasJournalArtifact()) {
            // PENDING is durable and no v2 ACK has been sent by this device.
            // Safe to initialize only this authenticated epoch and owner pair.
            disk.writeJournal(new SharedJournal(epoch, own, peer));
        }
        requireJournal(disk, epoch, own, peer); // readback authentication/binding
        LanState ready = current.markSharedReady();
        disk.writePair(ready); // FINAL durable boundary before ACK
        return ready;
    }

    static SharedJournal openReady(Disk disk, String epoch, String own, String peer) throws Exception {
        LanState pair = disk.readPair();
        if (!pair.sharedReady() || !pair.paired() || !pair.epoch().equals(epoch)
                || !pair.pin().equals(peer) || !pair.sharedOwn().equals(own))
            throw new IOException("Shared journal has no ready matching pair");
        return requireJournal(disk, epoch, own, peer);
    }

    static void saveReady(Disk disk, SharedJournal candidate, String own) throws Exception {
        if (!candidate.own().equals(own)) throw new IOException("Wrong local identity");
        // Prove the old authenticated journal is still intact; a missing or
        // corrupt READY file cannot be overwritten silently.
        openReady(disk, candidate.epoch(), own, candidate.peer());
        disk.writeJournal(candidate);
    }

    private static SharedJournal requireJournal(Disk disk, String epoch, String own, String peer) throws Exception {
        if (!disk.hasJournalArtifact()) throw new IOException("Missing shared journal");
        SharedJournal journal = disk.readJournal(epoch, own, peer);
        if (!journal.epoch().equals(epoch) || !journal.own().equals(own) || !journal.peer().equals(peer))
            throw new IOException("Wrong shared journal binding");
        return journal;
    }

    /**
     * Explicit forget only. Retiring marker itself is durable revocation:
     * paired() is false, legacy and v2 traffic forbidden. The exact encrypted
     * old journal is authenticated before deletion; unidentified or corrupt
     * artifacts remain preserved and blocked. A new pair cannot reuse it.
     */
    static void forget(Disk disk, String own) throws Exception {
        LanState current = disk.readPair();
        if (!current.sharedRequired()) {
            if (!disk.hasJournalArtifact()) {
                if (!current.equals(LanState.EMPTY)) disk.writePair(LanState.EMPTY);
                return;
            }
            if (!current.paired()) throw new IOException("Unidentified orphan preserved");
            // Active legacy marker + orphan journal is not safe to delete on
            // guesses. Validate the exact active pair and local key first.
            requireJournal(disk, current.epoch(), own, current.pin());
            current = current.markSharedPending(own); // durable blocks legacy
            disk.writePair(current);
        }
        if (!current.sharedOwn().equals(own))
            throw new IOException("Old shared identity unavailable; journal preserved");
        if (!current.retiring()) {
            current = current.markRetiring();
            disk.writePair(current); // durable revocation BEFORE file cleanup
        }
        if (disk.hasJournalArtifact()) {
            requireJournal(disk, current.epoch(), own, current.pin());
            disk.deleteJournal();
            if (disk.hasJournalArtifact()) throw new IOException("Retired journal removal failed");
        }
        disk.writePair(LanState.EMPTY);
    }
}
