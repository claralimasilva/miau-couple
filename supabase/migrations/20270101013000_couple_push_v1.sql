-- Content-free FCM wake-up registry with:
--   1. Cryptographic mailbox-ownership proof:
--        cap = sha256('miau-box-v1:' || auth_hash || box_nonce)
--      The partner only receives `cap` during TLS exchange and cannot invert
--      SHA-256 to recover `auth_hash` or `box_nonce`. Even a valid participant
--      in `couple_relay.invites` CANNOT bind or hijack the partner's box.
--   2. Legacy pairings without a derived binding keep their existing `relay`
--      and local data untouched, continuing via periodic JobScheduler sync.
--   3. Per-box advisory lock serializing claim + hourly attempt budget (`push_attempts`).
--      Releasing a failed dedup claim (`push_events`) NEVER refunds `push_attempts`,
--      guaranteeing <= 20 total attempts/hour even under concurrent calls and FCM 5xx.
--   4. Explicit global storage bounds on every table (`push_bindings`, `push_pair_slots`,
--      `push_tokens`, `push_events`, `push_attempts`) with expiry pruning before checks.
--   5. Strict RLS + ACLs: `service_role` has NO `USAGE` on `couple_relay` and NO
--      direct access to any relay table.

create table if not exists couple_relay.push_bindings (
  box bytea primary key,
  auth_hash bytea not null,
  bound_at timestamptz not null default now(),
  last_seen timestamptz not null default now(),
  expires timestamptz not null default now() + interval '90 days'
);
alter table couple_relay.push_bindings enable row level security;
revoke all on table couple_relay.push_bindings from public, anon, authenticated, service_role;
create index if not exists couple_push_bindings_expiry on couple_relay.push_bindings(expires);

create table if not exists couple_relay.push_pair_slots (
  invite_box bytea not null references couple_relay.invites(box) on delete cascade,
  is_host boolean not null,
  box bytea not null,
  bound_at timestamptz not null default now(),
  primary key (invite_box, is_host)
);
alter table couple_relay.push_pair_slots enable row level security;
revoke all on table couple_relay.push_pair_slots from public, anon, authenticated, service_role;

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
-- requires an existing `push_bindings` row created with cryptographic ownership proof.
create or replace function couple_relay.push_op(op text, cap text, auth text, token text)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
  secret_hash bytea;
  binding couple_relay.push_bindings%rowtype;
  has_token boolean;
begin
  if op is null or cap is null or auth is null
    or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or octet_length(auth)<>64 or auth !~ '^[a-f0-9]{64}$'
    or auth = cap then
    return 'invalid';
  end if;
  addr:=sha256(decode(cap,'hex'));
  secret_hash:=sha256(decode(auth,'hex'));

  perform pg_advisory_xact_lock(hashtextextended('couple-push:' || cap, 0));

  delete from couple_relay.push_tokens where box=addr and expires<=now();
  delete from couple_relay.push_bindings
    where box=addr and expires<=now()
      and not exists (
        select 1 from couple_relay.push_tokens t
        where t.box=addr and t.expires>now()
      );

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

  select exists(select 1 from couple_relay.push_tokens where box=addr) into has_token;
  if not has_token then
    perform pg_advisory_xact_lock(4628231081909);
    delete from couple_relay.push_tokens where expires<=now();
    if (select count(*) from couple_relay.push_tokens)>=4096 then
      return 'full';
    end if;
  end if;

  insert into couple_relay.push_tokens(box, token, updated, expires)
    values(addr, token, now(), now() + interval '30 days')
    on conflict(box) do update
      set token=excluded.token, updated=now(), expires=now() + interval '30 days';
  update couple_relay.push_bindings
    set last_seen=now(), expires=now() + interval '90 days'
    where box=addr and auth_hash=secret_hash;
  return 'ok';
end $$;

-- Drop obsolete overloads from prior drafts if present.
drop function if exists public.couple_push_v1(text, text, text);
drop function if exists couple_relay.push_op(text, text, text);
drop function if exists public.couple_push_bind_verified_v1(text, text, text, text);

create or replace function public.couple_push_v1(op text, cap text, auth text, token text)
returns text language sql security invoker set search_path='' as $$
  select couple_relay.push_op($1, $2, $3, $4);
$$;

revoke all on function couple_relay.push_op(text, text, text, text) from public, authenticated, service_role;
grant execute on function couple_relay.push_op(text, text, text, text) to anon;
revoke all on function public.couple_push_v1(text, text, text, text) from public, authenticated, service_role;
grant execute on function public.couple_push_v1(text, text, text, text) to anon;

-- Backend-only binding RPC (service_role only).
-- Requires `auth_hash_hex` and `box_nonce_hex` proving ownership of `cap`:
--   sha256('miau-box-v1:' || auth_hash || box_nonce) = cap
create or replace function public.couple_push_bind_v1(
  cap text,
  auth_hash_hex text,
  box_nonce_hex text
)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
  secret_hash bytea;
  derived_cap bytea;
  existing couple_relay.push_bindings%rowtype;
