-- Parent-first shipment vehicle reassignment.
-- Lock assigned driver (if any), then old/new vehicles in UUID order, then the
-- shipment. A shipment already linked to a task or a planned/active route is
-- immutable here; those assignments require a coordinated task/route workflow.

DO $migration$
DECLARE
  v_definition text;
  v_old_declaration text := $old$DECLARE
  v_actor uuid := auth.uid();
  v_shipment public.shipments%rowtype;
  v_new_vehicle public.vehicles%rowtype;
  v_previous_registration text;$old$;
  v_new_declaration text := $new$DECLARE
  v_actor uuid := auth.uid();
  v_shipment public.shipments%rowtype;
  v_new_vehicle public.vehicles%rowtype;
  v_previous_registration text;
  v_candidate_driver_id uuid;
  v_candidate_vehicle_id uuid;
  v_candidate_task_id uuid;
  v_driver public.drivers%rowtype;
  v_lock_vehicle_id uuid;$new$;
  v_old_lock text := $old$  -- Lock the candidate vehicle first. This serializes competing reservations
  -- against shipment, task, trip and daily-plan workflows.
  PERFORM private.assert_shipment_vehicle_eligible(p_fleet_id, p_new_vehicle_id);$old$;
  v_new_lock text := $new$  -- Read shipment assignment without taking the child row lock.
  SELECT s.assigned_driver_id,s.assigned_vehicle_id,s.task_id
    INTO v_candidate_driver_id,v_candidate_vehicle_id,v_candidate_task_id
  FROM public.shipments s
  WHERE s.id=p_shipment_id AND s.fleet_id=p_fleet_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Shipment does not belong to this fleet';
  END IF;

  -- Driver parent first, then both vehicle parents in stable UUID order.
  IF v_candidate_driver_id IS NOT NULL THEN
    SELECT d.* INTO v_driver
    FROM public.drivers d
    WHERE d.id=v_candidate_driver_id AND d.fleet_id=p_fleet_id
    FOR UPDATE;
    IF NOT FOUND OR v_driver.status IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'Shipment driver must be active before vehicle reassignment';
    END IF;
    IF v_driver.license_expires_at IS NULL
       OR v_driver.license_expires_at < (now() AT TIME ZONE 'Asia/Jerusalem')::date THEN
      RAISE EXCEPTION 'Shipment driver licence is expired or missing';
    END IF;
  END IF;

  FOR v_lock_vehicle_id IN
    SELECT DISTINCT resource_id
    FROM unnest(ARRAY[v_candidate_vehicle_id,p_new_vehicle_id]) AS resources(resource_id)
    WHERE resource_id IS NOT NULL
    ORDER BY resource_id
  LOOP
    PERFORM 1
    FROM public.vehicles v
    WHERE v.fleet_id=p_fleet_id AND v.id=v_lock_vehicle_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Shipment vehicle does not belong to this fleet';
    END IF;
  END LOOP;

  PERFORM private.assert_shipment_vehicle_eligible(p_fleet_id,p_new_vehicle_id);$new$;
  v_old_plan_conflict text := $old$  IF EXISTS (
    SELECT 1
    FROM public.daily_work_plans p
    WHERE p.fleet_id = p_fleet_id
      AND p.vehicle_id = p_new_vehicle_id
      AND p.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Replacement vehicle is reserved by an active daily work plan';
  END IF;$old$;
  v_new_plan_conflict text := $new$  IF EXISTS (
    SELECT 1
    FROM public.daily_work_plans p
    WHERE p.fleet_id = p_fleet_id
      AND p.vehicle_id = p_new_vehicle_id
      AND p.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Replacement vehicle is reserved by a planned or active daily work plan';
  END IF;$new$;
  v_old_task_conflict text := $old$  IF EXISTS (
    SELECT 1
    FROM public.tasks t
    WHERE t.fleet_id = p_fleet_id
      AND t.assigned_vehicle_id = p_new_vehicle_id
      AND t.status IN ('assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Replacement vehicle is reserved by an assigned or in-progress task';
  END IF;$old$;
  v_new_task_conflict text := $new$  IF EXISTS (
    SELECT 1
    FROM public.tasks t
    WHERE t.fleet_id = p_fleet_id
      AND t.assigned_vehicle_id = p_new_vehicle_id
      AND t.status IN ('pending','assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Replacement vehicle is reserved by a pending, assigned or in-progress task';
  END IF;$new$;
  v_old_shipment_lock text := $old$  SELECT s.*
    INTO v_shipment
  FROM public.shipments s
  WHERE s.id = p_shipment_id
    AND s.fleet_id = p_fleet_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Shipment does not belong to this fleet';
  END IF;$old$;
  v_new_shipment_lock text := $new$  SELECT s.*
    INTO v_shipment
  FROM public.shipments s
  WHERE s.id = p_shipment_id
    AND s.fleet_id = p_fleet_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Shipment does not belong to this fleet';
  END IF;

  IF v_shipment.assigned_driver_id IS DISTINCT FROM v_candidate_driver_id
     OR v_shipment.assigned_vehicle_id IS DISTINCT FROM v_candidate_vehicle_id
     OR v_shipment.task_id IS DISTINCT FROM v_candidate_task_id THEN
    RAISE EXCEPTION 'Shipment assignment changed concurrently; reload and retry'
      USING ERRCODE = '40001';
  END IF;

  IF v_shipment.task_id IS NOT NULL THEN
    RAISE EXCEPTION 'Task-linked shipments must be reassigned together with their task';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.daily_work_stop_shipment_stops x
    JOIN public.daily_work_stops dws
      ON dws.fleet_id=x.fleet_id AND dws.id=x.daily_work_stop_id
    JOIN public.daily_work_plans p
      ON p.fleet_id=dws.fleet_id AND p.id=dws.plan_id
    WHERE x.fleet_id=p_fleet_id
      AND x.shipment_id=p_shipment_id
      AND p.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Shipment is reserved by a planned or active daily route';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.trips tr
    WHERE tr.fleet_id=p_fleet_id
      AND tr.status IN ('planned','active')
      AND (
        (v_candidate_driver_id IS NOT NULL AND tr.driver_id=v_candidate_driver_id)
        OR (v_candidate_vehicle_id IS NOT NULL AND tr.vehicle_id=v_candidate_vehicle_id)
      )
  ) THEN
    RAISE EXCEPTION 'Shipment is reserved by a planned or active trip';
  END IF;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.reassign_shipment_vehicle(uuid,uuid,uuid,text)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_declaration IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_declaration,''))<>length(v_old_declaration)
     OR position(v_old_lock IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_lock,''))<>length(v_old_lock)
     OR position(v_old_plan_conflict IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_plan_conflict,''))<>length(v_old_plan_conflict)
     OR position(v_old_task_conflict IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_task_conflict,''))<>length(v_old_task_conflict)
     OR position(v_old_shipment_lock IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_shipment_lock,''))<>length(v_old_shipment_lock) THEN
    RAISE EXCEPTION 'Expected shipment reassignment lock and eligibility blocks were not found exactly once; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_declaration,v_new_declaration);
  v_definition := replace(v_definition,v_old_lock,v_new_lock);
  v_definition := replace(v_definition,v_old_plan_conflict,v_new_plan_conflict);
  v_definition := replace(v_definition,v_old_task_conflict,v_new_task_conflict);
  v_definition := replace(v_definition,v_old_shipment_lock,v_new_shipment_lock);
  EXECUTE v_definition;
END;
$migration$;
