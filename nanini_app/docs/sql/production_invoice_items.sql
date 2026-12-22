-- Production: the fertilizers and chemicals to pick from (shed and
-- applications) come from the suppliers' invoices, and stay up to date:
--   Omnia                          -> fertilizers
--   Kalkor (gypsum)                -> fertilizers, not kept in the shed
--   Novon, Laeveld, AECI (Nulandis) -> chemicals
-- Every item on their invoices (supplier_doc_lines, read from the PDFs by
-- scripts/fetch_supplier_docs.py) becomes a product, once; a new item on a
-- later invoice is added as soon as its lines come in. Discount, transport
-- and delivery lines are left out. A product that isn't one (or isn't used
-- any more): switch off "Still used" in Production > Stock > Chemicals /
-- Fertilizers -- it is never added again.
-- Run once in the Supabase SQL editor after production.sql and
-- suppliers_purchases.sql; safe to run again.

-- Fertilizers' (and foliar fertilizers') other elements, as in production.sql.
alter table agro_products add column if not exists elements jsonb;
-- Which supplier's invoices it came from.
alter table agro_products add column if not exists supplier text;
-- Its price per L / kg (excl. VAT): from the latest invoice it is on, or
-- typed in (price_manual: then the invoices no longer change it).
alter table agro_products add column if not exists price numeric;
alter table agro_products add column if not exists price_date date;
alter table agro_products add column if not exists price_source text;
alter table agro_products add column if not exists price_manual boolean not null default false;
-- Kept in the shed (stock and counts), or not: Kalkor's gypsum goes
-- straight onto the lands.
alter table agro_products add column if not exists in_shed boolean not null default true;
-- Its other names on the invoices: a double that was removed ("AVOCET 1L"
-- kept as "Avocet - 1 L") -- its invoices stay with it and don't add the
-- double again.
alter table agro_products add column if not exists other_names text[] not null default '{}';

-- [p_name] is [p]'s name on an invoice: its own, or one of its other names.
create or replace function agro_named(p agro_products, p_name text)
returns boolean language sql stable as $$
  select lower(p.name) = lower(p_name) or exists (select 1 from unnest(p.other_names) o where lower(o) = lower(p_name));
$$;

-- The kind of product a supplier's invoices hold, or null: not one of them.
create or replace function agro_kind_for_supplier(p_supplier text)
returns text language sql immutable as $$
  select case
    when p_supplier ilike '%omnia%' or p_supplier ilike '%kalkor%' then 'fertilizer'
    when p_supplier ilike '%novon%' or p_supplier ilike '%laeveld%' or p_supplier ilike '%aeci%' or p_supplier ilike '%nulandis%' then 'chemical'
  end
$$;

