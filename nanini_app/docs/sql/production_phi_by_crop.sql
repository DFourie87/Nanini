-- Production: a chemical's withholding period per crop, as on the label
-- (e.g. {"Tomatoes": 3, "Potatoes": 14}). phi_days stays for crops not in
-- the list. Safe to run again.
alter table agro_products add column if not exists phi_by_crop jsonb not null default '{}';

select 'withholding per crop ready' as done,
       (select count(*) from agro_products where kind = 'chemical' and phi_by_crop <> '{}') as chemicals_with_crops;
