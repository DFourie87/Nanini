-- Peppadew picking paid per kg (Doornbult, any farm that picks):
--   picker_tags  who has which tag (the number written on it), from the
--                phone's Hours > PICKERS: ADD NEW PICKER + TAG, GIVE TAG TO
--                EMPLOYEE, REPLACE A LOST TAG, RETURN TAG. A tag is theirs
--                from given_on to ended_on; not returned by 31 May (the
--                season's end): freed then, the deposit kept.
--   kg_rates     the rate per kg from a date (the same for all pickers).
--   kg_entries   + the scale sheet's tag, chip, block and file (Employees >
--                Pickers on the hub: upload the scale's weight_report).
--   Tag deposit  R100 off the next pay when a tag is given (pay_extras, a
--                deduction); back on the next pay when returned; a lost
--                tag's is kept, and the new tag's R100 taken.
--   ATM pay      rounded up to the next R20 (no R10 notes in the ATM); the
--                extra comes off the next pay (payslips.atm_rounding).
-- Run once in the Supabase SQL editor. Safe to run again.

-- The last day of the picking season a day falls in: 31 May (from June,
-- next year's).
create or replace function _picker_season_end(d date) returns date
language sql immutable
as $$
  select make_date(extract(year from d)::int + case when extract(month from d) > 5 then 1 else 0 end, 5, 31)
$$;

create table if not exists picker_tags (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid not null,
  tag_no text not null,
  employee_id uuid not null references employees(id) on delete cascade,
  given_on date not null default current_date,
  ended_on date,
  end_reason text check (end_reason in ('returned', 'lost', 'season')),
  created_at timestamptz not null default now()
);
create index if not exists picker_tags_farm on picker_tags (farm_id, tag_no);

alter table picker_tags enable row level security;
drop policy if exists "Nanini users" on picker_tags;
create policy "Nanini users" on picker_tags for all to authenticated
  using (public.is_app_user()) with check (public.is_app_user());

create table if not exists kg_rates (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid not null,
  from_date date not null,
  rate_per_kg numeric not null check (rate_per_kg > 0),
  created_at timestamptz not null default now(),
  unique (farm_id, from_date)
);
alter table kg_rates enable row level security;
drop policy if exists "Nanini users" on kg_rates;
create policy "Nanini users" on kg_rates for all to authenticated
  using (public.is_app_user()) with check (public.is_app_user());

alter table kg_entries add column if not exists tag_no text;
alter table kg_entries add column if not exists chip text;
alter table kg_entries add column if not exists block text;
alter table kg_entries add column if not exists scale_file text;
alter table kg_entries add column if not exists crates integer;

-- ATM pay rounded up: the extra paid (taken off the next pay), and what
-- came off this pay from the last one.
alter table payslips add column if not exists atm_rounding numeric not null default 0;
alter table payslips add column if not exists atm_carry numeric not null default 0;
-- Kg picked: days, and a line per rate (a new rate from a date in the period).
alter table payslips add column if not exists kg_days integer not null default 0;
alter table payslips add column if not exists kg_lines jsonb not null default '[]'::jsonb;

alter table pay_extras add column if not exists is_deduction boolean not null default false;

do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'picker_tags') then
    alter publication supabase_realtime add table picker_tags;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'kg_rates') then
    alter publication supabase_realtime add table kg_rates;
  end if;
end $$;

-- Tags not returned by the season's end: freed then (the deposit kept).
create or replace function _picker_tags_close_season() returns void
language sql security definer set search_path = public
as $$
  update picker_tags set ended_on = _picker_season_end(given_on), end_reason = 'season'
   where ended_on is null and current_date > _picker_season_end(given_on)
$$;
revoke all on function _picker_tags_close_season() from public, anon, authenticated;

