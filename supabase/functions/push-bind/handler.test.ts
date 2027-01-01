import assert from "node:assert/strict";
import test from "node:test";
import { handlePushBind } from "./handler.ts";

const PAIR_CAP = "1".repeat(64);
const PAIR_ACTOR = "2".repeat(64);
const CAP = "3".repeat(64);
const AUTH_HASH = "4".repeat(64);

function makeReq(body: unknown, method = "POST"): Request {
  return new Request("https://example.supabase.co/functions/v1/push-bind", {
    method,
    headers: { "Content-Type": "application/json" },
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
}

test("push-bind validates request shape and method", async () => {
  const rpc = { bindVerified: async () => ({ data: "ok", error: null }) };
  assert.equal((await handlePushBind(makeReq({}, "GET"), rpc)).status, 405);
  assert.equal(
    (await handlePushBind(makeReq({ pair_cap: "bad", pair_actor: PAIR_ACTOR, cap: CAP, auth_hash: AUTH_HASH }), rpc)).status,
    400,
  );
  assert.equal(
    (await handlePushBind(makeReq({ pair_cap: PAIR_CAP, pair_actor: PAIR_CAP, cap: CAP, auth_hash: AUTH_HASH }), rpc)).status,
    400,
  );
});

test("push-bind distinguishes RPC failure from binding outcomes", async () => {
  const validBody = { pair_cap: PAIR_CAP, pair_actor: PAIR_ACTOR, cap: CAP, auth_hash: AUTH_HASH };

  const errResp = await handlePushBind(makeReq(validBody), {
    bindVerified: async () => ({ data: null, error: { message: "boom" } }),
  });
  assert.equal(errResp.status, 502);
  assert.deepEqual(await errResp.json(), { ok: false, error: "bind_failed" });

  for (const status of ["denied", "expired", "conflict", "slot_used"] as const) {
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
