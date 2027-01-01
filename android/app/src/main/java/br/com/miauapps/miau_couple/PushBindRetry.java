package br.com.miauapps.miau_couple;

import java.util.function.LongSupplier;

/**
 * Pure Java, cancellable retry state machine for authenticated push-bind.
 * Enforces bounded attempts, invite TTL, exponential backoff, and session
 * generation checks before and after network calls so a stale retry can never
 * overwrite or clear a newer pairing after disconnect.
 */
final class PushBindRetry {
    static final int MAX_ATTEMPTS = 5;
    static final long TTL_MS = 120_000L;
    static final long INITIAL_DELAY_MS = 10_000L;
    static final long MAX_DELAY_MS = 40_000L;

    record Pending(
        String pairCap,
        String pairActor,
        String cap,
        String authHash,
        String boxNonce,
        int attempts,
        long nextRetryMs,
        long expiresMs,
        long sessionToken
    ) {}

    interface Store {
        Pending load();
        void save(Pending pending);
        void clear();
    }

    interface Transport {
        int send(Pending pending);
    }

    interface Cancellable {
        void cancel();
    }

    interface Scheduler {
        Cancellable schedule(long delayMs, Runnable task);
    }

    interface SessionCheck {
        boolean isCurrent(long sessionToken);
    }

    interface BoundCallback {
        void onBound(String cap);
    }

    private final Store store;
    private final Transport transport;
    private final Scheduler scheduler;
    private final LongSupplier clock;
    private final SessionCheck sessionCheck;
    private final BoundCallback callback;

    private long generation = 0L;
    private Cancellable scheduled = null;
    private boolean inFlight = false;

    PushBindRetry(
        Store store,
        Transport transport,
        Scheduler scheduler,
        LongSupplier clock,
        SessionCheck sessionCheck,
        BoundCallback callback
    ) {
        this.store = store;
        this.transport = transport;
        this.scheduler = scheduler;
        this.clock = clock;
        this.sessionCheck = sessionCheck;
        this.callback = callback;
    }

    static boolean isTransient(int status) {
        return status == 0 || status == 429 || status >= 500;
    }

    static long backoffDelayMs(int completedAttempts) {
        int shift = Math.max(0, Math.min(3, completedAttempts - 1));
        return Math.min(MAX_DELAY_MS, INITIAL_DELAY_MS << shift);
    }

    void start(
        String pairCap,
        String pairActor,
        String cap,
        String authHash,
        String boxNonce,
        long sessionToken
    ) {
        long expectedGen;
        Pending initial;
        synchronized (this) {
            cancelScheduledLocked();
            expectedGen = ++generation;
            inFlight = false;
            long now = clock.getAsLong();
            initial = new Pending(
                pairCap,
                pairActor,
                cap,
                authHash,
                boxNonce,
                0,
                now,
                now + TTL_MS,
                sessionToken
            );
            store.save(initial);
        }
        attempt(expectedGen, initial);
    }

    void resume() {
        long expectedGen;
        Pending pending;
        long delayMs;
        synchronized (this) {
            pending = store.load();
            if (pending == null) return;
            long now = clock.getAsLong();
            if (!sessionCheck.isCurrent(pending.sessionToken())
                || pending.attempts() >= MAX_ATTEMPTS
                || now >= pending.expiresMs()) {
                cancelLocked();
                return;
            }
            if (inFlight || scheduled != null) return;
            expectedGen = generation;
            delayMs = Math.max(0L, pending.nextRetryMs() - now);
            if (delayMs > 0L) {
                Pending target = pending;
                scheduled = scheduler.schedule(delayMs, () -> attempt(expectedGen, target));
                return;
            }
        }
        attempt(expectedGen, pending);
    }

    void cancel() {
        synchronized (this) {
            cancelLocked();
        }
    }

    boolean hasScheduled() {
        synchronized (this) {
            return scheduled != null;
        }
    }

    private void cancelScheduledLocked() {
        if (scheduled != null) {
            Cancellable old = scheduled;
            scheduled = null;
            old.cancel();
        }
    }

    private void cancelLocked() {
        generation++;
        cancelScheduledLocked();
        inFlight = false;
        store.clear();
    }

    private void attempt(long expectedGen, Pending pending) {
        synchronized (this) {
            scheduled = null;
            if (expectedGen != generation) return;
            long now = clock.getAsLong();
            if (!sessionCheck.isCurrent(pending.sessionToken())
                || pending.attempts() >= MAX_ATTEMPTS
                || now >= pending.expiresMs()) {
                cancelLocked();
                return;
            }
            if (inFlight) return;
            inFlight = true;
        }

        int status;
        try {
            status = transport.send(pending);
        } catch (RuntimeException failure) {
            status = 0;
        }

        boolean notifyBound = false;
        synchronized (this) {
            // Re-validate session and generation AFTER network returns.
            // If canceled or replaced by a new pairing while in flight, drop silently.
            if (expectedGen != generation || !sessionCheck.isCurrent(pending.sessionToken())) {
                return;
            }
            inFlight = false;

            if (status == 200) {
                cancelScheduledLocked();
                store.clear();
                notifyBound = true;
            } else if (!isTransient(status)) {
                cancelScheduledLocked();
                store.clear();
            } else {
                int nextAttempts = pending.attempts() + 1;
                long now = clock.getAsLong();
                long remainingMs = pending.expiresMs() - now;
                if (nextAttempts >= MAX_ATTEMPTS || remainingMs <= 0L) {
                    cancelScheduledLocked();
                    store.clear();
                } else {
                    long delayMs = Math.min(backoffDelayMs(nextAttempts), remainingMs);
                    Pending updated = new Pending(
                        pending.pairCap(),
                        pending.pairActor(),
                        pending.cap(),
                        pending.authHash(),
                        pending.boxNonce(),
                        nextAttempts,
                        now + delayMs,
                        pending.expiresMs(),
                        pending.sessionToken()
                    );
                    store.save(updated);
                    scheduled = scheduler.schedule(delayMs, () -> attempt(expectedGen, updated));
                }
            }
        }

        if (notifyBound) {
            callback.onBound(pending.cap());
        }
    }
}
