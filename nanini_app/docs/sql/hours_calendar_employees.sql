-- Phones: Hours > HOURS CALENDAR -- ADD A WORKER (a new employee, with the
-- same details as Employees > List in the hub, in that list once the hours
-- are sent) and REMOVE EMPLOYEE (marked as left on the day chosen, only
-- once all their hours are paid). Also in capture_direct.sql and
-- hours_calendar_phone.sql.
-- Run once in the Supabase SQL editor. Safe to run again.

alter table employees add column if not exists income_tax_no text;
alter table employees add column if not exists left_on date;

create or replace function _capture_apply_timesheet(p_id uuid) returns boolean
language plpgsql security definer set search_path = public
as $$
declare
  v_entry capture_entries%rowtype;
  v_c jsonb;
  v_farm uuid;
  v_group text;
  v_line jsonb;
  v_emp uuid;
  v_date date;
  v_hours numeric;
  v_rate numeric;
  v_threshold numeric := 9;
  v_ot numeric := 1.5;
  v_new jsonb;
  v_map jsonb := '{}'::jsonb;
  v_new_id uuid;
  v_id_no text;
  v_group_id uuid;
  v_pay text;
begin
  select * into v_entry from capture_entries where id = p_id and module = 'timesheet' and status = 'pending' for update;
  if not found or v_entry.payload -> 'checked' is null then
    return false;
  end if;
  v_c := v_entry.payload -> 'checked';
  v_farm := nullif(v_c ->> 'farm_id', '')::uuid;
  v_group := nullif(v_c ->> 'group_name', '');
  select coalesce(daily_threshold, 9), coalesce(ot_multiplier, 1.5) into v_threshold, v_ot from hours_settings where id = 1;
  v_threshold := coalesce(v_threshold, 9);
  v_ot := coalesce(v_ot, 1.5);
  begin
    -- New workers written on the sheet (or added on the calendar): in the employee list first.
    select g.id into v_group_id from employee_groups g where g.id::text = nullif(v_c ->> 'group_id', '');
    for v_new in select * from jsonb_array_elements(coalesce(v_c -> 'new_workers', '[]'::jsonb)) loop
      v_id_no := nullif(upper(replace(coalesce(v_new ->> 'id_or_passport', ''), ' ', '')), '');
      v_new_id := null;
      if v_id_no is not null then
        select e.id into v_new_id from employees e where upper(replace(coalesce(e.id_or_passport, ''), ' ', '')) = v_id_no limit 1;
      end if;
      if v_new_id is null then
        v_pay := coalesce(nullif(v_new ->> 'payment_method', ''), 'cash');
        insert into employees (first_name, last_name, surname, full_names, id_or_passport, income_tax_no, farm_id, current_group_id,
                               payment_method, bank_name, bank_account_no, phone_number)
        values (btrim(v_new ->> 'name'), '', nullif(btrim(v_new ->> 'surname'), ''), nullif(btrim(v_new ->> 'full_names'), ''), v_id_no,
                nullif(replace(coalesce(v_new ->> 'income_tax_no', ''), ' ', ''), ''), v_farm,
                coalesce((select g.id from employee_groups g where g.id::text = nullif(v_new ->> 'group_id', '')), v_group_id), v_pay,
                case when v_pay = 'bank' then nullif(btrim(v_new ->> 'bank_name'), '') end,
                case when v_pay = 'bank' then nullif(btrim(v_new ->> 'bank_account_no'), '') end,
                case when v_pay = 'atm' then nullif(btrim(v_new ->> 'phone_number'), '') end)
        returning id into v_new_id;
      end if;
      v_map := v_map || jsonb_build_object(v_new ->> 'key', v_new_id::text);
    end loop;
    for v_line in select * from jsonb_array_elements(coalesce(v_c -> 'lines', '[]'::jsonb)) loop
      v_emp := coalesce(v_map ->> (v_line ->> 'employee_id'), v_line ->> 'employee_id')::uuid;
      v_date := (v_line ->> 'date')::date;
      v_hours := (v_line ->> 'hours')::numeric;
      select coalesce(e.rate_per_hour, 0) into v_rate from employees e where e.id = v_emp;
      if not found then
        raise exception 'worker % is no longer in the employee list', v_line ->> 'employee_name';
      end if;
      -- Paid days are never changed.
      continue when exists (select 1 from payslips p where p.employee_id = v_emp and p.period_end >= v_date);
      -- One farm a day: already clocked at another farm, left out.
      continue when coalesce((select sum(h.hours) from hours_entries h
                               where h.employee_id = v_emp and h.entry_date = v_date
                                 and h.farm_id is not null and h.farm_id is distinct from v_farm), 0) > 0.001;
      -- This farm's hours for that day are replaced by the sheet's.
      delete from hours_entries where employee_id = v_emp and entry_date = v_date and farm_id is not distinct from v_farm;
      if v_hours > 0 then
        insert into hours_entries (employee_id, entry_date, hours, rate, daily_threshold, ot_multiplier,
                                   normal_hours, ot_hours, gross, via, group_name, farm_id)
        values (v_emp, v_date, v_hours, v_rate, v_threshold, v_ot,
                least(v_hours, v_threshold), greatest(v_hours - v_threshold, 0), v_hours * v_rate,
                case when v_group is null then 'individual' else 'group' end, v_group, v_farm);
      end if;
    end loop;
  exception when others then
    -- Nothing of this page is kept; it stays pending.
    return false;
  end;
  update capture_entries set status = 'approved', reviewed_at = now(), reviewed_by = 'Automatic (timesheet checked on the phone)' where id = p_id;
  return true;