-- A tag given: theirs from p_on, R100 deposit off the next pay. Refused
-- when the tag is someone else's (or theirs) already.
create or replace function _picker_give_tag(p_farm uuid, p_emp uuid, p_tag text, p_on date) returns void
language plpgsql security definer set search_path = public
as $$
begin
  if exists (select 1 from picker_tags t where t.farm_id = p_farm and t.tag_no = p_tag and t.ended_on is null) then
    raise exception 'tag % is already given out', p_tag;
  end if;
  insert into picker_tags (farm_id, tag_no, employee_id, given_on) values (p_farm, p_tag, p_emp, p_on);
  insert into pay_extras (employee_id, farm_id, entry_date, description, amount, is_deduction)
  values (p_emp, p_farm, p_on, 'Tag deposit (tag ' || p_tag || ')', 100, true);
end;
$$;
revoke all on function _picker_give_tag(uuid, uuid, text, date) from public, anon, authenticated;

-- From the phone (module 'pickers'), on a phone with the Hours task:
--   add:     a new employee (full_name, id_or_passport, phone_number; paid
--            by ATM) and their tag. Someone already in the list with that
--            ID/passport gets the tag (back in the list if they had left).
--   give:    employee_id gets tag_no.
--   replace: employee_id's tag old_tag_no lost (deposit kept) -- new_tag_no
--            from today, its R100 taken.
--   return:  employee_id's tag_no back: R100 back on the next pay.
-- Anything refused (a tag already out ...) waits in the hub's Captured list.
create or replace function _capture_apply_pickers(p_id uuid) returns boolean
language plpgsql security definer set search_path = public
as $$
declare
  v_entry capture_entries%rowtype;
  v_p jsonb;
  v_farm uuid;
  v_emp uuid;
  v_on date;
  v_tag text;
  v_id_no text;
  v_words text[];
  v_ended integer;
begin
  select * into v_entry from capture_entries where id = p_id and module = 'pickers' and status = 'pending' for update;
  if not found or not exists (select 1 from capture_devices d where d.id = v_entry.device_id and 'hours' = any (d.modules)) then
    return false;
  end if;
  v_p := v_entry.payload;
  begin
    perform _picker_tags_close_season();
    v_farm := (v_p ->> 'farm_id')::uuid;
    v_on := coalesce((v_p ->> 'on')::date, current_date);
    case v_p ->> 'action'
      when 'add' then
        v_tag := nullif(btrim(v_p ->> 'tag_no'), '');
        v_id_no := nullif(upper(replace(coalesce(v_p ->> 'id_or_passport', ''), ' ', '')), '');
        if v_tag is null or v_id_no is null or nullif(btrim(v_p ->> 'phone_number'), '') is null then
          return false;
        end if;
        select e.id into v_emp from employees e where upper(replace(coalesce(e.id_or_passport, ''), ' ', '')) = v_id_no limit 1;
        if v_emp is null then
          v_words := regexp_split_to_array(btrim(regexp_replace(v_p ->> 'full_name', '\s+', ' ', 'g')), ' ');
          insert into employees (first_name, last_name, surname, full_names, id_or_passport, farm_id, payment_method, phone_number)
          values (v_words[1], '',
                  case when array_length(v_words, 1) > 1 then v_words[array_length(v_words, 1)] end,
                  case when array_length(v_words, 1) > 1 then array_to_string(v_words[1:array_length(v_words, 1) - 1], ' ') else v_words[1] end,
                  v_id_no, v_farm, 'atm', btrim(v_p ->> 'phone_number'))
          returning id into v_emp;
        else
          update employees set left_on = null where id = v_emp and left_on is not null;
        end if;
        perform _picker_give_tag(v_farm, v_emp, v_tag, v_on);
      when 'give' then
        v_emp := (v_p ->> 'employee_id')::uuid;
        v_tag := nullif(btrim(v_p ->> 'tag_no'), '');
        if v_tag is null or not exists (select 1 from employees e where e.id = v_emp) then
          return false;
        end if;
        perform _picker_give_tag(v_farm, v_emp, v_tag, v_on);
      when 'replace' then
        v_emp := (v_p ->> 'employee_id')::uuid;
        v_tag := nullif(btrim(v_p ->> 'new_tag_no'), '');
        update picker_tags set ended_on = v_on - 1, end_reason = 'lost'
         where farm_id = v_farm and employee_id = v_emp and tag_no = btrim(v_p ->> 'old_tag_no') and ended_on is null;
        get diagnostics v_ended = row_count;
        if v_ended = 0 or v_tag is null then
          raise exception 'no such tag to replace';
        end if;
        perform _picker_give_tag(v_farm, v_emp, v_tag, v_on);
      when 'return' then
        v_emp := (v_p ->> 'employee_id')::uuid;
        v_tag := btrim(v_p ->> 'tag_no');
        update picker_tags set ended_on = v_on, end_reason = 'returned'
         where farm_id = v_farm and employee_id = v_emp and tag_no = v_tag and ended_on is null;
        get diagnostics v_ended = row_count;
        if v_ended = 0 then
          raise exception 'no such tag to return';
        end if;
        insert into pay_extras (employee_id, farm_id, entry_date, description, amount, is_deduction)
        values (v_emp, v_farm, v_on, 'Tag deposit back (tag ' || v_tag || ')', 100, false);
      else
        return false;
    end case;
  exception when others then
    return false;
  end;
  update capture_entries set status = 'approved', reviewed_at = now(), reviewed_by = 'Automatic (pickers, from the phone)' where id = p_id;
  return true;
