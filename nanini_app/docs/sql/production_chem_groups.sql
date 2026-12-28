-- Production > Stock > Chemical list: seven buttons -- Fungicide,
-- Insecticide, Herbicide, Nematodes, Foliar fertilizer, Adjuvants, Others.
-- Two new types: nematicide and adjuvant (wetters and adjuvants only); the
-- rest that is none of these stays other (sucker control, growth
-- regulators, rat bait, soil products). By their labels:
--   Nematodes: Alvuran 100G, Velum 10 GR
--   Adjuvants: Allbuff, Aqua-Right 5, Break Thru S240, Interlock, Wetcit Duo
--   Others:    Deca-Suckeride, N-Decanol EC, Avocet, Knaagdood,
--              Storm Secure 20G, Biocult Mycorrhizae, Genie Hume
-- Run once in the Supabase SQL editor. Safe to run again.

alter table agro_products add column if not exists chem_type text;
alter table agro_products drop constraint if exists agro_products_chem_type_check;
alter table agro_products add constraint agro_products_chem_type_check
  check (chem_type in ('fungicide', 'insecticide', 'herbicide', 'nematicide', 'foliar', 'adjuvant', 'other'));

update agro_products set chem_type = 'nematicide'
 where kind = 'chemical'
   and regexp_replace(lower(name), '[^a-z0-9]', '', 'g') like any (array['alvuran100g%', 'velum10gr%']);

update agro_products set chem_type = 'adjuvant'
 where kind = 'chemical'
   and regexp_replace(lower(name), '[^a-z0-9]', '', 'g') like any (array['allbuff%', 'aquaright5%', 'breakthrus240%', 'interlock%', 'wetcitduo%']);

update agro_products set chem_type = 'other'
 where kind = 'chemical'
   and regexp_replace(lower(name), '[^a-z0-9]', '', 'g') like any (array['decasuckeride%', 'ndecanol%', 'avocet%', 'knaagdood%', 'stormsecure20g%', 'biocultmycorrhizae%', 'geniehume%']);

notify pgrst, 'reload schema';

-- Each button's chemicals; "not sorted yet": no type, to be given one.
select coalesce(case chem_type when 'fungicide' then 'Fungicide' when 'insecticide' then 'Insecticide' when 'herbicide' then 'Herbicide'
                               when 'nematicide' then 'Nematodes' when 'foliar' then 'Foliar fertilizer' when 'adjuvant' then 'Adjuvants'
                               when 'other' then 'Others' end, 'NOT SORTED YET') as button,
       count(*) as chemicals,
       string_agg(name, ', ' order by name) as names
  from agro_products
 where kind = 'chemical'
 group by chem_type
 order by min(case chem_type when 'fungicide' then 1 when 'insecticide' then 2 when 'herbicide' then 3 when 'nematicide' then 4
                             when 'foliar' then 5 when 'adjuvant' then 6 when 'other' then 7 else 8 end);
