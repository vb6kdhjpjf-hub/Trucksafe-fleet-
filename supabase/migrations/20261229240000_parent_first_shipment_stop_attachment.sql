-- Parent-first lock order for attaching customer shipment stops to a daily run.
-- Canonical order: driver -> vehicle -> plan -> physical stop -> shipment -> shipment stop.
-- Stop-result writes use driver -> vehicle -> shipment -> shipment stop; match that order.

DO $migration$
DECLARE
  v_definition text;
  v_load_definition text;
  v_driver_lock_pos integer;
  v_vehicle_lock_pos integer;
  v_plan_lock_pos integer;
  v_old_declaration text := '  v_seen uuid[] := array[]::uuid[];';
  v_new_declaration text := '  v_seen uuid[] := array[]::uuid[];' || E'\n' ||
    '  v_candidate_driver_id uuid;' || E'\n' ||
    '  v_candidate_vehicle_id uuid;' || E'\n' ||
    '  v_candidate_shipment_id uuid;';
  v_old_plan_lock text := $old$  select p.* into v_plan
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  if not found or v_plan.status<>'planned' then
    raise exception 'Only a planned daily work run can be edited';
  end if;$old$;
  v_new_plan_lock text := $new$  -- Snapshot assignment, then acquire shared parents before the plan row.
  select p.driver_id,p.vehicle_id
    into v_candidate_driver_id,v_candidate_vehicle_id
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;
  if not found then
    raise exception 'Daily work plan was not found in this fleet';
  end if;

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

  select p.* into v_plan
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  if not found or v_plan.status<>'planned' then
    raise exception 'Only a planned daily work run can be edited';
  end if;
  if v_plan.driver_id is distinct from v_candidate_driver_id
     or v_plan.vehicle_id is distinct from v_candidate_vehicle_id then
    raise exception 'Daily route assignment changed concurrently; reload and retry'
      using errcode='40001';
  end if;$new$;
  v_old_stop_lock text := $old$    select st.* into v_shipment_stop
    from public.shipment_stops st
    where st.id=v_shipment_stop_id and st.fleet_id=p_fleet_id
    for update;
    if not found or v_shipment_stop.stop_type<>'delivery' or v_shipment_stop.status<>'pending' then
      raise exception 'The selected customer shipment stop is not a pending delivery stop in this fleet';
    end if;$old$;
  v_new_stop_lock text := $new$    -- Snapshot the parent ID, then lock shipment before its stop.
    select st.shipment_id into v_candidate_shipment_id
    from public.shipment_stops st
    where st.id=v_shipment_stop_id and st.fleet_id=p_fleet_id;
    if not found then
      raise exception 'The selected customer shipment stop was not found in this fleet';
    end if;

    select s.* into v_shipment
    from public.shipments s
    where s.id=v_candidate_shipment_id and s.fleet_id=p_fleet_id
    for update;
    if not found then
      raise exception 'The customer shipment was not found in this fleet';
    end if;

    select st.* into v_shipment_stop
    from public.shipment_stops st
    where st.id=v_shipment_stop_id and st.fleet_id=p_fleet_id
    for update;
    if not found then
      raise exception 'The selected customer shipment stop was not found in this fleet';
    end if;
    if v_shipment_stop.shipment_id is distinct from v_candidate_shipment_id then
      raise exception 'Shipment stop assignment changed concurrently; reload and retry'
        using errcode='40001';
    end if;
    if v_shipment_stop.stop_type<>'delivery' or v_shipment_stop.status<>'pending' then
      raise exception 'The selected customer shipment stop is not a pending delivery stop in this fleet';
    end if;$new$;
  v_old_shipment_lock text := $old$    select s.* into v_shipment
    from public.shipments s
    where s.id=v_shipment_stop.shipment_id and s.fleet_id=p_fleet_id
    for update;$old$;
BEGIN
  -- This attachment RPC must not be installed until the daily-load manager
  -- path also follows driver -> vehicle -> plan. Otherwise it could invert
  -- that manager path's historical plan -> vehicle lock order.
  SELECT pg_get_functiondef(
    'public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)'::regprocedure
  ) INTO v_load_definition;
  v_driver_lock_pos := position('perform 1 from public.drivers d' IN lower(v_load_definition));
  v_vehicle_lock_pos := position('perform 1 from public.vehicles v' IN lower(v_load_definition));
  v_plan_lock_pos := position('select * into v_plan' IN lower(v_load_definition));
  IF v_load_definition IS NULL OR v_driver_lock_pos=0
     OR v_vehicle_lock_pos<=v_driver_lock_pos OR v_plan_lock_pos<=v_vehicle_lock_pos THEN
    RAISE EXCEPTION 'Apply 20261229230000_daily_plan_parent_lock_order.sql before shipment-stop attachment lock hardening';
  END IF;

  SELECT pg_get_functiondef(
    'public.attach_daily_work_stop_shipment_stops(uuid,uuid,jsonb)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_declaration IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_declaration,''))<>length(v_old_declaration)
     OR position(v_old_plan_lock IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_plan_lock,''))<>length(v_old_plan_lock)
     OR position(v_old_stop_lock IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_stop_lock,''))<>length(v_old_stop_lock)
     OR position(v_old_shipment_lock IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_shipment_lock,''))<>length(v_old_shipment_lock) THEN
    RAISE EXCEPTION 'Expected shipment-stop attachment lock blocks were not found exactly once; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_declaration,v_new_declaration);
  v_definition := replace(v_definition,v_old_plan_lock,v_new_plan_lock);
  v_definition := replace(v_definition,v_old_stop_lock,v_new_stop_lock);
  v_definition := replace(v_definition,v_old_shipment_lock,'');
  EXECUTE v_definition;
END;
$migration$;
