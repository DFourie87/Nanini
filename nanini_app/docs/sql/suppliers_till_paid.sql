-- Till slips: how each was paid, as printed on the slip (VKB's
-- "BETALINGSMETODE : KAART", "BEDRAG BETAALBAAR: 4065.70"). The office PC
-- fills them in (fetch_supplier_docs.py); the hub sends a card-paid slip to
-- Xero from ABSA. Run once in the Supabase SQL editor after
-- suppliers_purchases.sql; safe to re-run.

-- 'card', 'cash', or 'unknown' (read, not printed: the first slips of
-- several rung up together).
alter table public.supplier_docs add column if not exists paid_by text;
-- What the till charged: the slip's total rounded, or (on the last of
-- several rung up together) all of theirs.
alter table public.supplier_docs add column if not exists paid_amount numeric;

notify pgrst, 'reload schema';

select count(*) filter (where cash_sale) as till_slips,
       count(*) filter (where cash_sale and paid_by is null) as payment_not_read_yet
  from public.supplier_docs;
