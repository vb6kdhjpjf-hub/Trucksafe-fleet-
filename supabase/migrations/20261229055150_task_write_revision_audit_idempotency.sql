-- Add optimistic concurrency, append-only task audit events and retry-safe
-- request identity to the controlled task write boundary.

-- updated_at is a display/audit timestamp; use a monotonic row revision for CAS.
ALTER TABLE public.tasks
  ADD COLUMN revision bigint NOT NULL DEFAULT 1;

CREATE OR REPLACE FUNCTION private.bump_task_revision()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  NEW.revision := OLD.revision + 1;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.bump_task_revision() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER tasks_bump_revision
BEFORE UPDATE ON public.tasks
FOR EACH ROW EXECUTE FUNCTION private.bump_task_revision();

CREATE TABLE private.task_write_requests (
  fleet_id uuid NOT NULL,
  actor_id uuid NOT NULL,
  request_id uuid NOT NULL,
  request_payload jsonb NOT NULL,
  task_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (fleet_id, actor_id, request_id)
);

ALTER TABLE private.task_write_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.task_write_requests FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE private.task_audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fleet_id uuid NOT NULL,
  task_id uuid NOT NULL,
  actor_id uuid NOT NULL,
  request_id uuid NOT NULL,
  operation text NOT NULL CHECK (operation IN ('created','updated','status_changed','cancelled')),
  before_state jsonb,
  after_state jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (fleet_id, actor_id, request_id)
);

ALTER TABLE private.task_audit_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.task_audit_events FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.reject_task_audit_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  RAISE EXCEPTION 'Task audit events are append-only'
    USING ERRCODE = '55000';
END;
$function$;

REVOKE ALL ON FUNCTION private.reject_task_audit_mutation() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER task_audit_events_append_only
BEFORE UPDATE OR DELETE ON private.task_audit_events
FOR EACH ROW EXECUTE FUNCTION private.reject_task_audit_mutation();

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
  p_status text,
  p_expected_revision bigint,
  p_request_id uuid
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
  v_request_payload jsonb;
  v_existing_payload jsonb;
  v_existing_task_id uuid;
  v_request_rows integer := 0;
  v_before_state jsonb;
  v_after_state jsonb;
  v_previous_status text;
  v_operation text;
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

  IF p_request_id IS NULL THEN
    RAISE EXCEPTION 'A task write request identifier is required'
      USING ERRCODE = '22023';
  END IF;
  IF (p_task_id IS NULL AND p_expected_revision IS NOT NULL)
     OR (p_task_id IS NOT NULL AND p_expected_revision IS NULL) THEN
    RAISE EXCEPTION 'Task revision is required for edits and must be absent for creation'
      USING ERRCODE = '22023';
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

  v_request_payload := jsonb_build_object(
    'fleet_id', p_fleet_id,
    'task_id', p_task_id,
    'title', btrim(p_title),
    'task_type', p_task_type,
    'description', nullif(btrim(coalesce(p_description,'')),''),
    'pickup_address', nullif(btrim(coalesce(p_pickup_address,'')),''),
    'delivery_address', nullif(btrim(coalesce(p_delivery_address,'')),''),
    'scheduled_at', p_scheduled_at,
    'assigned_driver_id', p_assigned_driver_id,
    'assigned_vehicle_id', p_assigned_vehicle_id,
    'status', p_status,
    'expected_revision', p_expected_revision
  );

  -- Reserve the actor/fleet request key before touching operational parents.
  -- A retry with the same payload returns the committed task; a reused key with
  -- different content is rejected rather than silently creating/overwriting data.
  INSERT INTO private.task_write_requests(
    fleet_id, actor_id, request_id, request_payload
  )
  VALUES (p_fleet_id, v_actor, p_request_id, v_request_payload)
  ON CONFLICT (fleet_id, actor_id, request_id) DO NOTHING;
  GET DIAGNOSTICS v_request_rows = ROW_COUNT;

  SELECT r.request_payload, r.task_id
    INTO v_existing_payload, v_existing_task_id
  FROM private.task_write_requests r
  WHERE r.fleet_id = p_fleet_id
    AND r.actor_id = v_actor
    AND r.request_id = p_request_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Task write request reservation was not found'
      USING ERRCODE = '40001';
  END IF;

  IF v_request_rows = 0 THEN
    IF v_existing_payload IS DISTINCT FROM v_request_payload THEN
      RAISE EXCEPTION 'Task write request identifier was already used with different data'
        USING ERRCODE = '22023';
    END IF;
    IF v_existing_task_id IS NULL THEN
      RAISE EXCEPTION 'Task write request is incomplete; reload before retrying'
        USING ERRCODE = '55000';
    END IF;
    RETURN v_existing_task_id;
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
    RETURNING * INTO v_task;

    v_task_id := v_task.id;
    v_operation := 'created';
    v_before_state := NULL;
  ELSE
    IF v_task.revision IS DISTINCT FROM p_expected_revision THEN
      RAISE EXCEPTION 'Task changed since it was loaded; refresh and reapply your changes'
        USING ERRCODE = '40001';
    END IF;

    v_previous_status := v_task.status;
    v_before_state := jsonb_build_object(
      'title',v_task.title,
      'task_type',v_task.task_type,
      'description',v_task.description,
      'pickup_address',v_task.pickup_address,
      'delivery_address',v_task.delivery_address,
      'scheduled_at',v_task.scheduled_at,
      'assigned_driver_id',v_task.assigned_driver_id,
      'assigned_vehicle_id',v_task.assigned_vehicle_id,
      'status',v_task.status,
      'updated_at',v_task.updated_at,
      'revision',v_task.revision
    );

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

    SELECT t.* INTO v_task
    FROM public.tasks t
    WHERE t.fleet_id = p_fleet_id AND t.id = p_task_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Task disappeared during save'
        USING ERRCODE = '40001';
    END IF;

    v_task_id := v_task.id;
    v_operation := CASE
      WHEN v_previous_status IS DISTINCT FROM v_task.status AND v_task.status = 'cancelled' THEN 'cancelled'
      WHEN v_previous_status IS DISTINCT FROM v_task.status THEN 'status_changed'
      ELSE 'updated'
    END;
  END IF;

  v_after_state := jsonb_build_object(
    'title',v_task.title,
    'task_type',v_task.task_type,
    'description',v_task.description,
    'pickup_address',v_task.pickup_address,
    'delivery_address',v_task.delivery_address,
    'scheduled_at',v_task.scheduled_at,
    'assigned_driver_id',v_task.assigned_driver_id,
    'assigned_vehicle_id',v_task.assigned_vehicle_id,
    'status',v_task.status,
    'updated_at',v_task.updated_at,
    'revision',v_task.revision
  );

  INSERT INTO private.task_audit_events(
    fleet_id,task_id,actor_id,request_id,operation,before_state,after_state
  )
  VALUES(
    p_fleet_id,v_task_id,v_actor,p_request_id,v_operation,v_before_state,v_after_state
  );

  UPDATE private.task_write_requests
  SET task_id = v_task_id
  WHERE fleet_id = p_fleet_id
    AND actor_id = v_actor
    AND request_id = p_request_id;

  RETURN v_task_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.save_task(
  uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text
) FROM PUBLIC, anon, authenticated, service_role;

DROP FUNCTION public.save_task(
  uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text
);

REVOKE ALL ON FUNCTION public.save_task(
  uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text,bigint,uuid
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.save_task(
  uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text,bigint,uuid
) TO authenticated;
