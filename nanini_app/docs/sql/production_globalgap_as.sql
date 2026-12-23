-- Production: a chemical sprayed in place of one on the buyer's guide, with
-- the same active ingredient (e.g. Villa Prime for Syngenta Sorba): the
-- GLOBAL GAP spray report shows the guide's one; the actual spray report
-- shows what was sprayed. Set in Production > Stock > Chemicals.
-- Safe to run again.
alter table agro_products add column if not exists globalgap_as uuid references agro_products(id) on delete set null;
notify pgrst, 'reload schema';