-- The product name from an invoice line ("POTASSIUM SULPHATE GRAN 50KG
-- Factored Goods" -> "POTASSIUM SULPHATE GRAN 50KG"), or null: not a product
-- (discount, transport, delivery, interest...).
create or replace function agro_item_name(p_description text)
returns text language plpgsql immutable as $$
declare
  n text := btrim(regexp_replace(coalesce(p_description, ''), '\s+', ' ', 'g'));
begin
  n := btrim(regexp_replace(n, '\s*Factored Goods\s*$', '', 'i'));
  if n !~ '[A-Za-z]{2}' then return null; end if;
  if n ~* '(discount|korting|transport|vervoer|delivery|aflewering|freight|rounding|surcharge|handling)' then return null; end if;
  if n ~* '\m(interest|rente)\M' then return null; end if;
  return n;
end
$$;

-- Kept in the shed: everything but Kalkor's (gypsum, delivered in bulk).
create or replace function agro_supplier_in_shed(p_supplier text)
returns boolean language sql immutable as $$
  select not coalesce(p_supplier ilike '%kalkor%', false)
$$;

-- Litres or kg: fertilizers by the kg; a chemical by the kg when its name
-- says so ("KICKBACK 700 WP 5KG"), else litres.
create or replace function agro_item_unit(p_kind text, p_name text)
returns text language sql immutable as $$
  select case when p_kind = 'fertilizer' or p_name ~* '\d\s*(kg|g)\M' then 'kg' else 'L' end
$$;

-- The pack size in the product's unit from its name: "ALLBUFF-484SL-20L-ZA"
-- -> 20 (L), "KICKBACK 700 WP 5KG" -> 5 (kg), "500ML" -> 0.5 (L); the last
-- one in the name; null when there is none (or it is in another unit).
create or replace function agro_pack_size(p_name text, p_unit text)
returns numeric language plpgsql immutable as $$
declare
  m text[];
  v numeric;
  u text;
begin
  for m in select regexp_matches(coalesce(p_name, ''), '(\d+(?:[.,]\d+)?)\s*(ML|LTR|LT|L|KG|G)(?![A-Za-z])', 'gi') loop
    v := replace(m[1], ',', '.')::numeric;
    u := upper(m[2]);
  end loop;
  if v is null or v <= 0 then return null; end if;
  if p_unit = 'L' and u in ('L', 'LT', 'LTR') then return v; end if;
  if p_unit = 'L' and u = 'ML' then return v / 1000; end if;
  if p_unit = 'kg' and u = 'KG' then return v; end if;
  if p_unit = 'kg' and u = 'G' then return v / 1000; end if;
  return null;
end
$$;

-- The price per L / kg (excl. VAT) of an invoice line: Omnia and Kalkor
-- invoice by the ton, so per kg = amount / (tons x 1000); the others per pack, so
-- amount / (packs x the pack size in the name). Null: can't tell.
create or replace function agro_line_price(p_supplier text, p_name text, p_unit text, p_qty numeric, p_excl numeric)
returns numeric language plpgsql immutable as $$
declare
  pack numeric;
begin
  if coalesce(p_qty, 0) <= 0 or coalesce(p_excl, 0) <= 0 then return null; end if;
  if (p_supplier ilike '%omnia%' or p_supplier ilike '%kalkor%') and p_unit = 'kg' then
    return round(p_excl / (p_qty * 1000), 4);
  end if;
  pack := agro_pack_size(p_name, p_unit);
  if pack is null then return null; end if;
  return round(p_excl / (p_qty * pack), 4);
end
$$;

-- A chemical's name with capital first letters: "ABASHIELD 18 EW 20L" ->
-- "Abashield 18 EW 20L", "Acephate 750 SP - 1 Kg" -> "Acephate 750 SP - 1 kg".
-- Formulation codes (SC, EW, WG ...), words with digits ("484SL") and names
-- already in mixed case ("AbaShield") stay; the pack size at the end is
-- written L, kg, g or ml ("ALVURAN 100G": no other number, so 100G is its
-- name, not a pack size).
create or replace function agro_nice_name(p_name text)
returns text language plpgsql immutable as $$
declare
  toks text[] := array(select m[1] from regexp_matches(coalesce(p_name, ''), '([^\s-]+|[\s-]+)', 'g') m);
  words int[] := '{}';
  out text := '';
  t text;
  i int;
  last_w int;
  prev_w int;
  codes text[] := array['SC','EC','EW','WG','WDG','WP','SP','SL','SE','CS','GR','ME','OD','FS','DC','WS','SG','EO','ULV','UL','ZA','CE','SG','WSB','EG','TB','DP','AL','RTU','XL','SA'];
  unit_fix text;
begin
  for i in 1 .. coalesce(array_length(toks, 1), 0) loop
    if toks[i] !~ '^[\s-]+$' then words := words || i; end if;
  end loop;
  last_w := words[array_length(words, 1)];
  prev_w := words[array_length(words, 1) - 1];
  for i in 1 .. coalesce(array_length(toks, 1), 0) loop
    t := toks[i];
    if t ~ '^[\s-]+$' then
      out := out || t;
    elsif i = last_w and t ~* '^\d+([.,]\d+)?(ml|ltr|lt|l|kg|g)$' and array_to_string(toks[1:i-1], '') ~ '\d' then
      unit_fix := substring(t from '(?i)(ml|ltr|lt|l|kg|g)$');
      out := out || substring(t from '^\d+(?:[.,]\d+)?')
                 || case lower(unit_fix) when 'kg' then 'kg' when 'g' then 'g' when 'ml' then 'ml' else upper(unit_fix) end;
    elsif i = last_w and prev_w is not null and toks[prev_w] ~ '^\d+([.,]\d+)?$' and t ~* '^(ml|ltr|lt|l|kg|g)$' then
      out := out || case lower(t) when 'kg' then 'kg' when 'g' then 'g' when 'ml' then 'ml' else upper(t) end;
    elsif t ~ '\d' or upper(t) = any(codes) then
      out := out || upper(t);
    elsif t <> upper(t) and t <> lower(t) then
      out := out || t;
    else
      out := out || upper(left(t, 1)) || lower(substr(t, 2));
    end if;
  end loop;
  return out;
end
$$;

-- A chemical's name without its pack sizes ("ACE 750 SP 750G" -> "ACE 750
-- SP", "ALLBUFF-484SL-20L-ZA" -> "ALLBUFF-484SL-ZA"): the packaging doesn't
-- matter, its sizes are one product ("1LX12" too), and a supplier's "-ZA"
-- at the end goes. A G on the name's first number with a
-- pack size after it is its name, not grams: "ALVURAN 100G 25KG" ->
-- "ALVURAN 100G" (but "BIOCULT MYCORRHIZAE WS 200G" -> "BIOCULT MYCORRHIZAE WS").
create or replace function agro_strip_pack(p_name text)
returns text language plpgsql immutable as $$
declare
  v text;
begin
  -- Its first number's G is kept when a pack size follows (marked so the
  -- pack sizes leave it).
  v := regexp_replace(coalesce(p_name, ''), '^([^0-9]*\d+(?:[.,]\d+)?\s*)(g)(?![a-z])(?=.*\d\s*(ml|ltr|lt|l|kg|g)(?![a-z]))', '\1' || chr(1) || '\2', 'i');
  v := regexp_replace(v, '[\s-]*(?<![0-9.,])\d+(?:[.,]\d+)?\s*(ml|ltr|lt|l|kg|g)(?:\s*x\s*\d+)?(?![a-z])', '', 'gi');
  v := replace(v, chr(1), '');
  -- The supplier's code at the end ("-ZA", "_za") isn't part of the name.
  v := regexp_replace(v, '[\s_-]+za$', '', 'i');
  v := regexp_replace(v, '([-/_])\s*[-/_]+', '\1', 'g');
  v := regexp_replace(v, '^[\s/_-]+|[\s/_-]+$', '', 'g');
  v := regexp_replace(v, '\s+', ' ', 'g');
  return case when v = '' then p_name else v end;
