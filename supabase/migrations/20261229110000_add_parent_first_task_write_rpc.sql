-- Controlled task writes acquire parent driver/vehicle locks before task rows.
-- This is the server-side write boundary for task create/edit/manual status changes.
-- Do not revoke direct authenticated table writes until every caller is routed here.

CREATE OR REPLACE FUNCTION private.lock_task_assignment_resources(
  p_fleet_id uuid,
  p_task_id uuid,
  p_new_driver_id uuid,
  p_new_vehicle_id uuid
)
RETURNS public.tasks
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_before public.tasks%ROWTYPE;
  v_locked public.tasks%ROWTYPE;
  v_resource_id uuid;
BEGIN
  IF p_task_id IS NOT NULL THEN
    SELECT t.*
      INTO v_before
    FROM public.tasks t
    WHERE t.fleet_id = p_fleet_id
      AND t.id = p_task_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Task was not found in this fleet'
        USING ERRCODE = 'P0002';
    END IF;
  END IF;

  -- Lock the union of old and new driver parents in canonical UUID order.
  FOR v_resource_id IN
    SELECT DISTINCT resource_id
    FROM unnest(ARRAY[
      CASE WHEN p_task_id IS NULL THEN NULL ELSE v_before.assigned_driver_id END,
      p_new_driver_id
    ]) AS resources(resource_id)
    WHERE resource_id IS NOT NULL
    ORDER BY resource_id
  LOOP
    PERFORM 1
    FROM public.drivers d
    WHERE d.fleet_id = p_fleet_id
      AND d.id = v_resource_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Assigned driver does not belong to this fleet'
        USING ERRCODE = '23503';
    END IF;
  END LOOP;

  -- Then lock the union of old and new vehicle parents in canonical UUID order.
  FOR v_resource_id IN
    SELECT DISTINCT resource_id
    FROM unnest(ARRAY[
      CASE WHEN p_task_id IS NULL THEN NULL ELSE v_before.assigned_vehicle_id END,
      p_new_vehicle_id
    ]) AS resources(resource_id)
    WHERE resource_id IS NOT NULL
    ORDER BY resource_id
  LOOP
    PERFORM 1
    FROM public.vehicles v
    WHERE v.fleet_id = p_fleet_id
      AND v.id = v_resource_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Assigned vehicle does not belong to this fleet'
        USING ERRCODE = '23503';
    END IF;
  END LOOP;

  IF p_task_id IS NULL THEN
    RETURN NULL;
  END IF;

  -- Only after parent locks are held may the task row be locked.
  SELECT t.*
    INTO v_locked
  FROM public.tasks t
  WHERE t.fleet_id = p_fleet_id
    AND t.id = p_task_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Task was not found in this fleet'
      USING ERRCODE = 'P0002';
  END IF;

  -- A concurrent assignment change means the parent lock set was stale.
  -- Abort and let the caller reload/retry instead of acquiring new parents late.
  IF v_locked.assigned_driver_id IS DISTINCT FROM v_before.assigned_driver_id
     OR v_locked.assigned_vehicle_id IS DISTINCT FROM v_before.assigned_vehicle_id THEN
    RAISE EXCEPTION 'Task assignment changed concurrently; reload and retry'
      USING ERRCODE = '40001';
  END IF;

  RETURN v_locked;
END;
$function$;

