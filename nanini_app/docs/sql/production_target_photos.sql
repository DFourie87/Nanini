-- Production > Stock > Chemical list > Recommendation: a photo of what each
-- pest, disease or weed does to a crop, next to the target, to help tell
-- them apart. Two kinds:
--   url:  a free photo on Wikimedia Commons (credit: who took it, licence)
--   path: our own photo, added on the hub (bucket agro-target-photos)
-- crop_key / target_key: the crop and target as the hub compares them
-- (lower case, letters only, singular); crop_key '' = any crop.
-- Run once in the Supabase SQL editor. Safe to run again.

create table if not exists agro_target_photos (
  id uuid primary key default gen_random_uuid(),
  crop_key text not null default '',
  target_key text not null,
  url text,
  path text,
  credit text,
  created_at timestamptz not null default now(),
  check (url is not null or path is not null)
);
create index if not exists agro_target_photos_target on agro_target_photos (target_key);

alter table agro_target_photos enable row level security;
drop policy if exists "Nanini users" on agro_target_photos;
create policy "Nanini users" on agro_target_photos for all to authenticated
  using (public.is_app_user()) with check (public.is_app_user());

do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'agro_target_photos') then
    alter publication supabase_realtime add table agro_target_photos;
  end if;
end $$;

insert into storage.buckets (id, name, public)
values ('agro-target-photos', 'agro-target-photos', false)
on conflict (id) do nothing;

drop policy if exists "Nanini users read target photos" on storage.objects;
create policy "Nanini users read target photos" on storage.objects for select to authenticated
  using (bucket_id = 'agro-target-photos' and public.is_app_user());
drop policy if exists "Nanini users add target photos" on storage.objects;
create policy "Nanini users add target photos" on storage.objects for insert to authenticated
  with check (bucket_id = 'agro-target-photos' and public.is_app_user());
drop policy if exists "Nanini users remove target photos" on storage.objects;
create policy "Nanini users remove target photos" on storage.objects for delete to authenticated
  using (bucket_id = 'agro-target-photos' and public.is_app_user());

notify pgrst, 'reload schema';

select 'target photos ready' as done,
       (select count(*) from agro_target_photos where url is not null) as free_photos,
       (select count(*) from agro_target_photos where path is not null) as own_photos;
