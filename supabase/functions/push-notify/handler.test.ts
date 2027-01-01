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

function sha256Hex(hexCap: string): string {
  return createHash("sha256").update(Buffer.from(hexCap, "hex")).digest("hex");
}

// Mirrors couple_relay.push_op + public.couple_push_* SQL semantics for synthetic testing.
class SyntheticRelayDb {
  nowMs = Date.UTC(2027, 0, 1, 12, 0, 0);
  envelopes = new Map<string, { expiresMs: number; hasPacket: boolean }>();
  tokens = new Map<string, { authHash: string; token: string; expiresMs: number }>();
  events = new Map<string, { pushedAtMs: number; expiresMs: number }>();
  failNextClaim = false;

  private envKey(box: string, mid: string) {
    return `${box}:${mid}`;
  }

  addEnvelope(cap: string, mid: string, ttlMs = 48 * 3600_000, hasPacket = true) {
    this.envelopes.set(this.envKey(sha256Hex(cap), mid), {
      expiresMs: this.nowMs + ttlMs,
      hasPacket,
    });
  }

  pushOp(op: string, cap: string, auth: string, token: string): string {
    if (
      !/^[a-f0-9]{64}$/.test(cap) ||
      !/^[a-f0-9]{64}$/.test(auth) ||
      auth === cap
    ) {
      return "invalid";
    }
    const box = sha256Hex(cap);
    const authHash = sha256Hex(auth);
    const prior = this.tokens.get(box);
    if (prior && prior.expiresMs <= this.nowMs) {
      this.tokens.delete(box);
    }
    const current = this.tokens.get(box);
    if (op === "clear") {
      if (!current) return "ok";
      if (current.authHash !== authHash) return "denied";
      this.tokens.delete(box);
      return "ok";
    }
    if (op !== "register" || !/^[A-Za-z0-9_.:-]{32,4096}$/.test(token)) {
      return "invalid";
    }
    if (current && current.authHash !== authHash) return "denied";
    this.tokens.set(box, {
      authHash,
      token,
      expiresMs: this.nowMs + 30 * 24 * 3600_000,
    });
    return "ok";
  }

  asRpcClient(): PushRpcClient {
    return {
      claimPush: async (cap: string, mid: string): Promise<{ data: ClaimResult | null; error: unknown }> => {
        if (this.failNextClaim) {
          this.failNextClaim = false;
          return { data: null, error: { message: "db_connection_lost" } };
        }
        const box = sha256Hex(cap);
        for (const [k, v] of this.tokens) {
          if (k === box && v.expiresMs <= this.nowMs) this.tokens.delete(k);
        }
        for (const [k, v] of this.events) {
          if (v.expiresMs <= this.nowMs) this.events.delete(k);
        }
        const env = this.envelopes.get(this.envKey(box, mid));
        if (!env || !env.hasPacket || env.expiresMs <= this.nowMs) {
          return { data: { status: "no_envelope" }, error: null };
        }
        const tok = this.tokens.get(box);
        if (!tok || tok.expiresMs <= this.nowMs) {
          return { data: { status: "no_token" }, error: null };
        }
        const recent = [...this.events.entries()].filter(
          ([k, v]) => k.startsWith(`${box}:`) && v.pushedAtMs > this.nowMs - 3600_000,
        ).length;
        if (recent >= 20) {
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
        return { data: { status: "send", token: tok.token }, error: null };
      },
      retireToken: async (cap: string, badToken: string) => {
        const box = sha256Hex(cap);
        const cur = this.tokens.get(box);
        if (cur?.token === badToken) this.tokens.delete(box);
        return { error: null };
      },
      releaseClaim: async (cap: string, mid: string) => {
        this.events.delete(this.envKey(sha256Hex(cap), mid));
        return { error: null };
      },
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

test("enforces distinct recipient auth on register/revoke and token TTL", () => {
  const db = new SyntheticRelayDb();
  assert.equal(db.pushOp("register", CAP_A, CAP_A, VALID_TOKEN), "invalid");
  assert.equal(db.pushOp("register", CAP_A, AUTH_A, "short"), "invalid");
  assert.equal(db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN), "ok");
  // Attacker with send cap but wrong auth cannot overwrite or revoke token.
  assert.equal(db.pushOp("register", CAP_A, AUTH_ATTACKER, VALID_TOKEN_2), "denied");
  assert.equal(db.pushOp("clear", CAP_A, AUTH_ATTACKER, ""), "denied");
  // Recipient can rotate and revoke with matching auth.
  assert.equal(db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN_2), "ok");
  assert.equal(db.pushOp("clear", CAP_A, AUTH_A, ""), "ok");
  // Expired token is purged so a fresh registration is allowed.
  assert.equal(db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN), "ok");
  db.nowMs += 31 * 24 * 3600_000;
  assert.equal(db.pushOp("register", CAP_A, AUTH_ATTACKER, VALID_TOKEN_2), "ok");
});

test("sends content-free wake:1 FCM payload, blocks duplicate pushes, and respects expiry", async () => {
  const db = new SyntheticRelayDb();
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

  // First push succeeds with exact content-free payload.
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

test("retires unregistered FCM tokens and releases claim on transient 5xx", async () => {
  const db = new SyntheticRelayDb();
  db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN);
  db.addEnvelope(CAP_A, MID_1);
  db.addEnvelope(CAP_A, MID_2);

  // Transient 500 releases claim so retry succeeds.
  const transient = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_1 }), {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
    fetchFn: (async () => new Response("error", { status: 503 })) as typeof fetch,
  });
  assert.equal(transient.status, 502);

  // Retry succeeds because claim was released.
  const retry = await handlePushNotify(makeReq({ cap: CAP_A, mid: MID_1 }), {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
    fetchFn: (async () => Response.json({ name: "ok" })) as typeof fetch,
  });
  assert.equal(retry.status, 200);
  assert.deepEqual(await retry.json(), { ok: true, sent: true });

  // 404 UNREGISTERED retires the stale token.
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

test("enforces hourly rate limit and rejects invalid service account config", async () => {
  const db = new SyntheticRelayDb();
  db.pushOp("register", CAP_A, AUTH_A, VALID_TOKEN);
  for (let i = 0; i < 21; i++) {
    const mid = `${String(i).padStart(8, "0")}-1111-4111-8111-111111111111`;
    db.addEnvelope(CAP_A, mid);
  }
  const deps = {
    rpc: db.asRpcClient(),
    getServiceAccount: () => FAKE_SA,
    getAccessTokenFn: async () => "fake_access_token",
    fetchFn: (async () => Response.json({ name: "ok" })) as typeof fetch,
  };
  for (let i = 0; i < 20; i++) {
    const mid = `${String(i).padStart(8, "0")}-1111-4111-8111-111111111111`;
    const r = await handlePushNotify(makeReq({ cap: CAP_A, mid }), deps);
    assert.equal(r.status, 200);
  }
  const limited = await handlePushNotify(
    makeReq({ cap: CAP_A, mid: "00000020-1111-4111-8111-111111111111" }),
    deps,
  );
  assert.equal(limited.status, 429);

  assert.equal(parseServiceAccount(undefined), null);
  assert.equal(parseServiceAccount("{}"), null);
  assert.deepEqual(parseServiceAccount(JSON.stringify(FAKE_SA)), FAKE_SA);
});
