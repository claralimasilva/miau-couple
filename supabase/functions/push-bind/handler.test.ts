import assert from "node:assert/strict";
import test from "node:test";
import { deriveBoxCapHex, handlePushBind } from "./handler.ts";

const PAIR_CAP = "1".repeat(64);
const PAIR_ACTOR = "2".repeat(64);
const AUTH_HASH = "4".repeat(64);
const BOX_NONCE = "5".repeat(64);
const OTHER_AUTH_HASH = "6".repeat(64);
const OTHER_NONCE = "7".repeat(64);

function makeReq(body: unknown, method = "POST"): Request {
  return new Request("https://example.supabase.co/functions/v1/push-bind", {
    method,
    headers: { "Content-Type": "application/json" },
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
}

test("push-bind validates request shape, method, and cryptographic box proof", async () => {
  const cap = await deriveBoxCapHex(AUTH_HASH, BOX_NONCE);
  let rpcCalls = 0;
  const rpc = {
    bindVerified: async () => {
      rpcCalls++;
      return { data: "ok", error: null };
    },
  };

  assert.equal((await handlePushBind(makeReq({}, "GET"), rpc)).status, 405);
  assert.equal(
    (await handlePushBind(makeReq({ pair_cap: "bad", pair_actor: PAIR_ACTOR, cap, auth_hash: AUTH_HASH, box_nonce: BOX_NONCE }), rpc)).status,
    400,
  );
  assert.equal(
    (await handlePushBind(makeReq({ pair_cap: PAIR_CAP, pair_actor: PAIR_CAP, cap, auth_hash: AUTH_HASH, box_nonce: BOX_NONCE }), rpc)).status,
    400,
  );
  assert.equal(
    (await handlePushBind(makeReq({ pair_cap: PAIR_CAP, pair_actor: PAIR_ACTOR, cap, auth_hash: AUTH_HASH }), rpc)).status,
    400,
  );

  // Partner attempting to bind recipient's box with attacker's auth_hash or wrong nonce is rejected before RPC.
  const spoofAuth = await handlePushBind(
    makeReq({ pair_cap: PAIR_CAP, pair_actor: PAIR_ACTOR, cap, auth_hash: OTHER_AUTH_HASH, box_nonce: BOX_NONCE }),
    rpc,
  );
  assert.equal(spoofAuth.status, 403);
  assert.deepEqual(await spoofAuth.json(), { ok: false, error: "proof_mismatch" });

  const spoofNonce = await handlePushBind(
    makeReq({ pair_cap: PAIR_CAP, pair_actor: PAIR_ACTOR, cap, auth_hash: AUTH_HASH, box_nonce: OTHER_NONCE }),
    rpc,
  );
  assert.equal(spoofNonce.status, 403);
  assert.deepEqual(await spoofNonce.json(), { ok: false, error: "proof_mismatch" });
  assert.equal(rpcCalls, 0);
});

test("push-bind distinguishes RPC failure, global full, and binding outcomes", async () => {
  const cap = await deriveBoxCapHex(AUTH_HASH, BOX_NONCE);
  const validBody = {
    pair_cap: PAIR_CAP,
    pair_actor: PAIR_ACTOR,
    cap,
    auth_hash: AUTH_HASH,
    box_nonce: BOX_NONCE,
  };

  const errResp = await handlePushBind(makeReq(validBody), {
    bindVerified: async () => ({ data: null, error: { message: "boom" } }),
  });
  assert.equal(errResp.status, 502);
  assert.deepEqual(await errResp.json(), { ok: false, error: "bind_failed" });

  const fullResp = await handlePushBind(makeReq(validBody), {
    bindVerified: async () => ({ data: "full", error: null }),
  });
  assert.equal(fullResp.status, 507);
  assert.deepEqual(await fullResp.json(), { ok: false, error: "full" });

  for (const status of ["denied", "expired", "conflict", "slot_used", "proof_mismatch"] as const) {
    const resp = await handlePushBind(makeReq(validBody), {
      bindVerified: async () => ({ data: status, error: null }),
    });
    assert.equal(resp.status, 403);
    assert.deepEqual(await resp.json(), { ok: false, error: status });
  }

  const okResp = await handlePushBind(makeReq(validBody), {
    bindVerified: async () => ({ data: "ok", error: null }),
  });
  assert.equal(okResp.status, 200);
  assert.deepEqual(await okResp.json(), { ok: true });
});
