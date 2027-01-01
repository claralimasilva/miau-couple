// Supabase Edge Function: binds a recipient's pre-hashed push_auth secret
// (`auth_hash`) to their mailbox capability during an authenticated pairing
// session (`couple_relay.invites`), calling the backend-only RPC
// `public.couple_push_bind_verified_v1` (which delegates to `couple_push_bind_v1`).
//
// No `service_role` credential is ever shipped in the Android APK.
// Periodic JobScheduler sync remains the fallback transport for unbound legacy pairs.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { handlePushBind } from "./handler.ts";

Deno.serve((req) => {
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return Response.json({ ok: false, error: "unconfigured" }, { status: 503 });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey);
  return handlePushBind(req, {
    async bindVerified(pairCap, pairActor, cap, authHashHex, boxNonceHex) {
      const { data, error } = await supabase.rpc(
        "couple_push_bind_verified_v1",
        {
          pair_cap: pairCap,
          pair_actor: pairActor,
          cap,
          auth_hash_hex: authHashHex,
          box_nonce_hex: boxNonceHex,
        },
      );
      return { data: typeof data === "string" ? data : null, error };
    },
  });
});
