-- Players: one row per account. Rows are only ever created by the "players" function.
create table public.players (
  id uuid primary key references auth.users (id) on delete cascade,
  username text not null unique check (username ~ '^[a-z0-9_-]{3,16}$'),
  is_parent boolean not null default false,
  created_at timestamptz not null default now()
);

-- Solo progress: one save per player. rev goes up by one on every write, so a device
-- holding an old copy can tell that another device has saved since.
create table public.solo_saves (
  player_id uuid primary key references public.players (id) on delete cascade,
  data jsonb not null check (jsonb_typeof(data) = 'object' and octet_length(data::text) < 200000),
  rev integer not null default 1,
  updated_at timestamptz not null default now()
);

create function public.bump_save() returns trigger language plpgsql set search_path = '' as $$
begin
  new.rev := case when tg_op = 'UPDATE' then old.rev + 1 else 1 end;
  new.updated_at := now();
  return new;
end $$;
create trigger bump_save before insert or update on public.solo_saves
  for each row execute function public.bump_save();

alter table public.players enable row level security;
alter table public.solo_saves enable row level security;

revoke all on public.players, public.solo_saves from anon, authenticated;
grant select on public.players to authenticated;
grant select, insert on public.solo_saves to authenticated;
grant update (data) on public.solo_saves to authenticated;
grant all on public.players, public.solo_saves to service_role;

create policy "read own player" on public.players for select to authenticated
  using (id = (select auth.uid()));
create policy "read own save" on public.solo_saves for select to authenticated
  using (player_id = (select auth.uid()));
create policy "create own save" on public.solo_saves for insert to authenticated
  with check (player_id = (select auth.uid()));
create policy "update own save" on public.solo_saves for update to authenticated
  using (player_id = (select auth.uid())) with check (player_id = (select auth.uid()));
