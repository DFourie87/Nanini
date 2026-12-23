-- Production: quotations and orders for chemicals and fertilizers -- one
-- per supplier, with the farm to deliver to and each product's quantity and
-- pack size. Kept with their status: requested (a quotation), ordered,
-- received. Made in Production > Stock > Quotations & orders.
-- Run once in the Supabase SQL editor; safe to run again.
create table if not exists agro_orders (
  id uuid primary key default gen_random_uuid(),
  no bigint generated always as identity,
  kind text not null check (kind in ('quote', 'order')),
  status text not null default 'requested' check (status in ('requested', 'ordered', 'received')),
  supplier text not null,
  farm_id uuid not null references farms(id) on delete cascade,  -- deliver to
  lines jsonb not null default '[]',                           -- [{product_id, name, active, quantity, unit, pack}]
  notes text,
  made_on date not null default current_date,
  ordered_on date,
  received_on date,
  created_at timestamptz not null default now()
);
create index if not exists agro_orders_idx on agro_orders (status, made_on);

do $$
begin
  alter table agro_orders enable row level security;
  drop policy if exists "Nanini users" on agro_orders;
  create policy "Nanini users" on agro_orders for all to authenticated using (public.is_app_user()) with check (public.is_app_user());
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'agro_orders') then
    alter publication supabase_realtime add table agro_orders;
  end if;
end $$;

notify pgrst, 'reload schema';

select 'quotations and orders ready' as done, (select count(*) from agro_orders) as kept;
