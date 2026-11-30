-- Buffalo: animals whose photo was cleared by saving their details (Herd >
-- Change) get it back. The photos themselves were never deleted: each
-- animal's photos are replayed oldest first with the app's rule -- a newer
-- photo takes over when its short side is 600 px or more, or it's at least
-- 80% the size of the one before. Only animals without a photo that still
-- have photos. Safe to re-run.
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

select (select count(*) from game_animals where photo is not null) as animals_with_photo,
       (select count(*) from game_animals g where g.photo is null
          and exists (select 1 from game_photos x where x.species = g.species and x.tag = g.tag)) as still_without;
