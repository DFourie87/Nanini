-- Production: a buyer's spray guide for a crop on a farm (e.g. the Peppadew
-- Plant Protection Guide for the Capsicum on Doornbult, for GLOBAL GAP):
-- the chemicals allowed, their dose and withholding days. A spray on that
-- crop and farm with a chemical not on it gets a red warning; the dose
-- shows next to the ones on it. Filled with its own SQL. Safe to run again.
create table if not exists agro_spray_guide (
  id uuid primary key default gen_random_uuid(),
  guide text not null,              -- 'Peppadew Plant Protection Guide'
  revised text,                     -- 'December 2026'
  farm_id uuid not null references farms(id) on delete cascade,
  crops text[] not null,            -- the planting's crop contains one of these (lower case)
  problem text,                     -- 'Thrips', 'Bollworm' ...
  products text not null,           -- the names as in the guide: 'Aroxy / Amistar / Mirador / Obstructo'
  active_ingredient text,
  status text,                      -- 'YES' (registered), 'Biological insect control', 'surfactant' ...
  dose text,
  phi_days int,                     -- the guide's withholding days (null: no indication)
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists agro_spray_guide_idx on agro_spray_guide (farm_id, sort);

do $$
begin
  alter table agro_spray_guide enable row level security;
  drop policy if exists "Nanini users" on agro_spray_guide;
  create policy "Nanini users" on agro_spray_guide for all to authenticated using (public.is_app_user()) with check (public.is_app_user());
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'agro_spray_guide') then
    alter publication supabase_realtime add table agro_spray_guide;
  end if;
end $$;

notify pgrst, 'reload schema';