end
$$;

-- A name to compare: small letters and digits only ("Defender-250EC" =
-- "Defender 250EC", "Flo-Bor" = "Flobor").
create or replace function agro_name_key(p_name text)
returns text language sql immutable as $$
  select regexp_replace(lower(coalesce(p_name, '')), '[^a-z0-9]', '', 'g');
$$;

-- A chemical's name in the hub: no pack size, capital first letters.
create or replace function agro_chem_name(p_name text)
returns text language sql immutable as $$
  select agro_nice_name(agro_strip_pack(p_name));
$$;

-- Makes an invoice item a product when it isn't one yet. A chemical goes
-- on the one of the same name without its pack size (spaces, dashes and
-- capitals aside), its invoice name kept with it for the price, or is
-- added under that name.
create or replace function agro_add_item(p_kind text, p_name text, p_supplier text)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_base text;
  v_id uuid;
begin
  if exists (select 1 from agro_products p where p.kind = p_kind and agro_named(p, p_name)) then
    return;
  end if;
  if p_kind <> 'chemical' then
    insert into agro_products (kind, name, unit, supplier, in_shed)
    values (p_kind, p_name, agro_item_unit(p_kind, p_name), p_supplier, agro_supplier_in_shed(p_supplier));
    return;
  end if;
  v_base := agro_chem_name(p_name);
  select p.id into v_id from agro_products p
   where p.kind = 'chemical' and agro_name_key(p.name) = agro_name_key(v_base) and p.unit = agro_item_unit(p_kind, p_name)
   order by p.created_at limit 1;
  if v_id is not null then
    update agro_products set other_names = array_append(other_names, p_name) where id = v_id;
  else
    insert into agro_products (kind, name, unit, supplier, in_shed, other_names)
    values ('chemical', v_base, agro_item_unit(p_kind, p_name), p_supplier, agro_supplier_in_shed(p_supplier),
            case when lower(v_base) = lower(p_name) then '{}'::text[] else array[p_name] end);
  end if;
