-- Production: what each chemical's label registers it for -- per crop, the
-- pest or disease and the rate, lowest to highest as on the label (rate_min
-- empty: one rate), with the label's remarks. rate_unit: 'L/ha', 'L/100 L', 'kg/ha', 'kg/100 L' (in the
-- product's unit) or the label's own (e.g. 'mL/plant', 'g/100 m row').
-- Shown on the chemical in the shed; on a spray instruction the crop and
-- pest fill in the rate. Run once in the Supabase SQL editor; safe to run again.
-- rate_min is the lowest rate on the label (empty when one rate), rate the highest.
create table if not exists agro_label_uses (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references agro_products(id) on delete cascade,
  crop text not null,
  pest text not null,
  rate_min numeric,
  rate numeric,
  rate_unit text,
  remarks text,
  sort int not null default 0,
  created_at timestamptz not null default now()
);
alter table agro_label_uses add column if not exists rate_min numeric;
create index if not exists agro_label_uses_product on agro_label_uses (product_id);

do $$
begin
  alter table agro_label_uses enable row level security;
  drop policy if exists "Nanini users" on agro_label_uses;
  create policy "Nanini users" on agro_label_uses for all to authenticated using (public.is_app_user()) with check (public.is_app_user());
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'agro_label_uses') then
    alter publication supabase_realtime add table agro_label_uses;
  end if;
end $$;

notify pgrst, 'reload schema';
