-- Buffalo app > Log > Measurement: every horn measurement kept (inches), for
-- each animal's growth graph; and Boss L / Boss R on the herd register.
-- Run once in the Supabase SQL editor; safe to re-run.

create table if not exists game_measurements (
  id uuid primary key default gen_random_uuid(),
  species text not null default 'Buffalo',
  tag text not null,
  measured_on date not null,
  -- Inches (decimal: 30 4/8" is 30.5).
  rw numeric,
  tip_tip numeric,
  inner_tip_tip numeric,
  boss_l numeric,
  boss_r numeric,
  sci numeric,
  notes text,
  created_at timestamptz not null default now()
);
create index if not exists game_measurements_tag on game_measurements (species, tag, measured_on);

-- The herd register: the bosses' size as on the latest measurement (e.g. 7 2/8").
alter table game_animals add column if not exists boss_l text;
alter table game_animals add column if not exists boss_r text;

-- Same rule as every other table: logged-in Nanini users only.
do $$
begin
  alter table game_measurements enable row level security;
  drop policy if exists "Nanini users" on game_measurements;
  create policy "Nanini users" on game_measurements for all to authenticated using (public.is_app_user()) with check (public.is_app_user());
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'game_measurements') then
    alter publication supabase_realtime add table game_measurements;
  end if;
end $$;

-- The measurements already in the register (Spread (RW), SCI "75.75 (61.75 +
-- 7 + 7)", Last measured) start each animal's history -- once.
create or replace function pg_temp._inches(t text) returns numeric language sql immutable as $$
  select case when m is null then null
              else round(replace(m[1], ',', '.')::numeric + coalesce(m[2]::numeric / nullif(m[3]::numeric, 0), 0), 3) end
    from (select regexp_match(coalesce(t, ''), '(\d+(?:[.,]\d+)?)(?:[\s-]+(\d+)/(\d+))?') as m) x
$$;

insert into game_measurements (species, tag, measured_on, rw, tip_tip, boss_l, boss_r, sci, notes)
select a.species, a.tag, a.measured::date, pg_temp._inches(a.horns),
       s[2]::numeric, s[3]::numeric, s[4]::numeric, s[1]::numeric, 'From the register'
  from game_animals a
  left join lateral (select regexp_match(coalesce(a.sci, ''),
         '^\s*(\d+(?:\.\d+)?)\s*(?:\(\s*(\d+(?:\.\d+)?)\s*\+\s*(\d+(?:\.\d+)?)\s*\+\s*(\d+(?:\.\d+)?)\s*\))?') as s) p on true
 where a.measured ~ '^\d{4}-\d{2}-\d{2}$'
   and (a.horns is not null or a.sci is not null)
   and not exists (select 1 from game_measurements g where g.species = a.species and g.tag = a.tag and g.measured_on = a.measured::date);

select (select count(*) from game_measurements) as measurements_kept,
       (select count(distinct tag) from game_measurements) as animals_with_measurements;
