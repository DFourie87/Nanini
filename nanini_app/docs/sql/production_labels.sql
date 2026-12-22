-- Production: each chemical's label (PDF, or a photo made into a PDF),
-- uploaded on the hub (Production > Stock > Chemicals > the chemical) and
-- opened by clicking the chemical in the chemical shed.
-- Run once in the Supabase SQL editor after production.sql; safe to run again.

alter table agro_products add column if not exists label_path text;
alter table agro_products add column if not exists label_name text;

insert into storage.buckets (id, name, public)
values ('agro-labels', 'agro-labels', false)
on conflict (id) do nothing;

-- Same rule as every other table: logged-in Nanini users only.
drop policy if exists "Nanini users read agro labels" on storage.objects;
create policy "Nanini users read agro labels" on storage.objects for select to authenticated
  using (bucket_id = 'agro-labels' and public.is_app_user());
drop policy if exists "Nanini users add agro labels" on storage.objects;
create policy "Nanini users add agro labels" on storage.objects for insert to authenticated
  with check (bucket_id = 'agro-labels' and public.is_app_user());
drop policy if exists "Nanini users remove agro labels" on storage.objects;
create policy "Nanini users remove agro labels" on storage.objects for delete to authenticated
  using (bucket_id = 'agro-labels' and public.is_app_user());

notify pgrst, 'reload schema';

select 'chemical labels ready' as done,
       (select count(*) from agro_products where kind = 'chemical' and active) as chemicals,
       (select count(*) from agro_products where kind = 'chemical' and label_path is not null) as with_a_label;
