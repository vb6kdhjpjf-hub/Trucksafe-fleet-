-- Normalize daily-plan parent locks to driver -> vehicle -> plan.
-- This matches finish_trip and prevents manager load writes / plan activation
-- from holding the plan while waiting for the vehicle row.
--
-- Patch exact known function fragments and fail closed if the deployed
-- definitions have drifted. No hosted database is changed by this file.

DO $activate$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef('public.activate_daily_work_plan(uuid,uuid)'::regprocedure) INTO v_def;
  IF v_def IS NULL THEN RAISE EXCEPTION 'activate_daily_work_plan not found'; END IF;

  v_old := $old$  v_assigned_driver_id uuid;
begin$old$;
  v_new := $new$  v_assigned_driver_id uuid;
  v_candidate_vehicle_id uuid;
begin$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Activation declaration anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  select p.driver_id into v_assigned_driver_id from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;$old$;
  v_new := $new$  select p.driver_id,p.vehicle_id
    into v_assigned_driver_id,v_candidate_vehicle_id
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Activation assignment snapshot anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  if not found then raise exception 'Assigned driver is unavailable'; end if;

  select p.* into v_plan from public.daily_work_plans p$old$;
  v_new := $new$  if not found then raise exception 'Assigned driver is unavailable'; end if;

  select v.* into v_vehicle from public.vehicles v
  where v.id=v_candidate_vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'Assigned vehicle is unavailable'; end if;

  select p.* into v_plan from public.daily_work_plans p$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Activation vehicle lock insertion anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  if not found or v_plan.status <> 'planned'
     or v_plan.driver_id is distinct from v_assigned_driver_id then
    raise exception 'Daily work plan is not available for activation or its assignment changed';
  end if;
  select v.* into v_vehicle from public.vehicles v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id for update;
  if not found or v_vehicle.status not in ('available','assigned')$old$;
  v_new := $new$  if not found or v_plan.status <> 'planned'
     or v_plan.driver_id is distinct from v_assigned_driver_id
     or v_plan.vehicle_id is distinct from v_candidate_vehicle_id then
    raise exception 'Daily work plan is not available for activation or its assignment changed';
  end if;
  if v_vehicle.status not in ('available','assigned')$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Activation post-plan vehicle lock anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;
END;
$activate$;

DO $start_trip$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef('public.start_daily_work_plan_trip(uuid,uuid,jsonb)'::regprocedure) INTO v_def;
  IF v_def IS NULL THEN RAISE EXCEPTION 'start_daily_work_plan_trip not found'; END IF;

  v_old := $old$  -- Match daily-plan activation lock order: driver -> plan -> vehicle.$old$;
  v_new := $new$  -- Match the canonical parent lock order: driver -> vehicle -> plan.$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Trip-start lock comment anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  if not found or v_driver.status<>'active' then
    raise exception 'הנהג אינו פעיל או שאינו שייך לצי';
  end if;$old$;
  v_new := $new$  if not found or v_driver.status<>'active' then
    raise exception 'הנהג אינו פעיל או שאינו שייך לצי';
  end if;
  perform 1 from public.vehicles v
  where v.id=v_candidate_vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'הרכב אינו זמין או אינו שייך לצי'; end if;$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Trip-start vehicle lock insertion anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  select v.* into v_vehicle from public.vehicles v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found or v_vehicle.status not in ('available','assigned') then$old$;
  v_new := $new$  select v.* into v_vehicle from public.vehicles v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id;
  if not found or v_vehicle.status not in ('available','assigned') then$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Trip-start post-plan vehicle lock anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;
END;
$start_trip$;

DO $load_operation$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)'::regprocedure
  ) INTO v_def;
  IF v_def IS NULL THEN RAISE EXCEPTION 'record_daily_load_operation not found'; END IF;

  v_old := $old$  v_assigned_driver_id uuid;
begin$old$;
  v_new := $new$  v_assigned_driver_id uuid;
  v_candidate_vehicle_id uuid;
begin$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Load declaration anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  select p.driver_id into v_assigned_driver_id
  from public.daily_work_plans as p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;$old$;
  v_new := $new$  select p.driver_id,p.vehicle_id
    into v_assigned_driver_id,v_candidate_vehicle_id
  from public.daily_work_plans as p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Load assignment snapshot anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  if not v_is_manager then
    perform 1 from public.drivers d
    where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for update;
    if not found then raise exception 'Only the active assigned driver or an authorized fleet manager may record this stop'; end if;
  end if;

  select * into v_plan$old$;
  v_new := $new$  perform 1 from public.drivers d
  where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
    and (v_is_manager or (d.user_id=v_actor and d.status='active'))
  for update;
  if not found then raise exception 'Only the active assigned driver or an authorized fleet manager may record this stop'; end if;

  perform 1 from public.vehicles v
  where v.id=v_candidate_vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'Daily work plan vehicle not found in this fleet'; end if;

  select * into v_plan$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Load parent-lock insertion anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  if not found or v_plan.driver_id is distinct from v_assigned_driver_id then
    raise exception 'Daily work plan assignment changed; retry the operation';
  end if;
  if not v_is_manager and not private.is_active_assigned_fleet_driver(p_fleet_id,v_plan.driver_id) then$old$;
  v_new := $new$  if not found or v_plan.driver_id is distinct from v_assigned_driver_id
     or v_plan.vehicle_id is distinct from v_candidate_vehicle_id then
    raise exception 'Daily work plan assignment changed; retry the operation';
  end if;
  if not v_is_manager and not private.is_active_assigned_fleet_driver(p_fleet_id,v_plan.driver_id) then$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Load assignment revalidation anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  v_old := $old$  select * into v_vehicle from public.vehicles as v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id
  for update;$old$;
  v_new := $new$  select * into v_vehicle from public.vehicles as v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id;$new$;
  IF position(v_old IN v_def)=0
     OR length(v_def) - length(replace(v_def,v_old,'')) <> length(v_old) THEN
    RAISE EXCEPTION 'Load post-plan vehicle lock anchor missing';
  END IF;
  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;
END;
$load_operation$;
