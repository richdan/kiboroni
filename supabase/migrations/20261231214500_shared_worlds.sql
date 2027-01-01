-- Each player's own pufferfish colour
alter table public.players add column colour text not null default 'pink'
  check (colour in ('pink', 'sky', 'mint', 'sunny', 'lilac', 'peach', 'cherry'));
grant update (colour) on public.players to authenticated;
create policy "change own colour" on public.players for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- A shared world belongs to two players. The join code works once, then it's cleared.
create table public.worlds (
  id uuid primary key default gen_random_uuid(),
  join_code text unique,
  created_at timestamptz not null default now()
);
create table public.world_members (
  world_id uuid not null references public.worlds (id) on delete cascade,
  player_id uuid not null references public.players (id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (world_id, player_id)
);
create index world_members_player on public.world_members (player_id);
alter table public.worlds enable row level security;
alter table public.world_members enable row level security;
revoke all on public.worlds, public.world_members from anon, authenticated;
grant select on public.world_members to authenticated;
grant all on public.worlds, public.world_members to service_role;
create policy "read own memberships" on public.world_members for select to authenticated
  using (player_id = (select auth.uid()));

-- Everything else about worlds goes through these functions, which check who is asking.
create function public.my_worlds()
returns table (world_id uuid, join_code text, friend_id uuid, friend text, friend_colour text)
language sql stable security definer set search_path = '' as $$
  select w.id, w.join_code, p.id, p.username, p.colour
  from public.world_members me
  join public.worlds w on w.id = me.world_id
  left join public.world_members o on o.world_id = w.id and o.player_id <> me.player_id
  left join public.players p on p.id = o.player_id
  where me.player_id = (select auth.uid())
  order by w.created_at
$$;

create function public.create_world() returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := auth.uid(); wid uuid; code text; b integer;
  letters constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
begin
  perform 1 from public.players where id = uid for update; -- one request at a time per player
  if not found then raise exception 'not a player' using errcode = '42501'; end if;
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

create function public.join_world(code text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); wid uuid; host uuid; existing uuid;
begin
  if not exists (select 1 from public.players where id = uid) then raise exception 'not a player' using errcode = '42501'; end if;
  select id into wid from public.worlds where join_code = upper(trim(code)) for update;
  if wid is null then return null; end if;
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

revoke all on function public.my_worlds(), public.create_world(), public.join_world(text) from public, anon;
grant execute on function public.my_worlds(), public.create_world(), public.join_world(text) to authenticated;

-- Live channels: only a world's own members can listen or send on "world:<id>"
create policy "members hear their world" on realtime.messages for select to authenticated
  using (extension = 'broadcast' and exists (select 1 from public.world_members m
    where m.player_id = (select auth.uid()) and 'world:' || m.world_id::text = (select realtime.topic())));
create policy "members speak in their world" on realtime.messages for insert to authenticated
  with check (extension = 'broadcast' and exists (select 1 from public.world_members m
    where m.player_id = (select auth.uid()) and 'world:' || m.world_id::text = (select realtime.topic())));
