-- Production: a fertilizer report per field / block and crop, from planting
-- to the last harvest. When the last harvest date is entered a copy (PDF) is
-- kept with the spray reports, as kind 'fertilizer'.
-- Run once in the Supabase SQL editor. Safe to run again.
alter table agro_spray_reports drop constraint if exists agro_spray_reports_kind_check;
alter table agro_spray_reports add constraint agro_spray_reports_kind_check check (kind in ('actual', 'globalgap', 'fertilizer'));

notify pgrst, 'reload schema';

select 'fertilizer reports ready' as done;
