-- Test transport only. A random 256-bit capability per direction travels
-- inside the confirmed QR TLS session. The database keeps only its digest.
create schema couple_relay;
revoke all on schema couple_relay from public, anon, authenticated;
create table couple_relay.envelopes (
  box bytea not null,
  id uuid not null,
  digest bytea not null,
  packet bytea,
  created timestamptz not null default now(),
  expires timestamptz not null default now()+interval '48 hours',
  primary key(box,id)
);
alter table couple_relay.envelopes enable row level security;
revoke all on couple_relay.envelopes from public,anon,authenticated;
create index couple_mail_expiry on couple_relay.envelopes(expires);
create index couple_mail_order on couple_relay.envelopes(box,created,id) where packet is not null;

create function couple_relay.exchange(op text,cap text,mid text,body text)
returns text language plpgsql security definer set search_path='' as $$
declare
  addr bytea;
  item uuid;
  raw bytea;
  prior couple_relay.envelopes%rowtype;
  kept uuid[];
begin
  if cap is null or octet_length(cap)<>64 or cap !~ '^[a-f0-9]{64}$'
    or mid is null or body is null or op is null or octet_length(mid)>36
    or octet_length(body)>352256 then return 'invalid'; end if;
  addr:=sha256(decode(cap,'hex'));
  if op='next' then
    select packet into raw from couple_relay.envelopes
      where box=addr and expires>now() and packet is not null order by created,id limit 1;
    return coalesce(replace(encode(raw,'base64'),chr(10),''),'empty');
  end if;
  if op='trim' then
    if length(body)>1220 or body !~ '^[0-9a-f,-]*$' then return 'invalid'; end if;
    kept:=string_to_array(body,',')::uuid[];
    delete from couple_relay.envelopes where box=addr and packet is not null and not(id=any(kept));
    return 'ok';
  end if;
  if mid !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return 'invalid'; end if;
  item:=mid::uuid;
  if op='ack' then
    -- Only the digest remains for retry confirmation. Never extend expiry.
    update couple_relay.envelopes set packet=null where box=addr and id=item
      and packet is not null and encode(digest,'hex')=body and expires>now();
    return 'ok';
  end if;
  if op<>'put' or length(body)<840 then return 'invalid'; end if;
  raw:=decode(body,'base64');
  if octet_length(raw) not between 633 and 264192 or substring(raw from 1 for 4)<>decode('4d434231','hex')
     or substring(raw from 169 for 36)<>convert_to(mid,'UTF8') then return 'invalid'; end if;
  -- Serialize the small test pool's allocation only, not polling.
  perform pg_advisory_xact_lock(4628231081907);
  delete from couple_relay.envelopes where box=addr and id=item and expires<=now();
  select * into prior from couple_relay.envelopes where box=addr and id=item;
  if found then
    if prior.digest<>sha256(raw) then return 'conflict'; end if;
    return case when prior.packet is null then 'stored' else 'queued' end;
  end if;
  if (select count(*) from couple_relay.envelopes where box=addr and packet is not null)>=32
     or (select count(*) from couple_relay.envelopes)>=4096
     or (select coalesce(sum(octet_length(packet)),0) from couple_relay.envelopes)+octet_length(raw)>16777216
     then return 'full'; end if;
  insert into couple_relay.envelopes(box,id,digest,packet) values(addr,item,sha256(raw),raw);
  return 'queued';
exception when invalid_text_representation or invalid_parameter_value then return 'invalid';
end $$;
revoke all on function couple_relay.exchange(text,text,text,text) from public,anon,authenticated;
grant usage on schema couple_relay to anon;
grant execute on function couple_relay.exchange(text,text,text,text) to anon;

create function public.couple_mail_v1(op text,cap text,mid text,body text)
returns text language sql security invoker set search_path='' as $$
  select couple_relay.exchange($1,$2,$3,$4)
$$;
revoke all on function public.couple_mail_v1(text,text,text,text) from public,authenticated;
grant execute on function public.couple_mail_v1(text,text,text,text) to anon;
select cron.schedule('couple-mail-expiry-v1','*/10 * * * *',
  'delete from couple_relay.envelopes where expires<=now()');