REVOKE ALL ON FUNCTION private.lock_task_assignment_resources(uuid,uuid,uuid,uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.save_task(
  p_fleet_id uuid,
  p_task_id uuid,
  p_title text,
  p_task_type text,
  p_description text,
  p_pickup_address text,
  p_delivery_address text,
  p_scheduled_at timestamptz,
  p_assigned_driver_id uuid,
  p_assigned_vehicle_id uuid,
  p_status text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_task public.tasks%ROWTYPE;
  v_driver public.drivers%ROWTYPE;
  v_vehicle public.vehicles%ROWTYPE;
  v_task_id uuid;
  v_assignment_changed boolean := false;
  v_non_title_change boolean := false;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '28000';
  END IF;

  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(
    p_fleet_id,
    ARRAY['owner','fleet_manager','dispatcher']::text[]
  ) THEN
    RAISE EXCEPTION 'Not authorized to manage tasks in this fleet'
      USING ERRCODE = '42501';
  END IF;

  IF p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 160 THEN
    RAISE EXCEPTION 'Task title must be between 1 and 160 characters';
  END IF;
  IF p_task_type IS NULL OR p_task_type NOT IN (
    'cargo_delivery','pickup','multi_stop_delivery','branch_transfer',
    'maintenance','inspection','vehicle_transfer','general_transport','other'
  ) THEN
    RAISE EXCEPTION 'Unsupported task type';
  END IF;
  IF p_status IS NULL OR p_status NOT IN ('pending','assigned','cancelled') THEN
    RAISE EXCEPTION 'Manual task status must be pending, assigned, or cancelled';
  END IF;
  IF (p_assigned_driver_id IS NULL) IS DISTINCT FROM (p_assigned_vehicle_id IS NULL) THEN
    RAISE EXCEPTION 'A task must have both a driver and a vehicle, or neither';
  END IF;
  IF length(coalesce(p_description,'')) > 4000
     OR length(coalesce(p_pickup_address,'')) > 300
     OR length(coalesce(p_delivery_address,'')) > 300 THEN
    RAISE EXCEPTION 'Task description or address exceeds the permitted length';
  END IF;

  v_task := private.lock_task_assignment_resources(
    p_fleet_id, p_task_id, p_assigned_driver_id, p_assigned_vehicle_id
  );

  IF p_task_id IS NULL THEN
    IF p_status = 'cancelled' THEN
      RAISE EXCEPTION 'A new task cannot be created as cancelled';
    END IF;
    IF p_assigned_driver_id IS NOT NULL THEN
      IF p_status <> 'assigned' THEN
        RAISE EXCEPTION 'A newly assigned task must use assigned status';
      END IF;
      SELECT d.* INTO v_driver
      FROM public.drivers d
      WHERE d.fleet_id = p_fleet_id
        AND d.id = p_assigned_driver_id;
      IF NOT FOUND OR v_driver.status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'Assigned driver must be active in this fleet';
      END IF;
      IF v_driver.license_expires_at IS NULL
         OR v_driver.license_expires_at < (now() AT TIME ZONE 'Asia/Jerusalem')::date THEN
        RAISE EXCEPTION 'Assigned driver licence is expired or missing';
      END IF;

      SELECT v.* INTO v_vehicle
      FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND v.id = p_assigned_vehicle_id;
      IF NOT FOUND OR v_vehicle.is_demo IS DISTINCT FROM false
         OR (v_vehicle.status IS DISTINCT FROM 'available' AND v_vehicle.status IS DISTINCT FROM 'assigned') THEN
        RAISE EXCEPTION 'Assigned vehicle is not eligible in this fleet';
      END IF;
    END IF;

    INSERT INTO public.tasks(
      fleet_id,title,task_type,description,pickup_address,delivery_address,
      scheduled_at,assigned_driver_id,assigned_vehicle_id,status,created_by
    )
    VALUES(
      p_fleet_id,btrim(p_title),p_task_type,
      nullif(btrim(coalesce(p_description,'')),''),
      nullif(btrim(coalesce(p_pickup_address,'')),''),
      nullif(btrim(coalesce(p_delivery_address,'')),''),
      p_scheduled_at,p_assigned_driver_id,p_assigned_vehicle_id,p_status,v_actor
    )
    RETURNING id INTO v_task_id;

    RETURN v_task_id;
  END IF;

  IF v_task.status NOT IN ('pending','assigned') THEN
    RAISE EXCEPTION 'Only pending or assigned tasks can be edited';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.trips tr
    WHERE tr.fleet_id = p_fleet_id
      AND tr.task_id = p_task_id
  ) THEN
    RAISE EXCEPTION 'Task cannot be edited after a trip record exists';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.daily_work_plan_tasks rpt
    JOIN public.daily_work_plans p
      ON p.fleet_id = rpt.fleet_id
     AND p.id = rpt.plan_id
    WHERE rpt.fleet_id = p_fleet_id
      AND rpt.task_id = p_task_id
      AND p.status <> 'cancelled'
  ) THEN
    RAISE EXCEPTION 'Task is reserved by a daily work plan; detach it before editing';
  END IF;

  v_assignment_changed :=
    v_task.assigned_driver_id IS DISTINCT FROM p_assigned_driver_id
    OR v_task.assigned_vehicle_id IS DISTINCT FROM p_assigned_vehicle_id;

  v_non_title_change :=
    v_assignment_changed
    OR v_task.status IS DISTINCT FROM p_status
    OR v_task.task_type IS DISTINCT FROM p_task_type
    OR v_task.description IS DISTINCT FROM nullif(btrim(coalesce(p_description,'')),'')
    OR v_task.pickup_address IS DISTINCT FROM nullif(btrim(coalesce(p_pickup_address,'')),'')
    OR v_task.delivery_address IS DISTINCT FROM nullif(btrim(coalesce(p_delivery_address,'')),'')
    OR v_task.scheduled_at IS DISTINCT FROM p_scheduled_at;

  IF v_non_title_change
     AND EXISTS (
       SELECT 1
       FROM public.shipments s
       WHERE s.fleet_id = p_fleet_id
         AND s.task_id = p_task_id
         AND s.status <> 'cancelled'
     ) THEN
    RAISE EXCEPTION 'Task assignment or status cannot change while linked shipments remain; use the shipment workflow';
  END IF;

  IF p_status = 'assigned' AND p_assigned_driver_id IS NULL THEN
    RAISE EXCEPTION 'An assigned task requires both a driver and a vehicle';
  END IF;

  IF v_assignment_changed OR (v_task.status IS DISTINCT FROM p_status AND p_status = 'assigned') THEN
    IF p_assigned_driver_id IS NOT NULL THEN
      SELECT d.* INTO v_driver
      FROM public.drivers d
      WHERE d.fleet_id = p_fleet_id
        AND d.id = p_assigned_driver_id;
      IF NOT FOUND OR v_driver.status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'Assigned driver must be active in this fleet';
      END IF;
      IF v_driver.license_expires_at IS NULL
         OR v_driver.license_expires_at < (now() AT TIME ZONE 'Asia/Jerusalem')::date THEN
        RAISE EXCEPTION 'Assigned driver licence is expired or missing';
      END IF;

      SELECT v.* INTO v_vehicle
      FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND v.id = p_assigned_vehicle_id;
      IF NOT FOUND OR v_vehicle.is_demo IS DISTINCT FROM false
         OR v_vehicle.status NOT IN ('available','assigned') THEN
        RAISE EXCEPTION 'Assigned vehicle is not eligible in this fleet';
      END IF;
    END IF;
  END IF;

  IF v_assignment_changed OR v_task.status IS DISTINCT FROM p_status THEN
    UPDATE public.tasks
    SET title = btrim(p_title),
        task_type = p_task_type,
        description = nullif(btrim(coalesce(p_description,'')),''),
        pickup_address = nullif(btrim(coalesce(p_pickup_address,'')),''),
        delivery_address = nullif(btrim(coalesce(p_delivery_address,'')),''),
        scheduled_at = p_scheduled_at,
        assigned_driver_id = p_assigned_driver_id,
        assigned_vehicle_id = p_assigned_vehicle_id,
        status = p_status
    WHERE fleet_id = p_fleet_id AND id = p_task_id;
  ELSE
    -- Avoid firing assignment/status triggers for metadata-only edits.
    UPDATE public.tasks
    SET title = btrim(p_title),
        task_type = p_task_type,
        description = nullif(btrim(coalesce(p_description,'')),''),
        pickup_address = nullif(btrim(coalesce(p_pickup_address,'')),''),
        delivery_address = nullif(btrim(coalesce(p_delivery_address,'')),''),
        scheduled_at = p_scheduled_at
    WHERE fleet_id = p_fleet_id AND id = p_task_id;
  END IF;

  RETURN p_task_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.save_task(uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.save_task(uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text)
  TO authenticated;

-- Direct table-write privileges are revoked only in the final cutover migration,
-- after every task/driver/trip/shipment caller uses the parent-first protocol.
