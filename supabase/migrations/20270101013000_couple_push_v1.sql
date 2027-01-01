-- Content-free FCM wake-up registry with:
--   1. Recipient ownership binding (`push_bindings`) established ONLY by the
--      authenticated pairing backend (`couple_push_bind_v1`, service_role only).
--      Shared mailbox capability (`cap`) can NEVER authorize first-time `auth`
--      registration, nor hijack a box after token expiry or app reinstall.
--   2. Legacy pairings without a binding simply get `'unbound'` and continue
--      working via periodic JobScheduler sync with zero local data impact.
--   3. Per-box advisory lock serializing claim + hourly attempt budget (`push_attempts`).
--      Releasing a failed dedup claim (`push_events`) NEVER refunds `push_attempts`,
--      guaranteeing <= 20 total attempts/hour even under concurrent calls and FCM 5xx.
--   4. Strict RLS + ACLs: `service_role` has NO `USAGE` on `couple_relay` and NO
--      direct access to `envelopes`, `push_bindings`, `push_tokens`, `push_events`,
--      or `push_attempts`.

create table if not exists couple_relay.push_bindings (
  box bytea primary key,
  auth_hash bytea not null,
  bound_at timestamptz not null default now()
);
alter table couple_relay.push_bindings enable row level security;
revoke all on table couple_relay.push_bindings from public, anon, authenticated, service_role;

create table if not exists couple_relay.push_tokens (
  box bytea primary key references couple_relay.push_bindings(box) on delete cascade,
  token text not null check (length(token) between 32 and 4096 and token ~ '^[A-Za-z0-9_.:-]+$'),
  updated timestamptz not null default now(),
  expires timestamptz not null default now() + interval '30 days'
);
alter table couple_relay.push_tokens enable row level security;
revoke all on table couple_relay.push_tokens from public, anon, authenticated, service_role;
create index if not exists couple_push_tokens_expiry on couple_relay.push_tokens(expires);

create table if not exists couple_relay.push_events (
  box bytea not null,
  id uuid not null,
  pushed_at timestamptz not null default now(),
  expires timestamptz not null default now() + interval '48 hours',
  primary key (box, id)
);
alter table couple_relay.push_events enable row level security;
revoke all on table couple_relay.push_events from public, anon, authenticated, service_role;
create index if not exists couple_push_events_expiry on couple_relay.push_events(expires);

-- Append-only hourly attempt ledger. Never deleted on release_push_claim.
create table if not exists couple_relay.push_attempts (
  id bigserial primary key,
  box bytea not null,
  attempted_at timestamptz not null default now(),
  expires timestamptz not null default now() + interval '1 hour'
);
alter table couple_relay.push_attempts enable row level security;
revoke all on table couple_relay.push_attempts from public, anon, authenticated, service_role;
create index if not exists couple_push_attempts_box_time on couple_relay.push_attempts(box, attempted_at);
create index if not exists couple_push_attempts_expiry on couple_relay.push_attempts(expires);

-- Recipient-only registration / revocation. Never creates a binding on first use;
-- requires an existing `push_bindings` row created during authenticated pairing.
create or replace function couple_relay.push_op(op text, cap text, auth text, token text)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
  secret_hash bytea;
  binding couple_relay.push_bindings%rowtype;
begin
  if op is null or cap is null or auth is null
    or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or octet_length(auth)<>64 or auth !~ '^[a-f0-9]{64}$'
    or auth = cap then
    return 'invalid';
  end if;
  addr:=sha256(decode(cap,'hex'));
  secret_hash:=sha256(decode(auth,'hex'));

  -- Serialize per box so expiry cleanup, binding checks and updates are atomic.
  perform pg_advisory_xact_lock(hashtextextended('couple-push:' || cap, 0));

  delete from couple_relay.push_tokens where box=addr and expires<=now();

  select * into binding from couple_relay.push_bindings where box=addr;
  if not found then
    return 'unbound';
  end if;
  if binding.auth_hash<>secret_hash then
    return 'denied';
  end if;

  if op='clear' then
    delete from couple_relay.push_tokens where box=addr;
    return 'ok';
  end if;

  if op<>'register' or token is null
    or length(token) not between 32 and 4096
    or token !~ '^[A-Za-z0-9_.:-]+$' then
    return 'invalid';
  end if;

  insert into couple_relay.push_tokens(box, token, updated, expires)
    values(addr, token, now(), now() + interval '30 days')
    on conflict(box) do update
      set token=excluded.token, updated=now(), expires=now() + interval '30 days';
  return 'ok';
end $$;

-- Drop obsolete 3-arg draft overload if present.
drop function if exists public.couple_push_v1(text, text, text);
drop function if exists couple_relay.push_op(text, text, text);

create or replace function public.couple_push_v1(op text, cap text, auth text, token text)
returns text language sql security invoker set search_path='' as $$
  select couple_relay.push_op($1, $2, $3, $4);
$$;

revoke all on function couple_relay.push_op(text, text, text, text) from public, authenticated, service_role;
grant execute on function couple_relay.push_op(text, text, text, text) to anon;
revoke all on function public.couple_push_v1(text, text, text, text) from public, authenticated, service_role;
grant execute on function public.couple_push_v1(text, text, text, text) to anon;

