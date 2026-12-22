-- Production: each chemical's manufacturer (e.g. Syngenta, Villa, Adama),
-- shown on the approved chemicals list. Safe to run again.
alter table agro_products add column if not exists manufacturer text;

select 'manufacturer ready' as done,
       (select count(*) from agro_products where kind = 'chemical' and active) as chemicals,
       (select count(*) from agro_products where kind = 'chemical' and active and coalesce(manufacturer, '') <> '') as with_a_manufacturer;
