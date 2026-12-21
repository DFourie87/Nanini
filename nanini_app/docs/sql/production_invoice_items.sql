-- Production: the fertilizers and chemicals to pick from (shed and
-- applications) come from the suppliers' invoices, and stay up to date:
--   Omnia                          -> fertilizers
--   Novon, Laeveld, AECI (Nulandis) -> chemicals
-- Every item on their invoices (supplier_doc_lines, read from the PDFs by
-- scripts/fetch_supplier_docs.py) becomes a product, once; a new item on a
-- later invoice is added as soon as its lines come in. Discount, transport
-- and delivery lines are left out. A product that isn't one (or isn't used
-- any more): switch off "Still used" in Production > Stock > Chemicals /
-- Fertilizers -- it is never added again.
-- Run once in the Supabase SQL editor after production.sql and
-- suppliers_purchases.sql; safe to run again.

-- Which supplier's invoices it came from.
alter table agro_products add column if not exists supplier text;

-- The kind of product a supplier's invoices hold, or null: not one of them.
create or replace function agro_kind_for_supplier(p_supplier text)
returns text language sql immutable as $$
  select case
    when p_supplier ilike '%omnia%' then 'fertilizer'
    when p_supplier ilike '%novon%' or p_supplier ilike '%laeveld%' or p_supplier ilike '%aeci%' or p_supplier ilike '%nulandis%' then 'chemical'
  end
$$;

-- The product name from an invoice line ("POTASSIUM SULPHATE GRAN 50KG
-- Factored Goods" -> "POTASSIUM SULPHATE GRAN 50KG"), or null: not a product
-- (discount, transport, delivery...).
create or replace function agro_item_name(p_description text)
returns text language plpgsql immutable as $$
declare
  n text := btrim(regexp_replace(coalesce(p_description, ''), '\s+', ' ', 'g'));
begin
  n := btrim(regexp_replace(n, '\s*Factored Goods\s*$', '', 'i'));
  if n !~ '[A-Za-z]{2}' then return null; end if;
  if n ~* '(discount|korting|transport|vervoer|delivery|aflewering|freight|rounding|surcharge|handling)' then return null; end if;
  return n;
end
$$;

-- Litres or kg: fertilizers by the kg; a chemical by the kg when its name
-- says so ("KICKBACK 700 WP 5KG"), else litres.
create or replace function agro_item_unit(p_kind text, p_name text)
returns text language sql immutable as $$
  select case when p_kind = 'fertilizer' or p_name ~* '\d\s*(kg|g)\M' then 'kg' else 'L' end
$$;

-- Adds the line's item when it isn't a product yet (same name, any case).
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
  insert into agro_products (kind, name, unit, supplier)
  select v_kind, v_name, agro_item_unit(v_kind, v_name), v_supplier
   where not exists (select 1 from agro_products p where p.kind = v_kind and lower(p.name) = lower(v_name));
  return new;
end
$$;

drop trigger if exists agro_products_from_invoice_line on supplier_doc_lines;
create trigger agro_products_from_invoice_line
  after insert or update of description on supplier_doc_lines
  for each row execute function agro_products_from_invoice_line();

-- The items on the invoices already in.
insert into agro_products (kind, name, unit, supplier)
select x.kind, x.name, agro_item_unit(x.kind, x.name), x.supplier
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
 where not exists (select 1 from agro_products p where p.kind = x.kind and lower(p.name) = lower(x.name));

select 'invoice items ready' as done,
       (select count(*) from agro_products where kind = 'fertilizer') as fertilizers,
       (select count(*) from agro_products where kind = 'chemical') as chemicals,
       (select string_agg(distinct s.name, ', ') from suppliers s where agro_kind_for_supplier(s.name) is not null) as from_suppliers;
