-- Production: the spray report of each field / block / nethouse and crop,
-- from planting to the last harvest. When the last harvest date is entered
-- the report ends and a copy (PDF) is kept here -- for Doornbult also the
-- GLOBAL GAP one (only the chemicals on the Peppadew guide).
-- Run once in the Supabase SQL editor; safe to run again.
create table if not exists agro_spray_reports (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid not null references farms(id) on delete cascade,
  block_id uuid references production_blocks(id) on delete set null,
  planting_id uuid references production_plantings(id) on delete set null,
  kind text not null check (kind in ('actual', 'globalgap')),
  block_name text not null,         -- kept as it was, should the block change
  crop text not null,
  period_from date,
  period_to date not null,
  path text not null,               -- in the 'spray-reports' store
  file_name text not null,
  created_at timestamptz not null default now()
);
create index if not exists agro_spray_reports_idx on agro_spray_reports (farm_id, planting_id);

do $$
begin
  alter table agro_spray_reports enable row level security;
  drop policy if exists "Nanini users" on agro_spray_reports;
  create policy "Nanini users" on agro_spray_reports for all to authenticated using (public.is_app_user()) with check (public.is_app_user());
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'agro_spray_reports') then
    alter publication supabase_realtime add table agro_spray_reports;
  end if;
end $$;

insert into storage.buckets (id, name, public)
values ('spray-reports', 'spray-reports', false)
on conflict (id) do nothing;

-- Kept copies are read and added, never removed from the app.
drop policy if exists "Nanini users read spray reports" on storage.objects;
create policy "Nanini users read spray reports" on storage.objects for select to authenticated
  using (bucket_id = 'spray-reports' and public.is_app_user());
drop policy if exists "Nanini users add spray reports" on storage.objects;
create policy "Nanini users add spray reports" on storage.objects for insert to authenticated
  with check (bucket_id = 'spray-reports' and public.is_app_user());

notify pgrst, 'reload schema';

select 'spray reports ready' as done, (select count(*) from agro_spray_reports) as copies_kept;
