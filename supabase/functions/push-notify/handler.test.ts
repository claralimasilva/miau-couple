import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import {
  type ClaimResult,
  handlePushNotify,
  parseServiceAccount,
  type PushRpcClient,
  type ServiceAccount,
} from "./handler.ts";

const CAP_A = "a".repeat(64);
const AUTH_A = "b".repeat(64);
const AUTH_ATTACKER = "c".repeat(64);
const MID_1 = "11111111-1111-4111-8111-111111111111";
const MID_2 = "22222222-2222-4222-8222-222222222222";
const MID_V8 = "33333333-3333-8333-8333-333333333333";
const VALID_TOKEN = "fcm_token_synthetic_0123456789abcdef_XYZ";
const VALID_TOKEN_2 = "fcm_token_rotated___0123456789abcdef_XYZ";

const FAKE_SA: ServiceAccount = {
  project_id: "miauboxd",
  client_email: "miau-fcm-sender@miauboxd.iam.gserviceaccount.com",
  private_key: "-----BEGIN PRIVATE KEY-----\nSYNTHETIC\n-----END PRIVATE KEY-----",
};

function sha256Hex(hexInput: string): string {
  return createHash("sha256").update(Buffer.from(hexInput, "hex")).digest("hex");
}

// Mirrors the SQL semantics of couple_relay.push_bindings, push_tokens,
// push_events (dedup), and push_attempts (append-only hourly budget) with
// per-box serialization matching pg_advisory_xact_lock.
class SyntheticRelayDb {
  nowMs = Date.UTC(2027, 0, 1, 12, 0, 0);
  envelopes = new Map<string, { expiresMs: number; hasPacket: boolean }>();
  bindings = new Map<string, { authHash: string }>();
  tokens = new Map<string, { token: string; expiresMs: number }>();
  events = new Map<string, { pushedAtMs: number; expiresMs: number }>();
  attempts: Array<{ box: string; attemptedAtMs: number; expiresMs: number }> = [];
  failNextClaim = false;
  private locks = new Map<string, Promise<void>>();

  private envKey(box: string, mid: string) {
    return `${box}:${mid}`;
  }

  private async withBoxLock<T>(cap: string, fn: () => Promise<T> | T): Promise<T> {
    const prev = this.locks.get(cap) ?? Promise.resolve();
    let release!: () => void;
    const next = new Promise<void>((resolve) => {
      release = resolve;
    });
    this.locks.set(cap, prev.then(() => next));
    await prev;
    try {
      return await fn();
    } finally {
      release();
    }
  }

  addEnvelope(cap: string, mid: string, ttlMs = 48 * 3600_000, hasPacket = true) {
    this.envelopes.set(this.envKey(sha256Hex(cap), mid), {
      expiresMs: this.nowMs + ttlMs,
      hasPacket,
    });
  }

  // Mirrors service_role-only public.couple_push_bind_v1(cap, auth_hash_hex).
  bindPush(cap: string, authHashHex: string): string {
    if (!/^[a-f0-9]{64}$/.test(cap) || !/^[a-f0-9]{64}$/.test(authHashHex)) {
      return "invalid";
    }
    const box = sha256Hex(cap);
    if (authHashHex === box) return "invalid";
    const existing = this.bindings.get(box);
    if (existing) {
      return existing.authHash === authHashHex ? "ok" : "conflict";
    }
    this.bindings.set(box, { authHash: authHashHex });
    return "ok";
  }

  // Mirrors anon-callable couple_relay.push_op(op, cap, auth, token).
  pushOp(op: string, cap: string, auth: string, token: string): string {
    if (
      !/^[a-f0-9]{64}$/.test(cap) ||
      !/^[a-f0-9]{64}$/.test(auth) ||
      auth === cap
    ) {
      return "invalid";
    }
    const box = sha256Hex(cap);
    const secretHash = sha256Hex(auth);

    const priorTok = this.tokens.get(box);
    if (priorTok && priorTok.expiresMs <= this.nowMs) {
      this.tokens.delete(box);
    }

    const binding = this.bindings.get(box);
    if (!binding) return "unbound";
    if (binding.authHash !== secretHash) return "denied";

    if (op === "clear") {
      this.tokens.delete(box);
      return "ok";
    }
    if (op !== "register" || !/^[A-Za-z0-9_.:-]{32,4096}$/.test(token)) {
      return "invalid";
    }
    this.tokens.set(box, {
      token,
      expiresMs: this.nowMs + 30 * 24 * 3600_000,
    });
    return "ok";
  }

