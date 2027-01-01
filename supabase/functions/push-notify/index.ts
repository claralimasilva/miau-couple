// Supabase Edge Function: sends a content-free high-priority FCM wake-up push
// (`data: { wake: "1" }`) when a new encrypted envelope is queued.
//
// Uses backend-only RPCs in `public` (`couple_push_claim_v1`,
// `couple_push_retire_token_v1`, `couple_push_release_v1`) so `service_role`
// never needs USAGE on schema `couple_relay` or SELECT on `envelopes`.
//
// Required Supabase secrets:
//   - FIREBASE_SERVICE_ACCOUNT_JSON (optional dedicated override) or
//     MIAU_FIREBASE_SERVICE_ACCOUNT (shared key for miauboxd).
//     Prefer a dedicated account with only cloudmessaging.messages.create.
//   - SUPABASE_URL (provided automatically by Supabase)
//   - SUPABASE_SERVICE_ROLE_KEY (provided automatically by Supabase)
//
// Periodic JobScheduler sync on Android remains the fallback transport.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import {
  type ClaimResult,
  handlePushNotify,
  parseServiceAccount,
} from "./handler.ts";

function getServiceAccount() {
  const dedicated = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON")?.trim();
  if (dedicated) return parseServiceAccount(dedicated);

  const shared = parseServiceAccount(Deno.env.get("MIAU_FIREBASE_SERVICE_ACCOUNT"));
  return shared?.project_id === "miauboxd" ? shared : null;
}

Deno.serve((req) => {
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return Response.json({ ok: false, error: "unconfigured" }, { status: 503 });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey);
  return handlePushNotify(req, {
    getServiceAccount,
    rpc: {
      async claimPush(cap: string, mid: string) {
        const { data, error } = await supabase.rpc("couple_push_claim_v1", {
          cap,
          mid,
        });
        return { data: (data as ClaimResult | null) ?? null, error };
      },
      async retireToken(cap: string, badToken: string) {
        const { error } = await supabase.rpc("couple_push_retire_token_v1", {
          cap,
          bad_token: badToken,
        });
        return { error };
      },
      async releaseClaim(cap: string, mid: string) {
        const { error } = await supabase.rpc("couple_push_release_v1", {
          cap,
          mid,
        });
        return { error };
      },
    },
  });
});
