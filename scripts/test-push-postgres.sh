#!/usr/bin/env bash
set -euo pipefail

# Real PostgreSQL integration test for couple_mail_v1, couple_pair_v1, and
# couple_push_v1 using an ephemeral Docker container.

CONTAINER="miau-push-pg-test-$$"
cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Starting ephemeral postgres:16-alpine container ($CONTAINER)..."
docker run -d --name "$CONTAINER" -e POSTGRES_PASSWORD=postgres postgres:16-alpine >/dev/null

for _ in $(seq 1 30); do
  if docker exec "$CONTAINER" pg_isready -U postgres >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done
docker exec "$CONTAINER" pg_isready -U postgres >/dev/null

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

echo "Verifying ACLs, two-client pairing->bind->register->claim, revocation, expiry, and legacy flow..."
run_sql <<'SQL'
do $$
declare
  pair_cap text := repeat('1', 64);
  host_actor text := repeat('2', 64);
  guest_actor text := repeat('3', 64);
  attacker_actor text := repeat('4', 64);

  host_in_cap text := repeat('a', 64);
  guest_in_cap text := repeat('b', 64);
  other_cap text := repeat('c', 64);
  legacy_cap text := repeat('d', 64);

  host_auth text := repeat('5', 64);
  guest_auth text := repeat('6', 64);
  attacker_auth text := repeat('7', 64);

  host_auth_hash text := encode(sha256(decode(host_auth, 'hex')), 'hex');
  guest_auth_hash text := encode(sha256(decode(guest_auth, 'hex')), 'hex');
  attacker_auth_hash text := encode(sha256(decode(attacker_auth, 'hex')), 'hex');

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
  if has_function_privilege('anon', 'public.couple_push_bind_v1(text,text)', 'EXECUTE') then
    raise exception 'anon must NOT execute couple_push_bind_v1';
  end if;
  if has_function_privilege('anon', 'public.couple_push_bind_verified_v1(text,text,text,text)', 'EXECUTE') then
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

  -- 4. Attacker actor cannot bind; host and guest each bind their own incoming box.
  if public.couple_push_bind_verified_v1(pair_cap, attacker_actor, host_in_cap, attacker_auth_hash) <> 'denied' then
    raise exception 'attacker bind should be denied';
  end if;
  if public.couple_push_bind_verified_v1(pair_cap, host_actor, host_in_cap, host_auth_hash) <> 'ok' then
    raise exception 'host bind failed';
  end if;
  if public.couple_push_bind_verified_v1(pair_cap, guest_actor, guest_in_cap, guest_auth_hash) <> 'ok' then
    raise exception 'guest bind failed';
  end if;

  -- Slot reuse for another box and conflicting auth_hash are rejected.
  if public.couple_push_bind_verified_v1(pair_cap, host_actor, other_cap, host_auth_hash) <> 'slot_used' then
    raise exception 'expected slot_used';
  end if;
  if public.couple_push_bind_verified_v1(pair_cap, host_actor, host_in_cap, attacker_auth_hash) <> 'conflict' then
    raise exception 'expected conflict';
  end if;

  -- 5. Both clients register tokens; attacker with wrong auth gets denied.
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

  -- 6. Real MCB1 envelope queued via couple_mail_v1 -> claim -> duplicate.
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

  -- 7. Revocation + claim returns no_token.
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

  -- 8. Expiry preserves binding: attacker still denied, legitimate host re-registers.
  perform public.couple_push_v1('register', host_in_cap, host_auth, host_tok);
  update couple_relay.push_tokens set expires = now() - interval '1 minute'
    where box = sha256(decode(host_in_cap, 'hex'));
  if public.couple_push_v1('register', host_in_cap, attacker_auth, rotated_tok) <> 'denied' then
    raise exception 'attacker should stay denied after token expiry';
  end if;
  if public.couple_push_v1('register', host_in_cap, host_auth, rotated_tok) <> 'ok' then
    raise exception 'host re-register after token expiry failed';
  end if;

  -- 9. Legacy unbound box: register returns unbound, claim returns no_token, mail still works.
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
-- Reset host attempts/events for clean concurrency measurement on guest_in_cap.
do $$
declare
  cap text := repeat('b', 64);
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

echo "Running 30 simultaneous psql claims against couple_push_claim_v1..."
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"; cleanup' EXIT
for i in $(seq 1 30); do
  MID=$(printf "%08x-1111-4111-8111-111111111111" "$i")
  (
    docker exec "$CONTAINER" psql -tAc \
      "select public.couple_push_claim_v1(repeat('b',64), '$MID')->>'status';" \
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
run_sql <<'SQL'
do $$
declare
  cap text := repeat('b', 64);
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
end $$;
SQL

echo "ALL REAL POSTGRESQL PUSH TESTS PASSED."