  asRpcClient(): PushRpcClient {
    return {
      claimPush: (cap: string, mid: string): Promise<{ data: ClaimResult | null; error: unknown }> =>
        this.withBoxLock(cap, async () => {
          if (this.failNextClaim) {
            this.failNextClaim = false;
            return { data: null, error: { message: "db_connection_lost" } };
          }
          // Yield to exercise concurrent callers competing on the same box lock.
          await Promise.resolve();

          const box = sha256Hex(cap);
          const curTok = this.tokens.get(box);
          if (curTok && curTok.expiresMs <= this.nowMs) this.tokens.delete(box);
          for (const [k, v] of this.events) {
            if (v.expiresMs <= this.nowMs) this.events.delete(k);
          }
          this.attempts = this.attempts.filter((a) => a.expiresMs > this.nowMs);

          const env = this.envelopes.get(this.envKey(box, mid));
          if (!env || !env.hasPacket || env.expiresMs <= this.nowMs) {
            return { data: { status: "no_envelope" }, error: null };
          }
          const binding = this.bindings.get(box);
          const tok = this.tokens.get(box);
          if (!binding || !tok || tok.expiresMs <= this.nowMs) {
            return { data: { status: "no_token" }, error: null };
          }

          const recentAttempts = this.attempts.filter(
            (a) => a.box === box && a.attemptedAtMs > this.nowMs - 3600_000,
          ).length;
          if (recentAttempts >= 20) {
            return { data: { status: "rate_limited" }, error: null };
          }

          const evKey = this.envKey(box, mid);
          if (this.events.has(evKey)) {
            return { data: { status: "duplicate" }, error: null };
          }

          this.events.set(evKey, {
            pushedAtMs: this.nowMs,
            expiresMs: this.nowMs + 48 * 3600_000,
          });
          this.attempts.push({
            box,
            attemptedAtMs: this.nowMs,
            expiresMs: this.nowMs + 3600_000,
          });
          return { data: { status: "send", token: tok.token }, error: null };
        }),
      retireToken: (cap: string, badToken: string) =>
        this.withBoxLock(cap, () => {
          const box = sha256Hex(cap);
          const cur = this.tokens.get(box);
          if (cur?.token === badToken) this.tokens.delete(box);
          return { error: null };
        }),
      releaseClaim: (cap: string, mid: string) =>
        this.withBoxLock(cap, () => {
          // Only frees dedup claim; NEVER deletes from `attempts` budget.
          this.events.delete(this.envKey(sha256Hex(cap), mid));
          return { error: null };
        }),
    };
  }
}

function makeReq(body: unknown, method = "POST"): Request {
  return new Request("https://example.supabase.co/functions/v1/push-notify", {
    method,
    headers: { "Content-Type": "application/json" },
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
}

test("rejects non-POST, invalid cap, non-v4 mid, malformed JSON and large body", async () => {
  const db = new SyntheticRelayDb();
  const deps = {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
  };
  assert.equal((await handlePushNotify(makeReq({}, "GET"), deps)).status, 405);
  assert.equal((await handlePushNotify(makeReq({ cap: "bad", mid: MID_1 }), deps)).status, 400);
  assert.equal((await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_V8 }), deps)).status, 400);

  const badJson = new Request("https://example.supabase.co/functions/v1/push-notify", {
    method: "POST",
    body: "{not-json",
  });
  assert.equal((await handlePushNotify(badJson, deps)).status, 400);

  const bigBody = new Request("https://example.supabase.co/functions/v1/push-notify", {
    method: "POST",
    body: "x".repeat(2048),
  });
  assert.equal((await handlePushNotify(bigBody, deps)).status, 413);
});

test("distinguishes RPC query error from empty box", async () => {
  const db = new SyntheticRelayDb();
  db.failNextClaim = true;
  const resp = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_1 }), {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
  });
  assert.equal(resp.status, 502);
  const body = await resp.json();
  assert.equal(body.ok, false);
  assert.equal(body.error, "claim_failed");
  assert.equal(body.skipped, undefined);
});

test("closes first-registration TOFU, survives token expiry/reinstall, and preserves legacy boxes", () => {
  const db = new SyntheticRelayDb();
  // Unbound (legacy or attacker racing before pairing bind): rejected, never binds auth.
  assert.equal(db.pushOp("register", CAP_A, AUTH_ATTACKER, VALID_TOKEN), "unbound");
  assert.equal(db.bindings.size, 0);

  // Authenticated pairing backend binds recipient auth_hash once.
  assert.equal(db.bindPush(CAP_A, sha256Hex(CAP_A)), "invalid");
  assert.equal(db.bindPush(CAP_A, sha256Hex(AUTH_A)), "ok");
  assert.equal(db.bindPush(CAP_A, sha256Hex(AUTH_ATTACKER)), "conflict");
  assert.equal(db.bindPush(CAP_A, sha256Hex(AUTH_A)), "ok");

  // Attacker with shared cap cannot register, overwrite, or revoke.
  assert.equal(db.pushOp("register", CAP_A, CAP_A, VALID_TOKEN), "invalid");
  assert.equal(db.pushOp("register", CAP_A, AUTH_ATTACKER, VALID_TOKEN_2), "denied");
  assert.equal(db.pushOp("clear", CAP_A, AUTH_ATTACKER, ""), "denied");

  // Legitimate recipient registers, rotates, and revokes.
  assert.equal(db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN), "ok");
  assert.equal(db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN_2), "ok");
  assert.equal(db.pushOp("clear", CAP_A, AUTH_A, ""), "ok");

  // After token expires (31 days), binding STILL blocks hijacking and allows legitimate reinstall.
  assert.equal(db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN), "ok");
  db.nowMs += 31 * 24 * 3600_000;
  assert.equal(db.pushOp("register", CAP_A, AUTH_ATTACKER, VALID_TOKEN_2), "denied");
  assert.equal(db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN_2), "ok");
});