begin
  if cap is null or auth_hash_hex is null or box_nonce_hex is null
    or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or octet_length(auth_hash_hex)<>64 or auth_hash_hex !~ '^[a-f0-9]{64}$'
    or octet_length(box_nonce_hex)<>64 or box_nonce_hex !~ '^[a-f0-9]{64}$' then
    return 'invalid';
  end if;
  addr:=sha256(decode(cap,'hex'));
  secret_hash:=decode(auth_hash_hex,'hex');
  if secret_hash = addr then
    return 'invalid';
  end if;

  derived_cap:=sha256(
    convert_to('miau-box-v1:', 'UTF8')
    || secret_hash
    || decode(box_nonce_hex, 'hex')
  );
  if encode(derived_cap, 'hex') <> cap then
    return 'proof_mismatch';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('couple-push:' || cap, 0));
  delete from couple_relay.push_bindings
    where box=addr and expires<=now()
      and not exists (
        select 1 from couple_relay.push_tokens t
        where t.box=addr and t.expires>now()
      );
  select * into existing from couple_relay.push_bindings where box=addr;
  if found then
    if existing.auth_hash = secret_hash then
      update couple_relay.push_bindings
        set last_seen=now(), expires=now() + interval '90 days'
        where box=addr;
      return 'ok';
    end if;
    return 'conflict';
  end if;

  perform pg_advisory_xact_lock(4628231081910);
  delete from couple_relay.push_bindings b
    where b.expires<=now()
      and not exists (
        select 1 from couple_relay.push_tokens t
        where t.box=b.box and t.expires>now()
      );
  if (select count(*) from couple_relay.push_bindings)>=4096 then
    return 'full';
  end if;

  insert into couple_relay.push_bindings(box, auth_hash, bound_at, last_seen, expires)
    values(addr, secret_hash, now(), now(), now() + interval '90 days');
  return 'ok';
end $$;

-- Drop obsolete 2-arg bind overload if present.
drop function if exists public.couple_push_bind_v1(text, text);

-- Backend-only verified binding tied to a live authenticated pairing room AND
-- cryptographic proof that the caller owns `cap` (not merely the partner's box).
create or replace function public.couple_push_bind_verified_v1(
  pair_cap text,
  pair_actor text,
  cap text,
  auth_hash_hex text,
  box_nonce_hex text
)
returns text language plpgsql security definer set search_path='' as $$
declare
  inv_addr bytea;
  actor_hash bytea;
  addr bytea;
  secret_hash bytea;
  derived_cap bytea;
  room couple_relay.invites%rowtype;
  host boolean;
  slot couple_relay.push_pair_slots%rowtype;
begin
  if pair_cap is null or pair_actor is null or cap is null
    or auth_hash_hex is null or box_nonce_hex is null
    or octet_length(pair_cap)<>64 or pair_cap !~ '^[a-f0-9]{64}$'
    or octet_length(pair_actor)<>64 or pair_actor !~ '^[a-f0-9]{64}$'
    or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or octet_length(auth_hash_hex)<>64 or auth_hash_hex !~ '^[a-f0-9]{64}$'
    or octet_length(box_nonce_hex)<>64 or box_nonce_hex !~ '^[a-f0-9]{64}$'
    or pair_cap = pair_actor then
    return 'invalid';
  end if;

  inv_addr:=sha256(decode(pair_cap,'hex'));
  actor_hash:=sha256(decode(pair_actor,'hex'));
  addr:=sha256(decode(cap,'hex'));
  secret_hash:=decode(auth_hash_hex,'hex');

  select * into room from couple_relay.invites where box=inv_addr for update;
  if not found or room.expires<=now() or room.closed then
    return 'expired';
  end if;
  host := (room.owner_key = actor_hash);
  if not host and room.guest_key is distinct from actor_hash then
    return 'denied';
  end if;
  if room.guest_key is null then
    return 'denied';
  end if;

  -- Verify cryptographic ownership of `cap` BEFORE consuming the participant slot.
  derived_cap:=sha256(
    convert_to('miau-box-v1:', 'UTF8')
    || secret_hash
    || decode(box_nonce_hex, 'hex')
  );
  if encode(derived_cap, 'hex') <> cap then
    return 'proof_mismatch';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('couple-push:' || cap, 0));

  select * into slot from couple_relay.push_pair_slots
    where invite_box=inv_addr and is_host=host;
  if found then
    if slot.box <> addr then
      return 'slot_used';
    end if;
  else
    perform pg_advisory_xact_lock(4628231081911);
    delete from couple_relay.push_pair_slots
      where invite_box in (
        select box from couple_relay.invites where expires<=now() or closed
      );
    if (select count(*) from couple_relay.push_pair_slots)>=512 then
      return 'full';
    end if;
    insert into couple_relay.push_pair_slots(invite_box, is_host, box, bound_at)
      values(inv_addr, host, addr, now());
  end if;

  return public.couple_push_bind_v1(cap, auth_hash_hex, box_nonce_hex);
end $$;

-- Backend-only atomic claim + hourly attempt budget (max 20 attempts/hour per box)
-- + explicit global storage bounds.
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

  -- Check global storage bounds before inserting event/attempt rows.
  perform pg_advisory_xact_lock(4628231081912);
  if (select count(*) from couple_relay.push_events) >= 16384
     or (select count(*) from couple_relay.push_attempts) >= 32768 then
    return jsonb_build_object('status', 'full');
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

revoke all on function public.couple_push_bind_v1(text, text, text) from public, anon, authenticated;
grant execute on function public.couple_push_bind_v1(text, text, text) to service_role;

revoke all on function public.couple_push_bind_verified_v1(text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.couple_push_bind_verified_v1(text, text, text, text, text) to service_role;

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
    delete from couple_relay.push_pair_slots
      where invite_box in (select box from couple_relay.invites where expires<=now() or closed);
    delete from couple_relay.push_tokens where expires<=now();
    delete from couple_relay.push_bindings b
      where b.expires<=now()
        and not exists (
          select 1 from couple_relay.push_tokens t
          where t.box=b.box and t.expires>now()
        );
    delete from couple_relay.push_events where expires<=now();
    delete from couple_relay.push_attempts where expires<=now();
  $$
);

notify pgrst, 'reload schema';
