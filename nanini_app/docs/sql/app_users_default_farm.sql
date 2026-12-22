-- Each user's own farm: the farm the hub's apps open on (Employees, Tuck
-- shop, Production, Hunting) -- the others are a click away. A farm key:
-- 'limpopodraai', 'haaskraal' or 'doornbult'; empty: the first farm, as before.
-- Run once in the Supabase SQL editor after lockdown_1_accounts.sql; safe to
-- run again. Set who opens on which farm with an update after it (sent
-- separately, not kept in the repository).

alter table app_users add column if not exists default_farm text;

-- The logged-in user's own profile, now with the farm.
drop function if exists my_app_user();
create or replace function my_app_user()
returns table (id uuid, username text, display_name text, role text, modules text[], default_farm text)
language sql stable security definer set search_path = public
as $$
  select u.id, u.username, u.display_name, u.role, u.modules, u.default_farm
  from app_users u where u.auth_id = auth.uid() and u.active;
$$;
revoke all on function my_app_user() from public, anon;
grant execute on function my_app_user() to authenticated;

notify pgrst, 'reload schema';

select 'default farm ready' as done,
       (select count(*) from app_users where active) as users,
       (select count(*) from app_users where active and default_farm is not null) as with_a_farm;
