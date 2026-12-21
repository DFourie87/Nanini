-- Hub > Production (run once in the Supabase SQL editor; safe to re-run).
-- Per farm: its fields, blocks and nethouses (drawn on the farm map), what
-- is planted in each (planted, harvest started, harvest ended), the spray
-- and fertilizer applications (GLOBALG.A.P. records), and the farm's
-- chemical shed and fertilizer shed: stock received, used (the
-- applications), thrown away and counted.

create table if not exists production_blocks (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid not null references farms(id) on delete cascade,
  name text not null,
  kind text not null default 'field' check (kind in ('field', 'block', 'nethouse')),
  area_ha numeric,
  -- The outline drawn on the map: [[lat, lng], ...]
  boundary jsonb,
  notes text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists production_blocks_farm_idx on production_blocks (farm_id);

create table if not exists production_plantings (
  id uuid primary key default gen_random_uuid(),
  block_id uuid not null references production_blocks(id) on delete cascade,
  crop text not null,
  variety text,
  area_ha numeric,
  planted_on date,
  harvest_start date,
  harvest_end date,
  notes text,
  created_at timestamptz not null default now()
);
create index if not exists production_plantings_block_idx on production_plantings (block_id);

-- The chemicals (plant protection products) and fertilizers, for every farm.
create table if not exists agro_products (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('chemical', 'fertilizer')),
  name text not null,
  active_ingredient text,
  registration_no text,
  unit text not null default 'L' check (unit in ('L', 'kg')),
  phi_days integer,
  rei_hours integer,
  nutrients text,
  notes text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- A farm's shed: stock received (+), thrown away / returned (-), or counted
-- (the quantity on the shelf that day). What the applications used comes off
-- by itself.
create table if not exists agro_stock_moves (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid not null references farms(id) on delete cascade,
  product_id uuid not null references agro_products(id) on delete cascade,
  move_date date not null,
  kind text not null check (kind in ('received', 'disposed', 'count')),
  quantity numeric not null check (quantity >= 0),
  supplier text,
  invoice_no text,
  batch_no text,
  expiry_date date,
  done_by text,
  notes text,
  created_at timestamptz not null default now()
);
create index if not exists agro_stock_moves_idx on agro_stock_moves (farm_id, product_id, move_date);

create table if not exists agro_applications (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('spray', 'fertilizer')),
  farm_id uuid not null references farms(id) on delete cascade,
  block_id uuid not null references production_blocks(id) on delete cascade,
  planting_id uuid references production_plantings(id) on delete set null,
  applied_on date not null,
  start_time text,
  end_time text,
  area_ha numeric,
  -- Spray: the pest, disease or weed; fertilizer: why (e.g. top dressing).
  target text,
  recommended_by text,
  operator_id uuid,
  operator_name text,
  equipment text,
  water_l numeric,
  method text,
  weather text,
  notes text,
  capture_entry_id uuid,
  created_at timestamptz not null default now()
);
create index if not exists agro_applications_idx on agro_applications (farm_id, applied_on);

create table if not exists agro_application_products (
  id uuid primary key default gen_random_uuid(),
  application_id uuid not null references agro_applications(id) on delete cascade,
  product_id uuid not null references agro_products(id),
  -- What went on, in the product's unit (L or kg).
  quantity numeric not null check (quantity >= 0),
  rate numeric,
  rate_unit text,
  batch_no text
);
create index if not exists agro_application_products_app_idx on agro_application_products (application_id);

-- GLOBALG.A.P. IFA v6: the seed / plants used (source and batch or
-- certificate), the crops each chemical is registered for (the list of
-- approved products), and what happened to the spray mix left over.
alter table production_plantings add column if not exists seed_source text;
alter table production_plantings add column if not exists seed_batch text;
alter table agro_products add column if not exists crops text;
alter table agro_applications add column if not exists surplus text;
-- As on the Peppadew GLOBALG.A.P. v6 sheets (REC-FV-32.02, 29.01, 20.04.01).
alter table agro_applications add column if not exists end_date date;
alter table agro_applications add column if not exists safety_wear text;
alter table agro_applications add column if not exists harvest_date date;
alter table agro_products add column if not exists organic boolean;
alter table agro_products add column if not exists n_pct numeric;
alter table agro_products add column if not exists p_pct numeric;
alter table agro_products add column if not exists k_pct numeric;
alter table agro_stock_moves add column if not exists order_date date;
-- Fertilizer: Ca, Mg, S and the micro elements, kg per 100 kg / 100 L: {"Zn": 0.5, "B": 0.1}.
alter table agro_products add column if not exists elements jsonb;

-- Same rule as every other table: logged-in Nanini users only.
do $$
declare
  t text;
begin
  foreach t in array array['production_blocks', 'production_plantings', 'agro_products', 'agro_stock_moves',
                           'agro_applications', 'agro_application_products'] loop
    execute format('alter table %I enable row level security', t);
    execute format('drop policy if exists "Nanini users" on %I', t);
    execute format('create policy "Nanini users" on %I for all to authenticated using (public.is_app_user()) with check (public.is_app_user())', t);
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = t) then
      execute format('alter publication supabase_realtime add table %I', t);
    end if;
  end loop;
end $$;

-- Nanini Capture: spray and fertilizer applications from the phones,
-- approved in the hub's Production.
alter table capture_entries drop constraint if exists capture_entries_module_check;
alter table capture_entries add constraint capture_entries_module_check
  check (module in ('diesel_usage', 'diesel_purchase', 'hours', 'kg', 'tuckshop', 'delivery', 'employee', 'pay_check',
                    'work_groups', 'supplier_doc', 'timesheet', 'fridge_sheet', 'cash_slip', 'spray', 'fertilizer'));

-- What a phone with the Spray & fertilizer task picks from.
create or replace function capture_production(p_device_id uuid)
returns json
language plpgsql stable security definer set search_path = public
as $$
begin
  if not _capture_device_ok(p_device_id) then
    raise exception 'This phone is not approved';
  end if;
  if not exists (select 1 from capture_devices where id = p_device_id and 'production' = any (modules)) then
    return json_build_object('blocks', '[]'::json, 'products', '[]'::json);
  end if;
  return json_build_object(
    'blocks', (select coalesce(json_agg(json_build_object(
                 'id', b.id, 'name', b.name, 'farm_id', b.farm_id, 'kind', b.kind, 'area_ha', b.area_ha,
                 -- What is in it now: the latest planting not harvested yet.
                 'crop', (select concat_ws(' ', p.crop, p.variety) from production_plantings p
                           where p.block_id = b.id and p.harvest_end is null order by p.planted_on desc nulls last limit 1),
                 'planting_id', (select p.id from production_plantings p
                           where p.block_id = b.id and p.harvest_end is null order by p.planted_on desc nulls last limit 1))
               order by b.name), '[]') from production_blocks b where b.active),
    'products', (select coalesce(json_agg(json_build_object('id', a.id, 'name', a.name, 'kind', a.kind, 'unit', a.unit)
               order by a.name), '[]') from agro_products a where a.active));
end;
$$;
grant execute on function capture_production(uuid) to anon, authenticated;

select 'production tables ready' as done,
       (select count(*) from production_blocks) as fields_blocks_nethouses,
       (select count(*) from agro_products) as products;
