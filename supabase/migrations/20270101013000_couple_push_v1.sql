-- Content-free FCM wake-up registry with separate recipient auth, retention bounds,
-- atomic deduplication/rate limiting, and backend-only RPCs (no couple_relay exposure).

create table if not exists couple_relay.push_tokens (
  box bytea primary key,
  auth_hash bytea not null,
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
create index if not exists couple_push_events_box_time on couple_relay.push_events(box, pushed_at);
create index if not exists couple_push_events_expiry on couple_relay.push_events(expires);

-- Recipient-only registration / revocation. Requires an auth credential distinct
-- from the mailbox capability so senders cannot overwrite or delete tokens.
create or replace function couple_relay.push_op(op text, cap text, auth text, token text)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
  secret_hash bytea;
  prior couple_relay.push_tokens%rowtype;
begin
  if op is null or cap is null or auth is null
    or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or octet_length(auth)<>64 or auth !~ '^[a-f0-9]{64}$'
    or auth = cap then
    return 'invalid';
  end if;
  addr:=sha256(decode(cap,'hex'));
  secret_hash:=sha256(decode(auth,'hex'));
  delete from couple_relay.push_tokens where box=addr and expires<=now();
  if op='clear' then
    select * into prior from couple_relay.push_tokens where box=addr;
    if not found then return 'ok'; end if;
    if prior.auth_hash<>secret_hash then return 'denied'; end if;
    delete from couple_relay.push_tokens where box=addr and auth_hash=secret_hash;
    return 'ok';
  end if;
  if op<>'register' or token is null
    or length(token) not between 32 and 4096
    or token !~ '^[A-Za-z0-9_.:-]+$' then
    return 'invalid';
  end if;
  perform pg_advisory_xact_lock(4628231081908);
  select * into prior from couple_relay.push_tokens where box=addr;
  if found then
    if prior.auth_hash<>secret_hash then return 'denied'; end if;
    update couple_relay.push_tokens
      set token=push_op.token, updated=now(), expires=now() + interval '30 days'
      where box=addr and auth_hash=secret_hash;
    return 'ok';
  end if;
  delete from couple_relay.push_tokens where expires<=now();
  if (select count(*) from couple_relay.push_tokens)>=4096 then return 'full'; end if;
  insert into couple_relay.push_tokens(box,auth_hash,token,updated,expires)
    values(addr,secret_hash,token,now(),now() + interval '30 days');
  return 'ok';
end $$;

-- Drop the old 3-arg overload if present in a prior draft.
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

-- Backend-only RPCs in public (SECURITY DEFINER) so service_role never needs
-- USAGE on couple_relay or SELECT on couple_relay.envelopes / push_tokens.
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

  delete from couple_relay.push_tokens where box=addr and expires<=now();
  delete from couple_relay.push_events where expires<=now();

  if not exists (
    select 1 from couple_relay.envelopes
    where box=addr and id=item and packet is not null and expires>now()
  ) then
    return jsonb_build_object('status', 'no_envelope');
  end if;

  select token into tok from couple_relay.push_tokens
    where box=addr and expires>now();
  if tok is null then
    return jsonb_build_object('status', 'no_token');
  end if;

  if (select count(*) from couple_relay.push_events
      where box=addr and pushed_at > now() - interval '1 hour') >= 20 then
    return jsonb_build_object('status', 'rate_limited');
  end if;

  insert into couple_relay.push_events(box, id, pushed_at, expires)
    values(addr, item, now(), now() + interval '48 hours')
    on conflict (box, id) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    return jsonb_build_object('status', 'duplicate');
  end if;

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
  delete from couple_relay.push_tokens where box=addr and token=bad_token;
  return 'ok';
end $$;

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
  delete from couple_relay.push_events where box=addr and id=mid::uuid;
  return 'ok';
end $$;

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
  $$delete from couple_relay.push_tokens where expires<=now(); delete from couple_relay.push_events where expires<=now();$$
);

notify pgrst, 'reload schema';
