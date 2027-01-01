// Pure, runtime-agnostic handler for push-notify so synthetic tests can run
// directly under Node.js without Deno or external credentials.

export interface PushRpcClient {
  claimPush(cap: string, mid: string): Promise<{ data: ClaimResult | null; error: unknown }>;
  retireToken(cap: string, badToken: string): Promise<{ error: unknown }>;
  releaseClaim(cap: string, mid: string): Promise<{ error: unknown }>;
}

export interface ClaimResult {
  status: "send" | "no_envelope" | "no_token" | "duplicate" | "rate_limited" | "full" | "invalid";
  token?: string;
}

export interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
}

export interface PushNotifyDeps {
  rpc: PushRpcClient;
  getServiceAccount: () => ServiceAccount | null;
  fetchFn?: typeof fetch;
  getAccessTokenFn?: (sa: ServiceAccount, fetchFn: typeof fetch) => Promise<string>;
}

const CAP_RE = /^[a-f0-9]{64}$/;
const UUID_V4_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const TOKEN_RE = /^[A-Za-z0-9_.:-]{32,4096}$/;
const PROJECT_ID_RE = /^[a-z][a-z0-9-]{4,29}$/;
const MAX_BODY_BYTES = 1024;

function base64url(input: Uint8Array | string): string {
  const bytes =
    typeof input === "string" ? new TextEncoder().encode(input) : input;
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const b64 = pem
    .replace(/-----BEGIN PRIVATE KEY-----/, "")
    .replace(/-----END PRIVATE KEY-----/, "")
    .replace(/\s+/g, "");
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes.buffer;
}

export function parseServiceAccount(raw: string | undefined): ServiceAccount | null {
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw);
    if (
      !parsed ||
      typeof parsed.project_id !== "string" ||
      !PROJECT_ID_RE.test(parsed.project_id) ||
      typeof parsed.client_email !== "string" ||
      !parsed.client_email.includes("@") ||
      typeof parsed.private_key !== "string" ||
      !parsed.private_key.includes("PRIVATE KEY")
    ) {
      return null;
    }
    return {
      project_id: parsed.project_id,
      client_email: parsed.client_email,
      private_key: parsed.private_key,
    };
  } catch {
    return null;
  }
}

export async function defaultGetAccessToken(
  sa: ServiceAccount,
  fetchFn: typeof fetch,
): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = base64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const payload = base64url(
    JSON.stringify({
      iss: sa.client_email,
      scope: "https://www.googleapis.com/auth/firebase.messaging",
      aud: "https://oauth2.googleapis.com/token",
      iat: now,
      exp: now + 3600,
    }),
  );
  const signingInput = `${header}.${payload}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToArrayBuffer(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(signingInput),
  );
  const jwt = `${signingInput}.${base64url(new Uint8Array(sig))}`;
  const resp = await fetchFn("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt,
    }),
  });
  if (!resp.ok) throw new Error(`oauth_${resp.status}`);
  const data = await resp.json();
  if (typeof data?.access_token !== "string" || !data.access_token) {
    throw new Error("oauth_empty");
  }
  return data.access_token;
}

function isUnregisteredResponse(status: number, bodyText: string): boolean {
  if (status === 404 || status === 410) return true;
  if (status === 400) {
    return (
      bodyText.includes("UNREGISTERED") ||
      bodyText.includes("registration token is not a valid FCM registration token")
    );
  }
  return false;
}

export async function handlePushNotify(
  req: Request,
  deps: PushNotifyDeps,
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

  const cap = (parsed as Record<string, unknown> | null)?.cap;
  const mid = (parsed as Record<string, unknown> | null)?.mid;
  if (
    typeof cap !== "string" ||
    !CAP_RE.test(cap) ||
    typeof mid !== "string" ||
    !UUID_V4_RE.test(mid)
  ) {
    return Response.json({ ok: false, error: "invalid" }, { status: 400 });
  }

  const sa = deps.getServiceAccount();
  if (!sa) {
    return Response.json({ ok: false, error: "unconfigured" }, { status: 503 });
  }

  // Differentiate RPC/database failure from empty box or duplicate.
  const { data: claim, error: claimError } = await deps.rpc.claimPush(cap, mid);
  if (claimError || !claim || typeof claim.status !== "string") {
    return Response.json({ ok: false, error: "claim_failed" }, { status: 502 });
  }

  switch (claim.status) {
    case "invalid":
      return Response.json({ ok: false, error: "invalid" }, { status: 400 });
    case "no_envelope":
    case "no_token":
    case "duplicate":
      return Response.json({ ok: true, skipped: true, reason: claim.status });
    case "rate_limited":
      return Response.json({ ok: false, error: "rate_limited" }, { status: 429 });
    case "full":
      return Response.json({ ok: false, error: "full" }, { status: 507 });
    case "send":
      break;
    default:
      return Response.json({ ok: false, error: "claim_failed" }, { status: 502 });
  }

  if (typeof claim.token !== "string" || !TOKEN_RE.test(claim.token)) {
    await deps.rpc.releaseClaim(cap, mid);
    return Response.json({ ok: false, error: "invalid_token" }, { status: 502 });
  }

  const fetchFn = deps.fetchFn ?? fetch;
  const getTokenFn = deps.getAccessTokenFn ?? defaultGetAccessToken;

  try {
    const accessToken = await getTokenFn(sa, fetchFn);
    const fcmResp = await fetchFn(
      `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${accessToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          message: {
            token: claim.token,
            data: { wake: "1" },
            android: { priority: "high" },
          },
        }),
      },
    );

    if (fcmResp.ok) {
      return Response.json({ ok: true, sent: true });
    }

    const errText = await fcmResp.text().catch(() => "");
    if (isUnregisteredResponse(fcmResp.status, errText)) {
      await deps.rpc.retireToken(cap, claim.token);
      return Response.json({ ok: true, retired: true });
    }

    if (fcmResp.status >= 500 || fcmResp.status === 429) {
      await deps.rpc.releaseClaim(cap, mid);
      return Response.json(
        { ok: false, error: "fcm_unavailable", status: fcmResp.status },
        { status: 502 },
      );
    }

    await deps.rpc.releaseClaim(cap, mid);
    return Response.json(
      { ok: false, error: "fcm_error", status: fcmResp.status },
      { status: 502 },
    );
  } catch {
    await deps.rpc.releaseClaim(cap, mid);
    return Response.json({ ok: false, error: "fcm_unavailable" }, { status: 502 });
  }
}
