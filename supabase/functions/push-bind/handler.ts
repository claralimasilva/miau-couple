// Pure, runtime-agnostic handler for push-bind so synthetic tests run under Node.js.
// Verifies the cryptographic mailbox-ownership proof:
//   sha256("miau-box-v1:" || auth_hash || box_nonce) === cap
// before calling backend-only `public.couple_push_bind_verified_v1`.

export interface BindRpcClient {
  bindVerified(
    pairCap: string,
    pairActor: string,
    cap: string,
    authHashHex: string,
    boxNonceHex: string,
  ): Promise<{ data: string | null; error: unknown }>;
}

const HEX64_RE = /^[a-f0-9]{64}$/;
const MAX_BODY_BYTES = 1024;
const DOMAIN_BYTES = new TextEncoder().encode("miau-box-v1:");

function hexToBytes(hex: string): Uint8Array {
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}

export async function deriveBoxCapHex(
  authHashHex: string,
  boxNonceHex: string,
): Promise<string> {
  const authBytes = hexToBytes(authHashHex);
  const nonceBytes = hexToBytes(boxNonceHex);
  const combined = new Uint8Array(
    DOMAIN_BYTES.length + authBytes.length + nonceBytes.length,
  );
  combined.set(DOMAIN_BYTES, 0);
  combined.set(authBytes, DOMAIN_BYTES.length);
  combined.set(nonceBytes, DOMAIN_BYTES.length + authBytes.length);
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", combined));
  return Array.from(digest)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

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
  const boxNonce = obj?.box_nonce;

  if (
    typeof pairCap !== "string" || !HEX64_RE.test(pairCap) ||
    typeof pairActor !== "string" || !HEX64_RE.test(pairActor) ||
    typeof cap !== "string" || !HEX64_RE.test(cap) ||
    typeof authHash !== "string" || !HEX64_RE.test(authHash) ||
    typeof boxNonce !== "string" || !HEX64_RE.test(boxNonce) ||
    pairCap === pairActor
  ) {
    return Response.json({ ok: false, error: "invalid" }, { status: 400 });
  }

  // Defense in depth: verify box ownership proof before hitting PostgreSQL.
  const derived = await deriveBoxCapHex(authHash, boxNonce);
  if (derived !== cap) {
    return Response.json({ ok: false, error: "proof_mismatch" }, { status: 403 });
  }

  const { data, error } = await rpc.bindVerified(
    pairCap,
    pairActor,
    cap,
    authHash,
    boxNonce,
  );
  if (error || typeof data !== "string") {
    return Response.json({ ok: false, error: "bind_failed" }, { status: 502 });
  }

  switch (data) {
    case "ok":
      return Response.json({ ok: true });
    case "invalid":
      return Response.json({ ok: false, error: "invalid" }, { status: 400 });
    case "expired":
    case "denied":
    case "conflict":
    case "slot_used":
    case "proof_mismatch":
      return Response.json({ ok: false, error: data }, { status: 403 });
    case "full":
      return Response.json({ ok: false, error: "full" }, { status: 507 });
    default:
      return Response.json({ ok: false, error: "bind_failed" }, { status: 502 });
  }
}
