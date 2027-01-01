package br.com.miauapps.miau_couple;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

public final class PushBindRetryTest {
    private static final String PAIR_CAP = "1".repeat(64);
    private static final String PAIR_ACTOR = "2".repeat(64);
    private static final String CAP_1 = "3".repeat(64);
    private static final String CAP_2 = "4".repeat(64);
    private static final String AUTH_HASH = "5".repeat(64);
    private static final String NONCE = "6".repeat(64);

    private static void check(boolean cond, String msg) {
        if (!cond) throw new AssertionError(msg);
    }

    private static final class MemoryStore implements PushBindRetry.Store {
        PushBindRetry.Pending value;
        @Override public PushBindRetry.Pending load() { return value; }
        @Override public void save(PushBindRetry.Pending pending) { value = pending; }
        @Override public void clear() { value = null; }
    }

    private static final class FakeScheduler implements PushBindRetry.Scheduler {
        static final class Task implements PushBindRetry.Cancellable {
            final long runAt;
            final Runnable runnable;
            boolean cancelled;
            Task(long runAt, Runnable runnable) {
                this.runAt = runAt;
                this.runnable = runnable;
            }
            @Override public void cancel() { cancelled = true; }
        }
        final AtomicLong now;
        final List<Task> tasks = new ArrayList<>();
        FakeScheduler(AtomicLong now) { this.now = now; }
        @Override public PushBindRetry.Cancellable schedule(long delayMs, Runnable task) {
            Task t = new Task(now.get() + delayMs, task);
            tasks.add(t);
            return t;
        }
        void advanceBy(long deltaMs) {
            long target = now.get() + deltaMs;
            while (true) {
                Task next = tasks.stream()
                    .filter(t -> !t.cancelled && t.runAt <= target)
                    .min(Comparator.comparingLong(t -> t.runAt))
                    .orElse(null);
                if (next == null) break;
                now.set(next.runAt);
                next.cancelled = true;
                next.runnable.run();
            }
            now.set(target);
        }
    }

