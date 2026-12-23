-- Production: a chemical's type -- fungicide, insecticide, herbicide, foliar
-- (fertilizer) or other (adjuvant, growth regulator, rat bait ...). The
-- chemical shed groups by it; set in Production > Stock > Chemicals.
-- Safe to run again.
alter table agro_products add column if not exists chem_type text;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'agro_products_chem_type_check') then
    alter table agro_products add constraint agro_products_chem_type_check
      check (chem_type in ('fungicide', 'insecticide', 'herbicide', 'foliar', 'other'));
  end if;
end $$;

-- The app sees the new column at once.
notify pgrst, 'reload schema';