test("sends content-free wake:1 FCM payload, blocks duplicate pushes, and respects expiry", async () => {
  const db = new SyntheticRelayDb();
  db.bindPush(CAP_A, sha256Hex(AUTH_A));
  db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN);
  db.addEnvelope(CAP_A, MID_1);

  let fcmCalls = 0;
  let capturedBody: unknown = null;
  const deps = {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
    fetchFn: (async (_url: RequestInfo | URL, init?: RequestInit) => {
      fcmCalls++;
      capturedBody = JSON.parse(String(init?.body ?? "{}"));
      return Response.json({ name: "projects/miauboxd/messages/123" });
    }) as typeof fetch,
  };

  const first = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_1 }), deps);
  assert.equal(first.status, 200);
  assert.deepEqual(await first.json(), { ok: true, sent: true });
  assert.equal(fcmCalls, 1);
  assert.deepEqual(capturedBody, {
    message: {
      token: VALID_TOKEN,
      data: { wake: "1" },
      android: { priority: "high" },
    },
  });

  // Duplicate push is blocked before calling FCM.
  const second = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_1 }), deps);
  assert.equal(second.status, 200);
  assert.deepEqual(await second.json(), {
    ok: true,
    skipped: true,
    reason: "duplicate",
  });
  assert.equal(fcmCalls, 1);

  // Expired envelope is skipped.
  db.addEnvelope(CAP_A, MID_2, -1000);
  const expired = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_2 }), deps);
  assert.equal(expired.status, 200);
  assert.deepEqual(await expired.json(), {
    ok: true,
    skipped: true,
    reason: "no_envelope",
  });
  assert.equal(fcmCalls, 1);
});

test("retires unregistered FCM tokens and releases claim without refunding attempt budget", async () => {
  const db = new SyntheticRelayDb();
  db.bindPush(CAP_A, sha256Hex(AUTH_A));
  db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN);
  db.addEnvelope(CAP_A, MID_1);
  db.addEnvelope(CAP_A, MID_2);

  // 20 consecutive transient 503 retries consume the full hourly attempt budget.
  for (let i = 0; i < 20; i++) {
    const r = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_1 }), {
      rpc: db.asRpcClient(),
      getServiceAccount: () => FAKE_SA,
      getAccessTokenFn: async () => "fake_access_token",
      fetchFn: (async () => new Response("error", { status: 503 })) as typeof fetch,
    });
    assert.equal(r.status, 502);
  }
  assert.equal(db.attempts.length, 20);
  // 21st attempt is blocked even though releaseClaim cleared push_events.
  const blocked = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_1 }), {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
    fetchFn: (async () => Response.json({ name: "ok" })) as typeof fetch,
  });
  assert.equal(blocked.status, 429);

  // After 1 hour window expires, retry succeeds and 404 UNREGISTERED retires token.
  db.nowMs += 3600_001;
  const retryOk = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_1 }), {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
    fetchFn: (async () => Response.json({ name: "ok" })) as typeof fetch,
  });
  assert.equal(retryOk.status, 200);
  assert.deepEqual(await retryOk.json(), { ok: true, sent: true });

  const unreg = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_2 }), {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
    fetchFn: (async () => new Response("UNREGISTERED", { status: 404 })) as typeof fetch,
  });
  assert.equal(unreg.status, 200);
  assert.deepEqual(await unreg.json(), { ok: true, retired: true });
  assert.equal(db.tokens.size, 0);
});

test("serializes concurrent claims atomically to cap attempts at 20/hour", async () => {
  const db = new SyntheticRelayDb();
  db.bindPush(CAP_A, sha256Hex(AUTH_A));
  db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN);

  const mids = Array.from({ length: 30 }, (_, i) => {
    const mid = `${String(i).padStart(8, "0")}-1111-4111-8111-111111111111`;
    db.addEnvelope(CAP_A, mid);
    return mid;
  });

  let fcmSent = 0;
  const deps = {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
    fetchFn: (async () => {
      fcmSent++;
      return Response.json({ name: "ok" });
    }) as typeof fetch,
  };

  const responses = await Promise.all(
    mids.map((mid) => handlePushNotify(makeReq({ cap: CAP_A, mid }), deps)),
  );
  const okCount = responses.filter((r) => r.status === 200).length;
  const rateLimitedCount = responses.filter((r) => r.status === 429).length;
  assert.equal(okCount, 20);
  assert.equal(rateLimitedCount, 10);
  assert.equal(fcmSent, 20);
  assert.equal(db.attempts.length, 20);

  assert.equal(parseServiceAccount(undefined), null);
  assert.equal(parseServiceAccount("{}"), null);
  assert.deepEqual(parseServiceAccount(JSON.stringify(FAKE_SA)), FAKE_SA);
});
