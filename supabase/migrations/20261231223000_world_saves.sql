-- The house two players share: moved furniture, bought items, solved puzzles, the cellar door.
-- Players can only reach it through these functions, which check they belong to that world.
alter table public.worlds
  add column data jsonb not null default '{}'::jsonb check (jsonb_typeof(data) = 'object' and pg_column_size(data) < 400000),
  add column rev integer not null default 1,
  add column updated_at timestamptz not null default now();

create function public.load_world(wid uuid) returns table (data jsonb, rev integer)
language sql stable security definer set search_path = '' as $$
  select w.data, w.rev from public.worlds w
  where w.id = wid and exists (select 1 from public.world_members m where m.world_id = w.id and m.player_id = (select auth.uid()))
$$;

-- Returns the new rev, or null if the other player saved first (the game then loads, merges and tries again)
create function public.save_world(wid uuid, new_data jsonb, old_rev integer) returns integer
language sql security definer set search_path = '' as $$
  update public.worlds w set data = new_data, rev = w.rev + 1, updated_at = now()
  where w.id = wid and w.rev = old_rev
    and exists (select 1 from public.world_members m where m.world_id = w.id and m.player_id = (select auth.uid()))
  returning w.rev
$$;
revoke all on function public.load_world(uuid), public.save_world(uuid, jsonb, integer) from public, anon;
grant execute on function public.load_world(uuid), public.save_world(uuid, jsonb, integer) to authenticated;