end;
$$;
revoke all on function _capture_apply_timesheet(uuid) from public, anon, authenticated;

-- A worker who left, from the phone's hours calendar (module 'employee',
-- action 'left': employee_id, employee_name, farm_id, left_on). Only when
-- all their hours are paid (none after their last payslip) and the phone
-- has the Hours task: then marked as left on that day, as in Employees >
-- List. Otherwise it waits in the hub's Captured list.
create or replace function _capture_apply_employee_left(p_id uuid) returns boolean
language plpgsql security definer set search_path = public
as $$
declare
  v_entry capture_entries%rowtype;
  v_emp uuid;
  v_left date;
begin
  select * into v_entry from capture_entries where id = p_id and module = 'employee' and status = 'pending' for update;
  if not found or v_entry.payload ->> 'action' is distinct from 'left' then
    return false;
  end if;
  begin
    v_emp := (v_entry.payload ->> 'employee_id')::uuid;
    v_left := (v_entry.payload ->> 'left_on')::date;
    if v_left is null or not exists (select 1 from capture_devices d where d.id = v_entry.device_id and 'hours' = any (d.modules)) then
      return false;
    end if;
    if not exists (select 1 from employees e where e.id = v_emp and not coalesce(e.is_member, false)) then
      return false;
    end if;
    -- Hours not paid yet (after their last payslip): pay them first.
    if exists (select 1 from hours_entries h
                where h.employee_id = v_emp and h.hours > 0
                  and h.entry_date > coalesce((select max(p.period_end) from payslips p where p.employee_id = v_emp), '1900-01-01'::date)) then
      return false;
    end if;
    update employees set left_on = v_left where id = v_emp;
  exception when others then
    return false;
  end;
  update capture_entries set status = 'approved', reviewed_at = now(), reviewed_by = 'Automatic (left, from the phone)' where id = p_id;
  return true;
end;
$$;
revoke all on function _capture_apply_employee_left(uuid) from public, anon, authenticated;

-- What the phones send: in, and straight on (as tuckshop_auto_approve.sql,
-- plus timesheets, fridge sheets and work groups).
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
        else null;
      end case;
    end if;
  end loop;
  return v_count;
end;
$$;
grant execute on function capture_submit(uuid, jsonb) to anon, authenticated;

create or replace function capture_hours_calendar(p_device_id uuid)
returns json
language plpgsql stable security definer set search_path = public
as $$
begin
  if not _capture_device_ok(p_device_id) then
    raise exception 'This phone is not approved';
  end if;
  if not exists (select 1 from capture_devices where id = p_device_id and 'hours' = any (modules)) then
    return json_build_object('paid', '[]'::json, 'farm_paid', '[]'::json, 'hours', '[]'::json, 'unpaid', '[]'::json);
  end if;
  return json_build_object(
    'paid', (select coalesce(json_agg(json_build_object('employee_id', x.employee_id, 'date', x.d)), '[]')
               from (select p.employee_id, max(p.period_end) as d
                       from payslips p join employees e on e.id = p.employee_id
                      where not coalesce(e.is_member, false)
                      group by p.employee_id) x),
    'farm_paid', (select coalesce(json_agg(json_build_object('farm_id', x.farm_id, 'date', x.d)), '[]')
                    from (select p.farm_id, max(p.period_end) as d
                            from payslips p join employees e on e.id = p.employee_id
                           where p.farm_id is not null and not coalesce(e.is_member, false)
                           group by p.farm_id) x),
    'hours', (select coalesce(json_agg(json_build_object('employee_id', x.employee_id, 'date', x.d, 'farm_id', x.farm_id, 'hours', x.h)), '[]')
                from (select h.employee_id, h.entry_date as d, coalesce(h.farm_id, e.farm_id) as farm_id, sum(h.hours) as h
                        from hours_entries h join employees e on e.id = h.employee_id
                       where h.entry_date between current_date - 75 and current_date + 60
                         and not coalesce(e.is_member, false)
                       group by h.employee_id, h.entry_date, coalesce(h.farm_id, e.farm_id)) x),
    -- Each worker's first day not paid yet (hours after their last payslip):
    -- REMOVE EMPLOYEE only once all is paid.
    'unpaid', (select coalesce(json_agg(json_build_object('employee_id', x.employee_id, 'from', x.d)), '[]')
                 from (select h.employee_id, min(h.entry_date) as d
                         from hours_entries h join employees e on e.id = h.employee_id
                        where h.hours > 0 and not coalesce(e.is_member, false)
                          and h.entry_date > coalesce((select max(p.period_end) from payslips p where p.employee_id = h.employee_id), '1900-01-01'::date)
                        group by h.employee_id) x)
  );
end;
$$;
grant execute on function capture_hours_calendar(uuid) to anon, authenticated;

notify pgrst, 'reload schema';

select 'add and remove employees on the phones ready' as done;
