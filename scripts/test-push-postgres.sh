#!/usr/bin/env bash
set -euo pipefail

# Real PostgreSQL integration test for couple_mail_v1, couple_pair_v1, and
# couple_push_v1 using an ephemeral Docker container.

CONTAINER="miau-push-pg-test-$$"
TMPDIR=""
cleanup() {
  if [ -n "$TMPDIR" ]; then rm -rf "$TMPDIR"; fi
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Starting ephemeral postgres:16-alpine container ($CONTAINER)..."
docker run -d --name "$CONTAINER" -e POSTGRES_PASSWORD=postgres postgres:16-alpine >/dev/null

for _ in $(seq 1 40); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -tAc 'select 1' >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done
docker exec "$CONTAINER" psql -U postgres -d postgres -tAc 'select 1' >/dev/null

run_sql() {
  docker exec -i "$CONTAINER" psql -v ON_ERROR_STOP=1 -U postgres -d postgres "$@"
}

# Bootstrap Supabase-like roles and minimal cron stub before running real migrations.
run_sql <<'SQL'
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
grant usage on schema public to anon, authenticated, service_role;

create schema cron;
create table cron.job(name text primary key, schedule text, command text);
create function cron.schedule(p_name text, p_schedule text, p_command text)
returns bigint language sql as $$
  insert into cron.job(name, schedule, command) values (p_name, p_schedule, p_command)
    on conflict(name) do update set schedule=excluded.schedule, command=excluded.command;
  select 1::bigint;
$$;
SQL

echo "Applying real repository SQL migrations..."
run_sql < supabase/migrations/20261230193000_couple_mail_v1.sql >/dev/null
run_sql < supabase/migrations/20261230212500_couple_pair_v1.sql >/dev/null
run_sql < supabase/migrations/20261231120000_couple_mail_v1_cleanup.sql >/dev/null
run_sql < supabase/migrations/20270101013000_couple_push_v1.sql >/dev/null

echo "Verifying ACLs, cryptographic box ownership, partner hijack defense, revocation, expiry, and legacy flow..."
run_sql <<'SQL'
do $$
declare
  pair_cap text := repeat('1', 64);
  host_actor text := repeat('2', 64);
  guest_actor text := repeat('3', 64);
  attacker_actor text := repeat('4', 64);

  host_auth text := repeat('5', 64);
  guest_auth text := repeat('6', 64);
  attacker_auth text := repeat('7', 64);

  host_nonce text := repeat('8', 64);
  guest_nonce text := repeat('9', 64);
  other_nonce text := repeat('e', 64);

  host_auth_hash text := encode(sha256(decode(host_auth, 'hex')), 'hex');
  guest_auth_hash text := encode(sha256(decode(guest_auth, 'hex')), 'hex');
  attacker_auth_hash text := encode(sha256(decode(attacker_auth, 'hex')), 'hex');

  host_in_cap text := encode(sha256(convert_to('miau-box-v1:', 'UTF8') || decode(host_auth_hash, 'hex') || decode(host_nonce, 'hex')), 'hex');
  guest_in_cap text := encode(sha256(convert_to('miau-box-v1:', 'UTF8') || decode(guest_auth_hash, 'hex') || decode(guest_nonce, 'hex')), 'hex');
  other_cap text := encode(sha256(convert_to('miau-box-v1:', 'UTF8') || decode(host_auth_hash, 'hex') || decode(other_nonce, 'hex')), 'hex');
  legacy_cap text := repeat('d', 64);

  host_tok text := 'host_fcm_token_0123456789abcdef_XYZ';
  guest_tok text := 'guest_fcm_token_0123456789abcdef_XY';
  rotated_tok text := 'host_fcm_token_rotated_012345678_XY';
  mid1 text := '11111111-1111-4111-8111-111111111111';
  mid2 text := '22222222-2222-4222-8222-222222222222';
  res text;
  claim jsonb;
  pkt bytea;
begin
  -- 1. Strict ACL verification: service_role has NO USAGE on couple_relay.
  if has_schema_privilege('service_role', 'couple_relay', 'USAGE') then
    raise exception 'service_role must NOT have USAGE on couple_relay';
  end if;
  if has_function_privilege('anon', 'public.couple_push_bind_v1(text,text,text)', 'EXECUTE') then
    raise exception 'anon must NOT execute couple_push_bind_v1';
  end if;
  if has_function_privilege('anon', 'public.couple_push_bind_verified_v1(text,text,text,text,text)', 'EXECUTE') then
    raise exception 'anon must NOT execute couple_push_bind_verified_v1';
  end if;
  if has_function_privilege('anon', 'public.couple_push_claim_v1(text,text)', 'EXECUTE') then
    raise exception 'anon must NOT execute couple_push_claim_v1';
  end if;

  -- 2. Two synthetic clients complete couple_pair_v1 open + join.
  if public.couple_pair_v1('open', pair_cap, host_actor, '') <> 'ok' then
    raise exception 'pair open failed';
  end if;
  if public.couple_pair_v1('join', pair_cap, guest_actor, '') <> 'ok' then
    raise exception 'pair join failed';
  end if;

  -- 3. First registration with only shared cap MUST return unbound.
  res := public.couple_push_v1('register', host_in_cap, attacker_auth, host_tok);
  if res <> 'unbound' then
    raise exception 'expected unbound before bind, got %', res;
  end if;

  -- 4. Partner hijacking attempts MUST fail with proof_mismatch even though both
  --    participants are valid members of the live invite room!
  if public.couple_push_bind_verified_v1(pair_cap, attacker_actor, host_in_cap, attacker_auth_hash, host_nonce) <> 'denied' then
    raise exception 'attacker actor bind should be denied';
  end if;
  if public.couple_push_bind_verified_v1(pair_cap, host_actor, guest_in_cap, host_auth_hash, host_nonce) <> 'proof_mismatch' then
    raise exception 'host trying to bind guest box MUST fail with proof_mismatch';
  end if;
  if public.couple_push_bind_verified_v1(pair_cap, guest_actor, host_in_cap, guest_auth_hash, guest_nonce) <> 'proof_mismatch' then
    raise exception 'guest trying to bind host box MUST fail with proof_mismatch';
  end if;

  -- 5. Legitimate host and guest bind their own derived boxes.
  if public.couple_push_bind_verified_v1(pair_cap, host_actor, host_in_cap, host_auth_hash, host_nonce) <> 'ok' then
    raise exception 'host bind failed';
  end if;
  if public.couple_push_bind_verified_v1(pair_cap, guest_actor, guest_in_cap, guest_auth_hash, guest_nonce) <> 'ok' then
    raise exception 'guest bind failed';
  end if;

  -- Slot reuse for another valid box owned by host is rejected.
  if public.couple_push_bind_verified_v1(pair_cap, host_actor, other_cap, host_auth_hash, other_nonce) <> 'slot_used' then
    raise exception 'expected slot_used';
  end if;
  -- Conflicting proof for already-bound box is rejected.
  if public.couple_push_bind_verified_v1(pair_cap, host_actor, host_in_cap, attacker_auth_hash, host_nonce) <> 'proof_mismatch' then
    raise exception 'expected proof_mismatch';
  end if;

  -- 6. Both clients register tokens; attacker with wrong auth gets denied.
  if public.couple_push_v1('register', host_in_cap, host_auth, host_tok) <> 'ok' then
    raise exception 'host token register failed';
  end if;
  if public.couple_push_v1('register', guest_in_cap, guest_auth, guest_tok) <> 'ok' then
    raise exception 'guest token register failed';
  end if;
  if public.couple_push_v1('register', host_in_cap, attacker_auth, rotated_tok) <> 'denied' then
    raise exception 'wrong auth register should be denied';
  end if;
  if public.couple_push_v1('clear', host_in_cap, attacker_auth, '') <> 'denied' then
    raise exception 'wrong auth clear should be denied';
  end if;

  -- 7. Real MCB1 envelope queued via couple_mail_v1 -> claim -> duplicate.
  pkt := decode('4d434231', 'hex')
         || decode(repeat('00', 164), 'hex')
         || convert_to(mid1, 'UTF8')
         || decode(repeat('01', 433), 'hex');
  if public.couple_mail_v1('put', host_in_cap, mid1, replace(encode(pkt, 'base64'), chr(10), '')) <> 'queued' then
    raise exception 'mail put failed';
  end if;
  claim := public.couple_push_claim_v1(host_in_cap, mid1);
  if claim->>'status' <> 'send' or claim->>'token' <> host_tok then
    raise exception 'expected send with host token, got %', claim;
  end if;
  claim := public.couple_push_claim_v1(host_in_cap, mid1);
  if claim->>'status' <> 'duplicate' then
    raise exception 'expected duplicate, got %', claim;
  end if;

  -- 8. Revocation + claim returns no_token.
  if public.couple_push_v1('clear', host_in_cap, host_auth, '') <> 'ok' then
    raise exception 'host revoke failed';
  end if;
  pkt := decode('4d434231', 'hex')
         || decode(repeat('00', 164), 'hex')
         || convert_to(mid2, 'UTF8')
         || decode(repeat('02', 433), 'hex');
  perform public.couple_mail_v1('put', host_in_cap, mid2, replace(encode(pkt, 'base64'), chr(10), ''));
  claim := public.couple_push_claim_v1(host_in_cap, mid2);
  if claim->>'status' <> 'no_token' then
    raise exception 'expected no_token after revoke, got %', claim;
  end if;

  -- 9. Expiry preserves binding: attacker still denied, legitimate host re-registers.
  perform public.couple_push_v1('register', host_in_cap, host_auth, host_tok);
  update couple_relay.push_tokens set expires = now() - interval '1 minute'
    where box = sha256(decode(host_in_cap, 'hex'));
  if public.couple_push_v1('register', host_in_cap, attacker_auth, rotated_tok) <> 'denied' then
    raise exception 'attacker should stay denied after token expiry';
  end if;
  if public.couple_push_v1('register', host_in_cap, host_auth, rotated_tok) <> 'ok' then
    raise exception 'host re-register after token expiry failed';
  end if;

  -- 10. Legacy unbound box: register returns unbound, claim returns no_token, mail still works.
  pkt := decode('4d434231', 'hex')
         || decode(repeat('00', 164), 'hex')
         || convert_to(mid1, 'UTF8')
         || decode(repeat('03', 433), 'hex');
  perform public.couple_mail_v1('put', legacy_cap, mid1, replace(encode(pkt, 'base64'), chr(10), ''));
  if public.couple_push_v1('register', legacy_cap, attacker_auth, host_tok) <> 'unbound' then
    raise exception 'legacy box should stay unbound';
  end if;
  claim := public.couple_push_claim_v1(legacy_cap, mid1);
  if claim->>'status' <> 'no_token' then
    raise exception 'legacy claim should return no_token, got %', claim;
  end if;
  if public.couple_mail_v1('next', legacy_cap, '', '') = 'empty' then
    raise exception 'legacy mail fallback must remain readable';
  end if;
end $$;
SQL

echo "Queueing 30 envelopes for concurrent real PostgreSQL claim test..."
run_sql <<'SQL'
do $$
declare
  guest_auth text := repeat('6', 64);
  guest_nonce text := repeat('9', 64);
  guest_auth_hash text := encode(sha256(decode(guest_auth, 'hex')), 'hex');
  cap text := encode(sha256(convert_to('miau-box-v1:', 'UTF8') || decode(guest_auth_hash, 'hex') || decode(guest_nonce, 'hex')), 'hex');
  i integer;
  mid text;
  pkt bytea;
begin
  for i in 1..30 loop
    mid := lpad(to_hex(i), 8, '0') || '-1111-4111-8111-111111111111';
    pkt := decode('4d434231', 'hex')
           || decode(repeat('00', 164), 'hex')
           || convert_to(mid, 'UTF8')
           || decode(repeat('09', 433), 'hex');
    if public.couple_mail_v1('put', cap, mid, replace(encode(pkt, 'base64'), chr(10), '')) <> 'queued' then
      raise exception 'queue % failed', i;
    end if;
  end loop;
end $$;
SQL

GUEST_IN_CAP=$(run_sql -tAc "select encode(sha256(convert_to('miau-box-v1:', 'UTF8') || sha256(decode(repeat('6',64),'hex')) || decode(repeat('9',64),'hex')), 'hex');")

echo "Running 30 simultaneous psql claims against couple_push_claim_v1..."
TMPDIR=$(mktemp -d)
for i in $(seq 1 30); do
  MID=$(printf "%08x-1111-4111-8111-111111111111" "$i")
  (
    docker exec "$CONTAINER" psql -tAc \
      "select public.couple_push_claim_v1('$GUEST_IN_CAP', '$MID')->>'status';" \
      -U postgres -d postgres > "$TMPDIR/$i.out"
  ) &
done
wait

SEND_COUNT=$(grep -hx 'send' "$TMPDIR"/*.out | wc -l | tr -d ' ')
RATE_COUNT=$(grep -hx 'rate_limited' "$TMPDIR"/*.out | wc -l | tr -d ' ')
echo "Concurrent results: send=$SEND_COUNT rate_limited=$RATE_COUNT"
test "$SEND_COUNT" -eq 20
test "$RATE_COUNT" -eq 10

echo "Verifying release_push_claim does NOT refund hourly attempt budget..."
run_sql <<SQL
do \$\$
declare
  cap text := '$GUEST_IN_CAP';
  mid text := '00000001-1111-4111-8111-111111111111';
  claim jsonb;
begin
  if public.couple_push_release_v1(cap, mid) <> 'ok' then
    raise exception 'release failed';
  end if;
  claim := public.couple_push_claim_v1(cap, mid);
  if claim->>'status' <> 'rate_limited' then
    raise exception 'expected rate_limited after release (no budget refund), got %', claim;
  end if;
end \$\$;
SQL

echo "Verifying global storage bounds (push_bindings=4096, push_pair_slots=512, push_tokens=4096, push_events=16384, push_attempts=32768)..."
run_sql <<'SQL'
do $$
declare
  extra_auth text := repeat('f', 64);
  extra_nonce text := repeat('a', 64);
  extra_auth_hash text := encode(sha256(decode(extra_auth, 'hex')), 'hex');
  extra_cap text := encode(sha256(convert_to('miau-box-v1:', 'UTF8') || decode(extra_auth_hash, 'hex') || decode(extra_nonce, 'hex')), 'hex');
  host_auth text := repeat('5', 64);
  host_nonce text := repeat('8', 64);
  host_auth_hash text := encode(sha256(decode(host_auth, 'hex')), 'hex');
  host_in_cap text := encode(sha256(convert_to('miau-box-v1:', 'UTF8') || decode(host_auth_hash, 'hex') || decode(host_nonce, 'hex')), 'hex');
  mid_extra text := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  pair2_cap text := repeat('0', 64);
  pair2_host text := repeat('f', 64);
  pair2_guest text := repeat('e', 64);
  pkt bytea;
begin
  -- 1. push_bindings & push_tokens global limit (4096).
  insert into couple_relay.push_bindings(box, auth_hash)
    select sha256(int4send(g)), sha256(int4send(g + 100000))
    from generate_series(1, 4096) g
    on conflict do nothing;
  if public.couple_push_bind_v1(extra_cap, extra_auth_hash, extra_nonce) <> 'full' then
    raise exception 'push_bindings global limit did not return full';
  end if;

  insert into couple_relay.push_tokens(box, token, expires)
    select sha256(int4send(g)), 'synthetic_tok_' || lpad(g::text, 24, '0'), now() + interval '1 day'
    from generate_series(1, 4096) g
    on conflict do nothing;
  delete from couple_relay.push_tokens where box = sha256(decode(host_in_cap, 'hex'));
  if public.couple_push_v1('register', host_in_cap, host_auth, 'host_new_token_0123456789abcdef_XYZ') <> 'full' then
    raise exception 'push_tokens global limit did not return full';
  end if;

  -- 2. push_pair_slots global limit (512).
  insert into couple_relay.invites(box, owner_key, guest_key)
    select sha256(int4send(g + 500000)), sha256(int4send(g)), sha256(int4send(g + 1))
    from generate_series(1, 512) g
    on conflict do nothing;
  insert into couple_relay.push_pair_slots(invite_box, is_host, box)
    select sha256(int4send(g + 500000)), true, sha256(int4send(g))
    from generate_series(1, 512) g
    on conflict do nothing;
  insert into couple_relay.invites(box, owner_key, guest_key)
    values (sha256(decode(pair2_cap, 'hex')), sha256(decode(pair2_host, 'hex')), sha256(decode(pair2_guest, 'hex')))
    on conflict do nothing;
  if public.couple_push_bind_verified_v1(pair2_cap, pair2_host, extra_cap, extra_auth_hash, extra_nonce) <> 'full' then
    raise exception 'push_pair_slots global limit did not return full';
  end if;

  -- 3. push_events global limit (16384).
  insert into couple_relay.push_tokens(box, token, expires)
    values (sha256(decode(host_in_cap, 'hex')), 'host_tok_limit_0123456789abcdef_XYZ', now() + interval '1 day')
    on conflict(box) do update set token=excluded.token, expires=excluded.expires;
  pkt := decode('4d434231', 'hex')
         || decode(repeat('00', 164), 'hex')
         || convert_to(mid_extra, 'UTF8')
         || decode(repeat('04', 433), 'hex');
  perform public.couple_mail_v1('put', host_in_cap, mid_extra, replace(encode(pkt, 'base64'), chr(10), ''));
  insert into couple_relay.push_events(box, id, expires)
    select sha256(int4send(1)), (lpad(to_hex(g), 8, '0') || '-1111-4111-8111-111111111111')::uuid, now() + interval '1 day'
    from generate_series(1, 16384) g
    on conflict do nothing;
  if (public.couple_push_claim_v1(host_in_cap, mid_extra)->>'status') <> 'full' then
    raise exception 'push_events global limit did not return full';
  end if;

  -- 4. push_attempts global limit (32768).
  delete from couple_relay.push_events;
  insert into couple_relay.push_attempts(box, attempted_at, expires)
    select sha256(int4send(1)), now(), now() + interval '1 hour'
    from generate_series(1, 32768) g;
  if (public.couple_push_claim_v1(host_in_cap, mid_extra)->>'status') <> 'full' then
    raise exception 'push_attempts global limit did not return full';
  end if;

  -- 5. Active binding refresh, inactive expiry (no TOFU), and global slot recovery.
  delete from couple_relay.push_tokens where box <> sha256(decode(host_in_cap, 'hex'));
  -- Refresh host binding via register extends expires beyond an old timestamp.
  update couple_relay.push_bindings set expires = now() + interval '1 minute'
    where box = sha256(decode(host_in_cap, 'hex'));
  if public.couple_push_v1('register', host_in_cap, host_auth, 'host_tok_refresh_0123456789abcdef_X') <> 'ok' then
    raise exception 'active register refresh failed';
  end if;
  if (select expires from couple_relay.push_bindings where box = sha256(decode(host_in_cap, 'hex'))) <= now() + interval '80 days' then
    raise exception 'active binding expiry was not extended';
  end if;

  -- Expire all 4096 filler bindings (inactive: no tokens) and reclaim slot for extra_cap.
  update couple_relay.push_bindings set expires = now() - interval '1 minute'
    where box <> sha256(decode(host_in_cap, 'hex'));
  if public.couple_push_bind_v1(extra_cap, extra_auth_hash, extra_nonce) <> 'ok' then
    raise exception 'expected slot recovery after expiring inactive bindings';
  end if;

  -- Expire host token and binding -> register MUST return unbound (never TOFU).
  delete from couple_relay.push_tokens where box = sha256(decode(host_in_cap, 'hex'));
  update couple_relay.push_bindings set expires = now() - interval '1 minute'
    where box = sha256(decode(host_in_cap, 'hex'));
  if public.couple_push_v1('register', host_in_cap, repeat('7', 64), 'attacker_tok_0123456789abcdef_XYZ') <> 'unbound' then
    raise exception 'expired binding must return unbound (no TOFU)';
  end if;
  if public.couple_push_bind_v1(host_in_cap, encode(sha256(decode(repeat('7', 64), 'hex')), 'hex'), host_nonce) <> 'proof_mismatch' then
    raise exception 're-bind with wrong proof after expiry must fail with proof_mismatch';
  end if;
  if public.couple_push_bind_v1(host_in_cap, host_auth_hash, host_nonce) <> 'ok' then
    raise exception 're-bind with valid proof after expiry failed';
  end if;
  if public.couple_push_v1('register', host_in_cap, host_auth, 'host_tok_rebound_0123456789abcdef_X') <> 'ok' then
    raise exception 'register after valid re-bind failed';
  end if;
end $$;
SQL

echo "ALL REAL POSTGRESQL PUSH TESTS PASSED."
