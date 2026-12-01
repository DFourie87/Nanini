-- Buffalo: every animal's reference gets its birth year -- T16 born 2016 is
-- T16-16 -- so calves of the same bull and cow (Lvs1O54) are told apart
-- (Lvs1O54-20, Lvs1O54-21). Only tag numbers (with a digit) whose birth year
-- is known; names (Tornado, Eben) and tags already ending in a year
-- (Kr65-19) stay. Its calves, photos, measurements, events and the mating
-- guide follow (game_tag_rename.sql's trigger). Safe to re-run.
do $$
declare
  r record;
begin
  if to_regprocedure('public.game_rename_tag(text,text,text)') is null then
    raise exception 'Run game_tag_rename.sql first';
  end if;
  drop table if exists _tag_year;
  create temp table _tag_year (species text, old_tag text, new_tag text, done boolean);
  insert into _tag_year
  select species, tag, tag || '-' || substr(substring(born from '^\d{4}'), 3, 2), false
    from game_animals
   where tag ~ '\d'
     and tag !~ '-\s*(\d{2}|\d{4})$'
     and born ~ '^\d{4}';
  for r in select * from _tag_year loop
    -- Never onto a reference another animal already has.
    if not exists (select 1 from game_animals where species = r.species and tag = r.new_tag) then
      update game_animals set tag = r.new_tag where species = r.species and tag = r.old_tag;
      update _tag_year set done = true where species = r.species and old_tag = r.old_tag;
    end if;
  end loop;
end $$;

select (select count(*) from _tag_year where done) as references_with_year,
       (select string_agg(old_tag || ' -> ' || new_tag, ', ' order by new_tag) from (select * from _tag_year where done order by new_tag limit 8) x) as examples,
       (select string_agg(old_tag || ' -> ' || new_tag, ', ') from _tag_year where not done) as not_changed_already_taken,
       (select count(*) from game_animals where tag ~ '\d' and tag !~ '-\s*(\d{2}|\d{4})$' and coalesce(born, '') !~ '^\d{4}') as tag_numbers_without_birth_year;