    public static void main(String[] args) throws Exception {
        int passed = 0;

        // 1. Transient failure -> 10s -> automatic success without new click.
        {
            AtomicLong now = new AtomicLong(1_000_000L);
            MemoryStore store = new MemoryStore();
            FakeScheduler scheduler = new FakeScheduler(now);
            AtomicInteger calls = new AtomicInteger();
            List<String> boundCaps = new ArrayList<>();
            PushBindRetry retry = new PushBindRetry(
                store,
                p -> calls.incrementAndGet() == 1 ? 503 : 200,
                scheduler,
                now::get,
                tok -> tok == 1L,
                boundCaps::add
            );
            retry.start(PAIR_CAP, PAIR_ACTOR, CAP_1, AUTH_HASH, NONCE, 1L);
            check(calls.get() == 1, "expected initial attempt");
            check(store.load() != null && store.load().attempts() == 1, "expected persisted pending bind");
            check(store.load().nextRetryMs() == 1_010_000L, "expected 10s backoff");
            check(retry.hasScheduled(), "expected scheduled retry");
            check(boundCaps.isEmpty(), "must not report bound on 503");

            scheduler.advanceBy(9_999L);
            check(calls.get() == 1, "must not retry before 10s");
            scheduler.advanceBy(1L);
            check(calls.get() == 2, "expected automatic retry at 10s");
            check(store.load() == null, "pending bind must clear on 200");
            check(boundCaps.size() == 1 && boundCaps.get(0).equals(CAP_1), "expected onBound callback");
            passed++;
        }

        // 2. Cancel during in-flight request + new pairing cannot be overwritten by stale retry.
        {
            AtomicLong now = new AtomicLong(2_000_000L);
            MemoryStore store = new MemoryStore();
            FakeScheduler scheduler = new FakeScheduler(now);
            AtomicLong currentSession = new AtomicLong(1L);
            CountDownLatch enteredFirst = new CountDownLatch(1);
            CountDownLatch releaseFirst = new CountDownLatch(1);
            AtomicInteger calls = new AtomicInteger();
            List<String> boundCaps = new ArrayList<>();

            PushBindRetry retry = new PushBindRetry(
                store,
                p -> {
                    int n = calls.incrementAndGet();
                    if (n == 1) {
                        enteredFirst.countDown();
                        try {
                            releaseFirst.await(5, TimeUnit.SECONDS);
                        } catch (InterruptedException e) {
                            Thread.currentThread().interrupt();
                        }
                        return 200; // stale success arrives after disconnect & new pairing!
                    }
                    return 503;
                },
                scheduler,
                now::get,
                tok -> tok == currentSession.get(),
                boundCaps::add
            );

            Thread t1 = new Thread(() -> retry.start(PAIR_CAP, PAIR_ACTOR, CAP_1, AUTH_HASH, NONCE, 1L));
            t1.start();
            check(enteredFirst.await(5, TimeUnit.SECONDS), "first call did not start");

            // Disconnect cancels old pairing and starts a new pairing (session 2, CAP_2).
            currentSession.set(2L);
            retry.cancel();
            retry.start(PAIR_CAP, PAIR_ACTOR, CAP_2, AUTH_HASH, NONCE, 2L);
            check(store.load() != null && store.load().cap().equals(CAP_2), "new pairing must be persisted");

            // Release stale response from pairing 1; it must NOT clear CAP_2 or call onBound(CAP_1).
            releaseFirst.countDown();
            t1.join(5_000);
            check(boundCaps.isEmpty(), "stale retry must not invoke onBound");
            check(store.load() != null && store.load().cap().equals(CAP_2), "stale retry must not overwrite new pairing");
            check(store.load().sessionToken() == 2L, "new pairing session token must remain intact");
            passed++;
        }

        // 3. Attempt cap (5 attempts) stops retrying and clears state.
        {
            AtomicLong now = new AtomicLong(3_000_000L);
            MemoryStore store = new MemoryStore();
            FakeScheduler scheduler = new FakeScheduler(now);
            AtomicInteger calls = new AtomicInteger();
            PushBindRetry retry = new PushBindRetry(
                store,
                p -> { calls.incrementAndGet(); return 0; },
                scheduler,
                now::get,
                tok -> tok == 1L,
                cap -> { throw new AssertionError("must not bind"); }
            );
            retry.start(PAIR_CAP, PAIR_ACTOR, CAP_1, AUTH_HASH, NONCE, 1L);
            scheduler.advanceBy(PushBindRetry.TTL_MS);
            check(calls.get() == PushBindRetry.MAX_ATTEMPTS, "expected exactly MAX_ATTEMPTS calls, got " + calls.get());
            check(store.load() == null, "must clear after MAX_ATTEMPTS");
            check(!retry.hasScheduled(), "must not keep scheduled task after MAX_ATTEMPTS");
            passed++;
        }

        // 4. Permanent 403 error clears immediately without scheduling retry.
        {
            AtomicLong now = new AtomicLong(4_000_000L);
            MemoryStore store = new MemoryStore();
            FakeScheduler scheduler = new FakeScheduler(now);
            AtomicInteger calls = new AtomicInteger();
            PushBindRetry retry = new PushBindRetry(
                store,
                p -> { calls.incrementAndGet(); return 403; },
                scheduler,
                now::get,
                tok -> tok == 1L,
                cap -> { throw new AssertionError("must not bind"); }
            );
            retry.start(PAIR_CAP, PAIR_ACTOR, CAP_1, AUTH_HASH, NONCE, 1L);
            check(calls.get() == 1, "permanent error must not retry");
            check(store.load() == null, "must clear on permanent error");
            check(!retry.hasScheduled(), "must not schedule retry on permanent error");
            passed++;
        }

        System.out.println("Push bind retry checks: " + passed + " passed");
    }
}
