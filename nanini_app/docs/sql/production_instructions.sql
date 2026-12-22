-- Production: application instructions (spray / fertilizer).
--
-- The hub writes the instruction (block, products and how much, the reason,
-- method / equipment, who must do it) and prints it. It shows on the phones
-- with the Spray & fertilizer task; the employee marks it completed there
-- with the amounts actually used. That comes to the hub to approve like any
-- other phone capture; once approved it is the spray / fertilizer record
-- and the stock comes off.
--
-- Status: open (to do) -> submitted (done on a phone, waiting for approval)
-- -> completed (approved). A rejected phone entry puts it back to open.
--
-- Safe to run again.

create table if not exists agro_instructions (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('spray', 'fertilizer')),
  farm_id uuid not null references farms(id) on delete cascade,
  block_id uuid not null references production_blocks(id) on delete cascade,
  planting_id uuid references production_plantings(id) on delete set null,
  planned_on date not null,
  area_ha numeric,
  target text,
  recommended_by text,
  operator_id uuid,
  operator_name text,
  equipment text,
  water_l numeric,
  method text,
  notes text,
  -- [{product_id, quantity}] -- the quantity for the whole block, in the
  -- product's unit (L or kg).
  products jsonb not null default '[]',
  status text not null default 'open' check (status in ('open', 'submitted', 'completed')),
  capture_entry_id uuid,
  application_id uuid references agro_applications(id) on delete set null,
  completed_on date,
  created_at timestamptz not null default now()
);
create index if not exists agro_instructions_idx on agro_instructions (farm_id, status, planned_on);

do $$
begin
  alter table agro_instructions enable row level security;
  drop policy if exists "Nanini users" on agro_instructions;
  create policy "Nanini users" on agro_instructions for all to authenticated using (public.is_app_user()) with check (public.is_app_user());
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'agro_instructions') then
    alter publication supabase_realtime add table agro_instructions;
  end if;
end $$;

-- A phone entry for an instruction moves the instruction along.
create or replace function agro_instruction_from_capture()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_id uuid;
begin
  if new.module not in ('spray', 'fertilizer') or coalesce(new.payload ->> 'instruction_id', '') !~* '^[0-9a-f-]{36}$' then
    return new;
  end if;
  v_id := (new.payload ->> 'instruction_id')::uuid;
  if new.status in ('pending', 'approving') then
    update agro_instructions set status = 'submitted', capture_entry_id = new.id
     where id = v_id and status = 'open';
  elsif new.status = 'rejected' then
    update agro_instructions set status = 'open', capture_entry_id = null
     where id = v_id and status = 'submitted' and capture_entry_id = new.id;
  elsif new.status = 'approved' then
    update agro_instructions set status = 'completed', capture_entry_id = new.id,
           application_id = (select a.id from agro_applications a where a.capture_entry_id = new.id order by a.created_at desc limit 1),
           completed_on = case when coalesce(new.payload ->> 'date', '') ~ '^\d{4}-\d{2}-\d{2}$' then (new.payload ->> 'date')::date end
     where id = v_id and status <> 'completed';
  end if;
  return new;
end;
$$;

drop trigger if exists agro_instruction_from_capture on capture_entries;
create trigger agro_instruction_from_capture after insert or update of status on capture_entries
  for each row execute function agro_instruction_from_capture();

-- What a phone with the Spray & fertilizer task picks from: as before, plus
-- the open instructions.
create or replace function capture_production(p_device_id uuid)
returns json
language plpgsql stable security definer set search_path = public
as $$
begin
  if not _capture_device_ok(p_device_id) then
    raise exception 'This phone is not approved';
  end if;
  if not exists (select 1 from capture_devices where id = p_device_id and 'production' = any (modules)) then
    return json_build_object('blocks', '[]'::json, 'products', '[]'::json, 'instructions', '[]'::json);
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
               order by a.name), '[]') from agro_products a where a.active),
    'instructions', (select coalesce(json_agg(json_build_object(
                 'id', i.id, 'kind', i.kind, 'block_id', i.block_id, 'planting_id', i.planting_id,
                 'planned_on', i.planned_on, 'target', i.target, 'method', i.method, 'equipment', i.equipment,
                 'water_l', i.water_l, 'recommended_by', i.recommended_by,
                 'operator_id', i.operator_id, 'operator_name', i.operator_name, 'notes', i.notes,
                 'products', i.products)
               order by i.planned_on, i.created_at), '[]')
               from agro_instructions i join production_blocks b on b.id = i.block_id and b.active
              where i.status = 'open'));
end;
$$;
grant execute on function capture_production(uuid) to anon, authenticated;

select 'application instructions ready' as done,
       (select count(*) from agro_instructions where status = 'open') as open,
       (select count(*) from agro_instructions where status = 'submitted') as waiting_for_approval,
       (select count(*) from agro_instructions where status = 'completed') as completed;
