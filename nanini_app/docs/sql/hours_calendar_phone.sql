-- Phones: Hours > HOURS CALENDAR -- a farm's pay period as a calendar, a box
-- per worker per day to type the hours in. For it the phone gets each
-- worker's last day on a payslip, each farm's last pay run, and the hours
-- in per worker, day and farm for the last weeks. What the phone sends goes
-- in as a checked timesheet page does (capture_direct.sql): each day's hours
-- at the farm are replaced, paid days and days at another farm left alone.
-- Also each worker's first day not paid yet, for REMOVE EMPLOYEE.
-- Members of Nanini 121 CC are never sent.
-- Run once in the Supabase SQL editor. Safe to run again.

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

select 'hours calendar for the phones ready' as done;
