-- Serialize daily-plan reservations and mutations on the assigned driver row.
-- Plan creation locks driver -> vehicle before inserting the plan. Activation,
-- load and stop-skip use an exclusive driver lock before mutating plan children.

DO $create_plan$
DECLARE
  v_definition text;
  v_old_driver text := $old$  select d.* into v_driver from public.drivers d
  where d.id=p_driver_id and d.fleet_id=p_fleet_id;
  if not found or v_driver.status <> 'active' then
    raise exception 'The assigned driver is not active in this fleet';
  end if;$old$;
  v_new_driver text := $new$  select d.* into v_driver from public.drivers d
  where d.id=p_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found or v_driver.status <> 'active' then
    raise exception 'The assigned driver is not active in this fleet';
  end if;
  if v_driver.license_expires_at is null
     or v_driver.license_expires_at < (now() at time zone 'Asia/Jerusalem')::date then
    raise exception 'The assigned driver licence is expired or missing';
  end if;$new$;
  v_old_vehicle text := $old$  select v.* into v_vehicle from public.vehicles v
  where v.id=p_vehicle_id and v.fleet_id=p_fleet_id;
  if not found or v_vehicle.status not in ('available','assigned') then
    raise exception 'The selected vehicle is not available in this fleet';
  end if;$old$;
  v_new_vehicle text := $new$  select v.* into v_vehicle from public.vehicles v
  where v.id=p_vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found or v_vehicle.is_demo is distinct from false
     or (v_vehicle.status is distinct from 'available' and v_vehicle.status is distinct from 'assigned') then
    raise exception 'The selected vehicle is not available in this fleet';
  end if;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'create_daily_work_plan not found';
  END IF;
  IF position(v_old_driver IN v_definition)>0 THEN
    IF length(v_definition)-length(replace(v_definition,v_old_driver,''))<>length(v_old_driver) THEN
      RAISE EXCEPTION 'Daily-plan driver lock anchor is ambiguous';
    END IF;
    v_definition := replace(v_definition,v_old_driver,v_new_driver);
  ELSIF position(v_new_driver IN v_definition)=0 THEN
    RAISE EXCEPTION 'Daily-plan driver lock is neither old nor already hardened';
  END IF;
  IF position(v_old_vehicle IN v_definition)>0 THEN
    IF length(v_definition)-length(replace(v_definition,v_old_vehicle,''))<>length(v_old_vehicle) THEN
      RAISE EXCEPTION 'Daily-plan vehicle lock anchor is ambiguous';
    END IF;
    v_definition := replace(v_definition,v_old_vehicle,v_new_vehicle);
  ELSIF position(v_new_vehicle IN v_definition)=0 THEN
    RAISE EXCEPTION 'Daily-plan vehicle lock is neither old nor already hardened';
  END IF;
  EXECUTE v_definition;
END;
$create_plan$;

DO $activate_plan$
DECLARE
  v_definition text;
  v_old_lock text := $old$  perform 1 from public.drivers d
  where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
  for share;$old$;
  v_new_lock text := $new$  perform 1 from public.drivers d
  where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
  for update;$new$;
  v_old_guard text := $old$  if not found or v_driver.status <> 'active' then
    raise exception 'Assigned driver is no longer active';
  end if;$old$;
  v_new_guard text := $new$  if not found or v_driver.status <> 'active' then
    raise exception 'Assigned driver is no longer active';
  end if;
  if v_driver.license_expires_at is null
     or v_driver.license_expires_at < (now() at time zone 'Asia/Jerusalem')::date then
    raise exception 'Assigned driver licence is expired or missing';
  end if;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.activate_daily_work_plan(uuid,uuid)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'activate_daily_work_plan not found';
  END IF;
  IF position(v_old_lock IN v_definition)>0 THEN
    IF length(v_definition)-length(replace(v_definition,v_old_lock,''))<>length(v_old_lock) THEN
      RAISE EXCEPTION 'Daily-plan activation driver lock anchor is ambiguous';
    END IF;
    v_definition := replace(v_definition,v_old_lock,v_new_lock);
  ELSIF position(v_new_lock IN v_definition)=0 THEN
    RAISE EXCEPTION 'Daily-plan activation driver lock is neither old nor already hardened';
  END IF;
  IF position(v_old_guard IN v_definition)>0 THEN
    IF length(v_definition)-length(replace(v_definition,v_old_guard,''))<>length(v_old_guard) THEN
      RAISE EXCEPTION 'Daily-plan activation licence guard anchor is ambiguous';
    END IF;
    v_definition := replace(v_definition,v_old_guard,v_new_guard);
  ELSIF position(v_new_guard IN v_definition)=0 THEN
    RAISE EXCEPTION 'Daily-plan activation licence guard is neither old nor already hardened';
  END IF;
  EXECUTE v_definition;
END;
$activate_plan$;

DO $load_operation$
DECLARE
  v_definition text;
  v_old_lock text := $old$    perform 1 from public.drivers d
    where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for share;$old$;
  v_new_lock text := $new$    perform 1 from public.drivers d
    where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for update;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'record_daily_load_operation not found';
  END IF;
  IF position(v_old_lock IN v_definition)>0 THEN
    IF length(v_definition)-length(replace(v_definition,v_old_lock,''))<>length(v_old_lock) THEN
      RAISE EXCEPTION 'Daily-load driver lock anchor is ambiguous';
    END IF;
    v_definition := replace(v_definition,v_old_lock,v_new_lock);
  ELSIF position(v_new_lock IN v_definition)=0 THEN
    RAISE EXCEPTION 'Daily-load driver lock is neither old nor already hardened';
  END IF;
  EXECUTE v_definition;
END;
$load_operation$;

DO $skip_stop$
DECLARE
  v_definition text;
  v_old_lock text := $old$    perform 1 from public.drivers d
    where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for share;$old$;
  v_new_lock text := $new$    perform 1 from public.drivers d
    where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for update;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.skip_daily_work_stop(uuid,uuid,uuid,text)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'skip_daily_work_stop not found';
  END IF;
  IF position(v_old_lock IN v_definition)>0 THEN
    IF length(v_definition)-length(replace(v_definition,v_old_lock,''))<>length(v_old_lock) THEN
      RAISE EXCEPTION 'Daily-stop driver lock anchor is ambiguous';
    END IF;
    v_definition := replace(v_definition,v_old_lock,v_new_lock);
  ELSIF position(v_new_lock IN v_definition)=0 THEN
    RAISE EXCEPTION 'Daily-stop driver lock is neither old nor already hardened';
  END IF;
  EXECUTE v_definition;
END;
$skip_stop$;