end
$$;

-- Adds the line's item when it isn't a product yet (agro_add_item),
-- and its price from this invoice when it is the latest one.
create or replace function agro_products_from_invoice_line()
returns trigger language plpgsql security definer set search_path = public
as $$
declare
  v_supplier text;
  v_kind text;
  v_name text;
begin
  select s.name into v_supplier
    from supplier_docs d join suppliers s on s.id = d.supplier_id
   where d.id = new.doc_id and d.kind = 'invoice';
  v_kind := agro_kind_for_supplier(v_supplier);
  v_name := agro_item_name(new.description);
  if v_kind is null or v_name is null then
    return new;
  end if;
  perform agro_add_item(v_kind, v_name, v_supplier);
  update agro_products p
     set price = x.price, price_date = x.doc_date, price_source = x.source
    from (select agro_line_price(v_supplier, v_name, p2.unit, new.quantity, new.excl_amount) as price, d.doc_date,
                 v_supplier || ' invoice' || coalesce(' ' || d.reference, '') as source, p2.id
            from agro_products p2, supplier_docs d
           where p2.kind = v_kind and agro_named(p2, v_name) and d.id = new.doc_id) x
   where p.id = x.id and x.price is not null and not p.price_manual
     and (p.price_date is null or x.doc_date >= p.price_date);
  -- A new Kalkor gypsum item gets the analysis (the function is made further down).
  if v_supplier ilike '%kalkor%' then
    perform agro_gypsum_analysis();
  end if;
  -- A new Omnia item gets its default analysis (made further down).
  if v_supplier ilike '%omnia%' then
    perform agro_omnia_analysis();
  end if;
  return new;
end
$$;

drop trigger if exists agro_products_from_invoice_line on supplier_doc_lines;
create trigger agro_products_from_invoice_line
  after insert or update of description on supplier_doc_lines
  for each row execute function agro_products_from_invoice_line();

-- The items on the invoices already in.
select agro_add_item(x.kind, x.name, x.supplier)
  from (
    select distinct on (agro_kind_for_supplier(s.name), lower(agro_item_name(l.description)))
           agro_kind_for_supplier(s.name) as kind, agro_item_name(l.description) as name, s.name as supplier
      from supplier_doc_lines l
      join supplier_docs d on d.id = l.doc_id and d.kind = 'invoice'
      join suppliers s on s.id = d.supplier_id
     where agro_kind_for_supplier(s.name) is not null
       and agro_item_name(l.description) is not null
     order by agro_kind_for_supplier(s.name), lower(agro_item_name(l.description)), d.doc_date desc
  ) x
 order by x.name;

-- Their prices from the latest invoice each is on.
update agro_products p
   set price = x.price, price_date = x.doc_date, price_source = x.source
  from (
    select distinct on (p2.id) p2.id, agro_line_price(s.name, agro_item_name(l.description), p2.unit, l.quantity, l.excl_amount) as price, d.doc_date,
           s.name || ' invoice' || coalesce(' ' || d.reference, '') as source
      from agro_products p2
      join suppliers s on agro_kind_for_supplier(s.name) = p2.kind
      join supplier_docs d on d.supplier_id = s.id and d.kind = 'invoice'
      join supplier_doc_lines l on l.doc_id = d.id and agro_named(p2, agro_item_name(l.description))
     where agro_line_price(s.name, agro_item_name(l.description), p2.unit, l.quantity, l.excl_amount) is not null
     order by p2.id, d.doc_date desc, l.line_no
  ) x
 where p.id = x.id and not p.price_manual;

-- Kalkor's Phokeng gypsum: its analysis (NviroTek certificate WO 192427:246298,
-- sample Dec 2025): Ca 21.63 %, S 16.99 %, Cu 19.70 mg/kg (0.00197 %); Zn
-- below the lab's limit (<6.25 mg/kg), so not counted. Inorganic. Only where
-- no analysis was filled in yet.
create or replace function agro_gypsum_analysis()
returns void language sql security definer set search_path = public as $$
  update agro_products
     set elements = '{"Ca": 21.63, "S": 16.99, "Cu": 0.00197}'::jsonb,
         organic = coalesce(organic, false)
   where supplier ilike '%kalkor%' and (name ilike '%gyps%' or name ilike '%gips%')
     and (elements is null or elements = '{}'::jsonb);