-- Backend-only binding RPC (called ONLY after authenticated pairing verification).
-- `auth_hash_hex` is the recipient's pre-hashed 256-bit secret; the plaintext
-- `auth` never crosses the pairing peer channel or backend binding call.
create or replace function public.couple_push_bind_v1(cap text, auth_hash_hex text)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
  secret_hash bytea;
  existing couple_relay.push_bindings%rowtype;
begin
  if cap is null or auth_hash_hex is null
    or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or octet_length(auth_hash_hex)<>64 or auth_hash_hex !~ '^[a-f0-9]{64}$' then
    return 'invalid';
  end if;
  addr:=sha256(decode(cap,'hex'));
  secret_hash:=decode(auth_hash_hex,'hex');
  if secret_hash = addr then
    return 'invalid';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('couple-push:' || cap, 0));
  select * into existing from couple_relay.push_bindings where box=addr;
  if found then
    return case when existing.auth_hash = secret_hash then 'ok' else 'conflict' end;
  end if;
  insert into couple_relay.push_bindings(box, auth_hash, bound_at)
    values(addr, secret_hash, now());
  return 'ok';
end $$;

-- Backend-only atomic claim + hourly attempt budget (max 20 attempts/hour per box).
create or replace function public.couple_push_claim_v1(cap text, mid text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
  item uuid;
  tok text;
  inserted integer;
begin
  if cap is null or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or mid is null
    or mid !~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' then
    return jsonb_build_object('status', 'invalid');
  end if;
  addr:=sha256(decode(cap,'hex'));
  item:=mid::uuid;

  -- Serialize ALL concurrent claims and budget checks for this box atomically.
  perform pg_advisory_xact_lock(hashtextextended('couple-push:' || cap, 0));

  delete from couple_relay.push_tokens where box=addr and expires<=now();
  delete from couple_relay.push_events where expires<=now();
  delete from couple_relay.push_attempts where expires<=now();

  if not exists (
    select 1 from couple_relay.envelopes
    where box=addr and id=item and packet is not null and expires>now()
  ) then
    return jsonb_build_object('status', 'no_envelope');
  end if;

  select t.token into tok
    from couple_relay.push_tokens t
    join couple_relay.push_bindings b on b.box = t.box
    where t.box=addr and t.expires>now();
  if tok is null then
    return jsonb_build_object('status', 'no_token');
  end if;

  if (select count(*) from couple_relay.push_attempts
      where box=addr and attempted_at > now() - interval '1 hour') >= 20 then
    return jsonb_build_object('status', 'rate_limited');
  end if;

  insert into couple_relay.push_events(box, id, pushed_at, expires)
    values(addr, item, now(), now() + interval '48 hours')
    on conflict (box, id) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    return jsonb_build_object('status', 'duplicate');
  end if;

  insert into couple_relay.push_attempts(box, attempted_at, expires)
    values(addr, now(), now() + interval '1 hour');

  return jsonb_build_object('status', 'send', 'token', tok);
end $$;

create or replace function public.couple_push_retire_token_v1(cap text, bad_token text)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
begin
  if cap is null or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or bad_token is null or length(bad_token) not between 32 and 4096 then
    return 'invalid';
  end if;
  addr:=sha256(decode(cap,'hex'));
  perform pg_advisory_xact_lock(hashtextextended('couple-push:' || cap, 0));
  delete from couple_relay.push_tokens where box=addr and token=bad_token;
  return 'ok';
end $$;

-- Releases ONLY the per-envelope dedup lock (`push_events`) so a transient FCM
-- failure can be retried later. NEVER deletes from `push_attempts` so retries
-- always count against the 20 attempts/hour budget.
create or replace function public.couple_push_release_v1(cap text, mid text)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
begin
  if cap is null or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or mid is null
    or mid !~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' then
    return 'invalid';
  end if;
  addr:=sha256(decode(cap,'hex'));
  perform pg_advisory_xact_lock(hashtextextended('couple-push:' || cap, 0));
  delete from couple_relay.push_events where box=addr and id=mid::uuid;
  return 'ok';
end $$;

revoke all on function public.couple_push_bind_v1(text, text) from public, anon, authenticated;
grant execute on function public.couple_push_bind_v1(text, text) to service_role;

revoke all on function public.couple_push_claim_v1(text, text) from public, anon, authenticated;
grant execute on function public.couple_push_claim_v1(text, text) to service_role;

revoke all on function public.couple_push_retire_token_v1(text, text) from public, anon, authenticated;
grant execute on function public.couple_push_retire_token_v1(text, text) to service_role;

revoke all on function public.couple_push_release_v1(text, text) from public, anon, authenticated;
grant execute on function public.couple_push_release_v1(text, text) to service_role;

-- Keep couple_relay completely unexposed to service_role.
revoke all on schema couple_relay from service_role;

select cron.schedule(
  'couple-push-expiry-v1',
  '*/15 * * * *',
  $$
    delete from couple_relay.push_tokens where expires<=now();
    delete from couple_relay.push_events where expires<=now();
    delete from couple_relay.push_attempts where expires<=now();
  $$
);

notify pgrst, 'reload schema';
