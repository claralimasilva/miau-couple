create table couple_relay.invites (
 box bytea primary key, owner_key bytea not null, guest_key bytea,
 expires timestamptz not null default now()+interval '2 minutes',
 closed boolean not null default false
);
create table couple_relay.flights (
 box bytea references couple_relay.invites on delete cascade,
 sender boolean not null, seq integer not null, payload bytea not null,
 primary key(box,sender,seq)
);
alter table couple_relay.invites enable row level security;
alter table couple_relay.flights enable row level security;
revoke all on couple_relay.invites,couple_relay.flights from public,anon,authenticated;
create function couple_relay.pair(op text,cap text,mid text,body text)
returns text language plpgsql security definer set search_path='' as $$
declare
 addr bytea;
 actor bytea;
 room couple_relay.invites%rowtype;
 host boolean;
 n integer;
 raw bytea;
begin
 if cap is null or mid is null or op is null or body is null or
    octet_length(cap)<>64 or octet_length(mid)<>64 or cap=mid or
    cap !~ '^[0-9a-f]+$' or mid !~ '^[0-9a-f]+$' or
    octet_length(op)>8 or octet_length(body)>44000 then return 'invalid'; end if;
 addr:=sha256(decode(cap,'hex'));
 actor:=sha256(decode(mid,'hex'));
 if op='open' then
   perform pg_advisory_xact_lock(4628231081922);
   delete from couple_relay.invites where expires<=now();
   if (select count(*) from couple_relay.invites)>=128 then return 'full'; end if;
   insert into couple_relay.invites(box,owner_key) values(addr,actor) on conflict do nothing;
   if not found then return 'used'; end if;
   return 'ok';
 end if;
 select * into room from couple_relay.invites where box=addr for update;
 if not found or room.expires<=now() or room.closed then return 'expired'; end if;
 host:=room.owner_key=actor;
 if op='join' then
   if host or room.guest_key is not null then return 'used'; end if;
   update couple_relay.invites set guest_key=actor where box=addr;
   return 'ok';
 end if;
 if not host and room.guest_key is distinct from actor then return 'denied'; end if;
 if op='cancel' then
   update couple_relay.invites set closed=true where box=addr;
   delete from couple_relay.flights where box=addr;
   return 'ok';
 end if;
 if op !~ '^[rw][0-9]{1,2}$' then return 'invalid'; end if;
 n:=substr(op,2)::integer;
 if n>=64 then return 'full'; end if;
 if left(op,1)='r' then
   select payload into raw from couple_relay.flights where box=addr and sender<>host and seq=n;
   return coalesce(replace(encode(raw,'base64'),chr(10),''),'empty');
 end if;
 if room.guest_key is null then return 'denied'; end if;
 raw:=decode(body,'base64');
 if octet_length(raw) not between 5 and 32768 or
    (select coalesce(sum(octet_length(payload)),0) from couple_relay.flights where box=addr)+octet_length(raw)>131072
    then return 'full'; end if;
 insert into couple_relay.flights values(addr,host,n,raw) on conflict do nothing;
 if not found then return 'used'; end if;
 return 'ok';
exception when invalid_parameter_value then return 'invalid';
end $$;
revoke all on function couple_relay.pair(text,text,text,text) from public,anon,authenticated;
grant execute on function couple_relay.pair(text,text,text,text) to anon;
create function public.couple_pair_v1(op text,cap text,mid text,body text)
returns text language sql security invoker set search_path='' as $$
 select couple_relay.pair($1,$2,$3,$4)
$$;
revoke all on function public.couple_pair_v1(text,text,text,text) from public,authenticated;
grant execute on function public.couple_pair_v1(text,text,text,text) to anon;
select cron.schedule('couple-pair-expiry-v1','* * * * *',
 'delete from couple_relay.invites where expires<=now()');
notify pgrst, 'reload schema';