$$;
select agro_gypsum_analysis();

-- The same product in another pack size ("GATSKOP 1L", "GATSKOP 20L") gets the
-- analysis (N, P, K, the elements, organic or not) already entered on one of
-- them: when it first comes in, and when the analysis is entered later.
-- A product's own analysis is never changed by this.

-- The name without its pack size: "ALLBUFF-484SL-20L-ZA" -> "allbuff 484sl za".
create or replace function agro_base_name(p_name text)
returns text language sql immutable as $$
  select btrim(regexp_replace(lower(regexp_replace(coalesce(p_name, ''), '\d+(?:[.,]\d+)?\s*(ML|LTR|LT|L|KG|G)(?![A-Za-z])', ' ', 'gi')), '[^a-z0-9]+', ' ', 'g'))
$$;

create or replace function agro_has_analysis(p agro_products)
returns boolean language sql immutable as $$
  select coalesce(p.n_pct, 0) > 0 or coalesce(p.p_pct, 0) > 0 or coalesce(p.k_pct, 0) > 0
      or (p.elements is not null and p.elements <> '{}'::jsonb)
$$;

-- A new product without an analysis: take its other pack size's.
create or replace function agro_products_analysis_in()
returns trigger language plpgsql security definer set search_path = public
as $$
declare
  src agro_products;
begin
  if agro_has_analysis(new) then
    return new;
  end if;
  select * into src from agro_products p
   where p.kind = new.kind and p.id is distinct from new.id
     and agro_base_name(p.name) = agro_base_name(new.name) and agro_base_name(new.name) <> ''
     and agro_has_analysis(p)
   order by p.created_at
   limit 1;
  if found then
    new.n_pct := src.n_pct;
    new.p_pct := src.p_pct;
    new.k_pct := src.k_pct;
    new.elements := src.elements;
    new.organic := coalesce(new.organic, src.organic);
    new.nutrients := coalesce(new.nutrients, src.nutrients);
  end if;
  return new;
end
$$;

drop trigger if exists agro_products_analysis_in on agro_products;
create trigger agro_products_analysis_in
  before insert on agro_products
  for each row execute function agro_products_analysis_in();

-- An analysis entered on one pack size: onto its other sizes that have none.
create or replace function agro_products_analysis_out()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if pg_trigger_depth() > 1 or not agro_has_analysis(new) or agro_base_name(new.name) = '' then
    return null;
  end if;
  update agro_products p
     set n_pct = new.n_pct, p_pct = new.p_pct, k_pct = new.k_pct, elements = new.elements,
         organic = coalesce(p.organic, new.organic), nutrients = coalesce(p.nutrients, new.nutrients)
   where p.kind = new.kind and p.id <> new.id
     and agro_base_name(p.name) = agro_base_name(new.name)
     and not agro_has_analysis(p);
  return null;
end
$$;

drop trigger if exists agro_products_analysis_out on agro_products;
create trigger agro_products_analysis_out
  after insert or update of n_pct, p_pct, k_pct, elements on agro_products
  for each row execute function agro_products_analysis_out();

-- The products already in: the ones without an analysis get their other size's.
update agro_products p
   set n_pct = src.n_pct, p_pct = src.p_pct, k_pct = src.k_pct, elements = src.elements,
       organic = coalesce(p.organic, src.organic), nutrients = coalesce(p.nutrients, src.nutrients)
  from (select distinct on (kind, agro_base_name(name)) * from agro_products a
         where agro_has_analysis(a) and agro_base_name(a.name) <> ''
         order by kind, agro_base_name(name), created_at) src
 where p.kind = src.kind and p.id <> src.id and agro_base_name(p.name) = agro_base_name(src.name)
   and not agro_has_analysis(p);

-- Omnia's fertilizers: their default analysis (elemental %), from the
-- "Fertiliser summary" sheet (Greensulf confirmed; the others typical or
-- provisional until checked against the labels). Maxi-Phos (36) is unknown,
-- so left empty. A blend named by its grade, "1:0:1(36)" or
-- "2:3:4(30)+0,50%Zn", gets N:P:K in that ratio adding up to the total in
-- brackets, plus the Zn named. Only where no analysis was filled in yet; one
-- typed in Production > Stock > Fertilizers is never changed.
create or replace function agro_omnia_grade(p_name text)
returns jsonb language plpgsql immutable as $$
declare
  n text := lower(coalesce(p_name, ''));
  m text[];
  r1 numeric; r2 numeric; r3 numeric; tot numeric;
  zn text[];
  el jsonb := '{}'::jsonb;
