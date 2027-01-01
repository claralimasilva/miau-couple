// Supabase Edge Function: sends a content-free high-priority FCM wake-up push
// when a new encrypted envelope is queued in couple_relay.envelopes.
//
// Required Supabase secrets:
//   - FIREBASE_SERVICE_ACCOUNT_JSON (Firebase Admin service account JSON)
//   - SUPABASE_URL (provided automatically by Supabase)
//   - SUPABASE_SERVICE_ROLE_KEY (provided automatically by Supabase)

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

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

async function getAccessToken(sa: {
  client_email: string;
  private_key: string;
}): Promise<string> {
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
  const resp = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt,
    }),
  });
  if (!resp.ok) throw new Error(`OAuth failed: ${resp.status}`);
  const data = await resp.json();
  return data.access_token;
}

async function sha256HexBytea(hexCap: string): Promise<string> {
  const bytes = new Uint8Array(hexCap.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    bytes[i] = parseInt(hexCap.slice(i * 2, i * 2 + 2), 16);
  }
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return "\\x" + Array.from(digest).map((b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req) => {
  if (req.method !== "POST") {
    return new Response("Method not allowed", { status: 405 });
  }
  try {
    const { cap, mid } = await req.json();
    if (
      typeof cap !== "string" ||
      !/^[a-f0-9]{64}$/.test(cap) ||
      typeof mid !== "string" ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(mid)
    ) {
      return Response.json({ ok: false, error: "invalid" }, { status: 400 });
    }

    const saRaw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!saRaw || !supabaseUrl || !serviceRoleKey) {
      return Response.json({ ok: false, error: "unconfigured" }, { status: 503 });
    }

    const box = await sha256HexBytea(cap);
    const supabase = createClient(supabaseUrl, serviceRoleKey, {
      db: { schema: "couple_relay" },
    });

    // Only notify when a matching unexpired envelope is genuinely queued.
    const { data: envRow } = await supabase
      .from("envelopes")
      .select("id")
      .eq("box", box)
      .eq("id", mid)
      .not("packet", "is", null)
      .gt("expires", new Date().toISOString())
      .maybeSingle();
    if (!envRow) return Response.json({ ok: true, skipped: true });

    const { data: tokenRow } = await supabase
      .from("push_tokens")
      .select("token")
      .eq("box", box)
      .maybeSingle();
    if (!tokenRow?.token) return Response.json({ ok: true, skipped: true });

    const sa = JSON.parse(saRaw);
    const accessToken = await getAccessToken(sa);
    const fcmResp = await fetch(
      `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${accessToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          message: {
            token: tokenRow.token,
            data: { wake: "1" },
            android: { priority: "high" },
          },
        }),
      },
    );
    return Response.json({ ok: fcmResp.ok, status: fcmResp.status });
  } catch (err) {
    return Response.json(
      { ok: false, error: err instanceof Error ? err.message : "error" },
      { status: 500 },
    );
  }
});
