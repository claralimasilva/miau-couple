-- Content-free FCM wake-up token registry bound to the hashed mailbox capability.
create table if not exists couple_relay.push_tokens (
  box bytea primary key,
  token text not null,
  updated timestamptz not null default now()
);

create or replace function couple_relay.push_op(op text, cap text, token text)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
begin
  if op is null or cap is null or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$' then
    return 'invalid';
  end if;
  addr:=sha256(decode(cap,'hex'));
  if op='clear' then
    delete from couple_relay.push_tokens where box=addr;
    return 'ok';
  end if;
  if op<>'register' or token is null or length(token) not between 32 and 4096 then
    return 'invalid';
  end if;
  insert into couple_relay.push_tokens(box,token,updated)
    values(addr,token,now())
    on conflict(box) do update set token=excluded.token, updated=now();
  return 'ok';
end $$;

create or replace function public.couple_push_v1(op text, cap text, token text)
returns text language sql security invoker set search_path='' as $$
  select couple_relay.push_op(op, cap, token);
$$;

revoke all on table couple_relay.push_tokens from public, anon, authenticated;
revoke all on function couple_relay.push_op(text, text, text) from public;
grant execute on function couple_relay.push_op(text, text, text) to anon;
grant execute on function public.couple_push_v1(text, text, text) to anon;

notify pgrst, 'reload schema';
