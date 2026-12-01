-- Buffalo: a tag changed on the herd register goes through the whole app --
-- other animals' sire, dam and "in calf to", its photos, measurements,
-- logged events and the mating guide. A trigger does it from now on, from
-- any version of the app. Then the tags already changed (138 -> T16,
-- 2T138 -> TT16) are carried through, and photos cleared by an earlier
-- version of the app are put back. Safe to re-run.

create or replace function public.game_rename_tag(sp text, old_tag text, new_tag text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if old_tag is null or new_tag is null or old_tag = new_tag then return; end if;
  update game_animals set sire = new_tag where species = sp and sire = old_tag;
  update game_animals set dam = new_tag where species = sp and dam = old_tag;
  update game_animals set in_calf_to = new_tag where species = sp and in_calf_to = old_tag;
  update game_photos set tag = new_tag where species = sp and tag = old_tag;
  if to_regclass('public.game_measurements') is not null then
    execute 'update game_measurements set tag = $2 where species = $3 and tag = $1' using old_tag, new_tag, sp;
  end if;
  if to_regclass('public.game_events') is not null then
    execute 'update game_events set tag_number = $2 where species = $3 and tag_number = $1' using old_tag, new_tag, sp;
    execute 'update game_events set sire_tag = $2 where species = $3 and sire_tag = $1' using old_tag, new_tag, sp;
    execute 'update game_events set dam_tag = $2 where species = $3 and dam_tag = $1' using old_tag, new_tag, sp;
  end if;
  -- The mating guide: one row per cow and bull (an existing row for the new tag wins).
  update game_matings m set cow_tag = new_tag where species = sp and cow_tag = old_tag
     and not exists (select 1 from game_matings x where x.species = sp and x.cow_tag = new_tag and x.bull_tag = m.bull_tag);
  update game_matings m set bull_tag = new_tag where species = sp and bull_tag = old_tag
     and not exists (select 1 from game_matings x where x.species = sp and x.bull_tag = new_tag and x.cow_tag = m.cow_tag);
  delete from game_matings where species = sp and (cow_tag = old_tag or bull_tag = old_tag);
end $$;

create or replace function public._game_animal_tag_changed() returns trigger language plpgsql as $$
begin
  perform public.game_rename_tag(new.species, old.tag, new.tag);
  return new;
end $$;

drop trigger if exists game_animal_tag_changed on game_animals;
create trigger game_animal_tag_changed after update of tag on game_animals
  for each row when (old.tag is distinct from new.tag) execute function public._game_animal_tag_changed();

-- The tags already changed: carried through now (only when the new tag is
-- on the register and the old one isn't any more).
do $$
declare r record;
begin
  for r in select * from (values ('Buffalo', '138', 'T16'), ('Buffalo', '2T138', 'TT16')) v(sp, old_tag, new_tag) loop
    if exists (select 1 from game_animals where species = r.sp and tag = r.new_tag)
       and not exists (select 1 from game_animals where species = r.sp and tag = r.old_tag) then
      perform public.game_rename_tag(r.sp, r.old_tag, r.new_tag);
    end if;
  end loop;
end $$;

-- Photos cleared by saving an animal's details in an earlier version of the
-- app: each animal's photos replayed oldest first with the app's rule (a
-- newer photo takes over when its short side is 600 px or more, or at least
-- 80% of the one before). Only animals without a photo that have photos.
do $$
declare
  a record;
  p record;
  cur_side int;
  cur_path text;
  side int;
begin
  for a in select g.id, g.species, g.tag from game_animals g
            where g.photo is null
              and exists (select 1 from game_photos x where x.species = g.species and x.tag = g.tag) loop
    cur_path := null;
    cur_side := null;
    for p in select path, width, height from game_photos
              where species = a.species and tag = a.tag order by added_at, path loop
      side := least(p.width, p.height);
      if cur_path is null or side is null or cur_side is null or side >= 600 or side >= 0.8 * cur_side then
        cur_path := p.path;
        cur_side := side;
      end if;
    end loop;
    update game_animals set photo = cur_path where id = a.id;
  end loop;
end $$;

select g.tag, g.photo is not null as has_photo,
       (select count(*) from game_photos p where p.species = g.species and p.tag = g.tag) as photos,
       (select count(*) from game_animals c where c.species = g.species and (c.sire = g.tag or c.dam = g.tag)) as calves,
       (select string_agg(distinct x.tag, ', ') from game_animals x where x.species = g.species and x.tag in ('138', '2T138')) as old_tag_still_on_register,
       (select count(*) from game_animals c where c.species = g.species and (c.sire in ('138', '2T138') or c.dam in ('138', '2T138'))) as still_pointing_to_old
  from game_animals g where g.species = 'Buffalo' and g.tag in ('T16', 'TT16') order by g.tag;