end;
$$;
revoke all on function _capture_apply_pickers(uuid) from public, anon, authenticated;

-- The tags given out now, for the phone's PICKERS list.
create or replace function capture_picker_tags(p_device_id uuid)
returns json
language plpgsql stable security definer set search_path = public
as $$
begin
  if not _capture_device_ok(p_device_id) then
    raise exception 'This phone is not approved';
  end if;
  if not exists (select 1 from capture_devices where id = p_device_id and 'hours' = any (modules)) then
    return '[]'::json;
  end if;
  return (select coalesce(json_agg(json_build_object('farm_id', t.farm_id, 'tag_no', t.tag_no, 'employee_id', t.employee_id, 'given_on', t.given_on)
                                   order by t.tag_no), '[]'::json)
            from picker_tags t
           where t.ended_on is null and current_date <= _picker_season_end(t.given_on));
end;
$$;
grant execute on function capture_picker_tags(uuid) to anon, authenticated;

-- What the phones send: in, and straight on (as hours_calendar_employees.sql,
-- plus pickers).
create or replace function capture_submit(p_device_id uuid, p_entries jsonb)
returns integer
language plpgsql security definer set search_path = public
as $$
declare
  v_name text;
  v_count integer := 0;
  v_e jsonb;
  v_id uuid;
begin
  if not _capture_device_ok(p_device_id) then
    raise exception 'This phone is not approved';
  end if;
  select name into v_name from capture_devices where id = p_device_id;
  for v_e in select * from jsonb_array_elements(p_entries) loop
    v_id := null;
    insert into capture_entries (id, device_id, device_name, module, payload, summary, captured_at, status)
    values ((v_e ->> 'id')::uuid, p_device_id, v_name, v_e ->> 'module', v_e -> 'payload', left(v_e ->> 'summary', 300),
            (v_e ->> 'captured_at')::timestamptz, 'pending')
    on conflict (id) do nothing
    returning id into v_id;
    if v_id is not null then
      v_count := v_count + 1;
      case v_e ->> 'module'
        when 'hours' then perform _capture_apply_hours(v_id);
        when 'pay_check' then perform _capture_apply_paycheck_hours(v_id);
        when 'tuckshop' then perform _capture_apply_tuckshop(v_id);
        when 'timesheet' then perform _capture_apply_timesheet(v_id);
        when 'fridge_sheet' then perform _capture_apply_fridge(v_id);
        when 'work_groups' then perform _capture_apply_work_groups(v_id);
        when 'employee' then perform _capture_apply_employee_left(v_id);
        when 'pickers' then perform _capture_apply_pickers(v_id);
        else null;
      end case;
    end if;
  end loop;
  return v_count;
end;
$$;
grant execute on function capture_submit(uuid, jsonb) to anon, authenticated;

notify pgrst, 'reload schema';

select 'pickers and kg pay ready' as done,
       (select count(*) from picker_tags where ended_on is null) as tags_out,
       (select count(*) from kg_rates) as kg_rates;