begin
  m := regexp_match(n, '(\d+(?:[.,]\d+)?)\s*:\s*(\d+(?:[.,]\d+)?)\s*:\s*(\d+(?:[.,]\d+)?)\s*\(\s*(\d+(?:[.,]\d+)?)\s*\)');
  if m is not null then
    r1 := replace(m[1], ',', '.')::numeric; r2 := replace(m[2], ',', '.')::numeric;
    r3 := replace(m[3], ',', '.')::numeric; tot := replace(m[4], ',', '.')::numeric;
    if r1 + r2 + r3 = 0 then return null; end if;
    zn := regexp_match(n, '\+\s*(\d+(?:[.,]\d+)?)\s*%\s*zn');
    if zn is not null then
      el := jsonb_build_object('Zn', replace(zn[1], ',', '.')::numeric);
    end if;
    return jsonb_build_object('n', round(tot * r1 / (r1 + r2 + r3), 2), 'p', round(tot * r2 / (r1 + r2 + r3), 2),
                              'k', round(tot * r3 / (r1 + r2 + r3), 2), 'el', el);
  end if;
  return case
    when n ~ 'greensulf'                                  then '{"n": 26, "p": 0, "k": 0, "el": {"Ca": 5, "S": 4}}'
    when n ~ '(ammonium sulphate|amso4)'                  then '{"n": 21, "p": 0, "k": 0, "el": {"S": 24}}'
    when n ~ '^\s*map\s*\(\s*39\s*\)'                     then '{"n": 12, "p": 27, "k": 0, "el": {}}'
    when n ~ '(mg|magnesium) sulphate'                    then '{"n": 0, "p": 0, "k": 0, "el": {"Mg": 10, "S": 13}}'
    when n ~ '(mg|magnesium) nitrate'                     then '{"n": 11, "p": 0, "k": 0, "el": {"Mg": 9.5}}'
    when n ~ 'omni\s*-?\s*k\M'                            then '{"n": 13.7, "p": 0, "k": 38, "el": {}}'
    when n ~ 'omni\s*-?\s*cal'                            then '{"n": 15.5, "p": 0, "k": 0, "el": {"Ca": 19.6}}'
    when n ~ 'potassium sulphate'                         then '{"n": 0, "p": 0, "k": 44, "el": {"S": 18}}'
  end;
end
$$;

create or replace function agro_omnia_analysis()
returns void language sql security definer set search_path = public as $$
  update agro_products p
     set n_pct = (g->>'n')::numeric, p_pct = (g->>'p')::numeric, k_pct = (g->>'k')::numeric,
         elements = case when g->'el' = '{}'::jsonb then null else g->'el' end
    from (select id, agro_omnia_grade(name) as g from agro_products
           where kind = 'fertilizer' and supplier ilike '%omnia%') x
   where p.id = x.id and x.g is not null and not agro_has_analysis(p);
$$;
select agro_omnia_analysis();

-- An Omnia "Interest" line taken in as a product before: switched off.
update agro_products set active = false
 where supplier is not null and active and name ~* '\m(interest|rente)\M';

select 'invoice items ready' as done,
       (select count(*) from agro_products where kind = 'fertilizer') as fertilizers,
       (select count(*) from agro_products where kind = 'chemical') as chemicals,
       (select count(*) from agro_products where price is not null) as with_a_price,
       (select count(*) from agro_products where supplier ilike '%kalkor%' and elements ? 'Ca') as gypsum_with_analysis,
       (select count(*) from agro_products a where a.supplier ilike '%omnia%' and agro_has_analysis(a)) as omnia_with_analysis,
       (select count(*) from agro_products a where a.supplier ilike '%omnia%' and a.active and not agro_has_analysis(a)) as omnia_without,
       (select string_agg(distinct s.name, ', ') from suppliers s where agro_kind_for_supplier(s.name) is not null) as from_suppliers;
