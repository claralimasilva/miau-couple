// Pure, runtime-agnostic handler for push-bind so synthetic tests run under Node.js.
// Calls backend-only `public.couple_push_bind_verified_v1` (which validates the live
// authenticated pairing room slot and calls `public.couple_push_bind_v1`).

export interface BindRpcClient {
  bindVerified(
    pairCap: string,
    pairActor: string,
    cap: string,
    authHashHex: string,
  ): Promise<{ data: string | null; error: unknown }>;
}

const HEX64_RE = /^[a-f0-9]{64}$/;
const MAX_BODY_BYTES = 1024;

export async function handlePushBind(
  req: Request,
  rpc: BindRpcClient,
): Promise<Response> {
  if (req.method !== "POST") {
    return new Response("Method not allowed", { status: 405 });
  }

  let bodyText: string;
  try {
    bodyText = await req.text();
  } catch {
    return Response.json({ ok: false, error: "invalid_body" }, { status: 400 });
  }
  if (bodyText.length > MAX_BODY_BYTES) {
    return Response.json({ ok: false, error: "body_too_large" }, { status: 413 });
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(bodyText);
  } catch {
    return Response.json({ ok: false, error: "invalid_json" }, { status: 400 });
  }

  const obj = parsed as Record<string, unknown> | null;
  const pairCap = obj?.pair_cap;
  const pairActor = obj?.pair_actor;
  const cap = obj?.cap;
  const authHash = obj?.auth_hash;

  if (
    typeof pairCap !== "string" || !HEX64_RE.test(pairCap) ||
    typeof pairActor !== "string" || !HEX64_RE.test(pairActor) ||
    typeof cap !== "string" || !HEX64_RE.test(cap) ||
    typeof authHash !== "string" || !HEX64_RE.test(authHash) ||
    pairCap === pairActor
  ) {
    return Response.json({ ok: false, error: "invalid" }, { status: 400 });
  }

  const { data, error } = await rpc.bindVerified(pairCap, pairActor, cap, authHash);
  if (error || typeof data !== "string") {
    return Response.json({ ok: false, error: "bind_failed" }, { status: 502 });
  }

  switch (data) {
    case "ok":
      return Response.json({ ok: true });
    case "invalid":
      return Response.json({ ok: false, error: "invalid" }, { status: 400 });
    case "expired":
      return Response.json({ ok: false, error: "expired" }, { status: 403 });
    case "denied":
    case "conflict":
    case "slot_used":
      return Response.json({ ok: false, error: data }, { status: 403 });
    default:
      return Response.json({ ok: false, error: "bind_failed" }, { status: 502 });
  }
}
