-- Hosts: the only players who can start shared games and add new players. A parent chooses them.
-- Every shared game must have a host in it, so there are never more games going on than hosts.
alter table public.players
  add column is_host boolean not null default false,
  add column added_by uuid references public.players (id) on delete set null;
create index players_added_by on public.players (added_by);

create function public.has_host(wid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.world_members m join public.players p on p.id = m.player_id
    where m.world_id = wid and p.is_host)
$$;
revoke all on function public.has_host(uuid) from public, anon;
grant execute on function public.has_host(uuid) to authenticated;

create or replace function public.my_worlds()
returns table (world_id uuid, join_code text, friend_id uuid, friend text, friend_colour text)
language sql stable security definer set search_path = '' as $$
  select w.id, w.join_code, p.id, p.username, p.colour
  from public.world_members me
  join public.worlds w on w.id = me.world_id
  left join public.world_members o on o.world_id = w.id and o.player_id <> me.player_id
  left join public.players p on p.id = o.player_id
  where me.player_id = (select auth.uid()) and public.has_host(w.id)
  order by w.created_at
$$;

create or replace function public.create_world() returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := auth.uid(); wid uuid; code text; b integer; host boolean;
  letters constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
begin
  select is_host into host from public.players where id = uid for update; -- one request at a time per player
  if host is not true then raise exception 'not a host' using errcode = '42501'; end if;
  -- still waiting for someone to join the last one? use that
  select w.id into wid from public.worlds w join public.world_members m on m.world_id = w.id
    where m.player_id = uid and w.join_code is not null limit 1;
  if wid is not null then return wid; end if;
  loop
    code := '';
    for b in select get_byte(extensions.gen_random_bytes(6), i) from generate_series(0, 5) i loop
      code := code || substr(letters, 1 + b % length(letters), 1);
    end loop;
    begin
      insert into public.worlds (join_code) values (code) returning id into wid;
      exit;
    exception when unique_violation then null;
    end;
  end loop;
  insert into public.world_members (world_id, player_id) values (wid, uid);
  return wid;
end $$;

create or replace function public.join_world(code text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); wid uuid; host uuid; existing uuid;
begin
  if not exists (select 1 from public.players where id = uid) then raise exception 'not a player' using errcode = '42501'; end if;
  select id into wid from public.worlds where join_code = upper(trim(code)) for update;
  if wid is null or not public.has_host(wid) then return null; end if;
  select player_id into host from public.world_members where world_id = wid;
  if host = uid then return wid; end if;
  -- these two already share a world: carry on with that one
  select a.world_id into existing from public.world_members a
    join public.world_members b on b.world_id = a.world_id and b.player_id = host
    where a.player_id = uid limit 1;
  if existing is not null then return existing; end if;
  insert into public.world_members (world_id, player_id) values (wid, uid);
  update public.worlds set join_code = null where id = wid;
  return wid;
end $$;

-- Live channels: a world's own members, and only while one of them is a host
alter policy "members hear their world" on realtime.messages
  using (extension = 'broadcast' and exists (select 1 from public.world_members m
    where m.player_id = (select auth.uid()) and 'world:' || m.world_id::text = (select realtime.topic()) and public.has_host(m.world_id)));
alter policy "members speak in their world" on realtime.messages
  with check (extension = 'broadcast' and exists (select 1 from public.world_members m
    where m.player_id = (select auth.uid()) and 'world:' || m.world_id::text = (select realtime.topic()) and public.has_host(m.world_id)));
