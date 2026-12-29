-- Daily-plan task attachment participates in the same parent-first reservation
-- protocol as task edits, plan activation and trip start.
-- Lock driver -> vehicle -> plan -> task rows in canonical task UUID order.

DO $migration$
DECLARE
  v_definition text;
  v_old_declaration text := '  v_task_id uuid;';
  v_new_declaration text := '  v_task_id uuid;' || E'\n' ||
    '  v_candidate_driver_id uuid;' || E'\n' ||
    '  v_candidate_vehicle_id uuid;';
  v_old_plan_lock text := $old$  select p.* into v_plan from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id for update;
  if not found or v_plan.status<>'planned' then raise exception 'Tasks can only be added to a planned daily route'; end if;$old$;
  v_new_plan_lock text := $new$  -- Snapshot the plan assignment without locking the plan row.
  select p.driver_id,p.vehicle_id
    into v_candidate_driver_id,v_candidate_vehicle_id
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;
  if not found then
    raise exception 'Daily route was not found in this fleet';
  end if;

  -- Reservation writers and deactivation guards serialize on the driver first.
  perform 1 from public.drivers d
  where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found then
    raise exception 'Daily route driver was not found in this fleet';
  end if;

  perform 1 from public.vehicles v
  where v.id=v_candidate_vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found then
    raise exception 'Daily route vehicle was not found in this fleet';
  end if;

  -- Re-read and lock the plan after parent locks; reject stale assignment snapshots.
  select p.* into v_plan
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  if not found or v_plan.status<>'planned' then
    raise exception 'Tasks can only be added to a planned daily route';
  end if;
  if v_plan.driver_id is distinct from v_candidate_driver_id
     or v_plan.vehicle_id is distinct from v_candidate_vehicle_id then
    raise exception 'Daily route assignment changed concurrently; reload and retry'
      using errcode='40001';
  end if;$new$;
  v_old_loop text := $old$  foreach v_task_id in array p_task_ids loop$old$;
  v_new_loop text := $new$  for v_task_id in
    select input.task_id
    from unnest(p_task_ids) as input(task_id)
    order by input.task_id
  loop$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.attach_daily_work_plan_tasks(uuid,uuid,uuid[])'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_declaration IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_declaration,''))<>length(v_old_declaration)
     OR position(v_old_plan_lock IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_plan_lock,''))<>length(v_old_plan_lock)
     OR position(v_old_loop IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_loop,''))<>length(v_old_loop) THEN
    RAISE EXCEPTION 'Expected daily-plan task attachment lock blocks were not found exactly once; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_declaration,v_new_declaration);
  v_definition := replace(v_definition,v_old_plan_lock,v_new_plan_lock);
  v_definition := replace(v_definition,v_old_loop,v_new_loop);
  EXECUTE v_definition;
END;
$migration$;
