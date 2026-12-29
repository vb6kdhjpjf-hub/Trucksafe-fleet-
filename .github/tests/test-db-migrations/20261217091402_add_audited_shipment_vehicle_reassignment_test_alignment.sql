-- TEST-ONLY HISTORICAL MIGRATION SOURCE RECOVERED FROM
-- supabase_migrations.schema_migrations on TruckSafe Test.
-- Version: 20261217091402
-- Name: add_audited_shipment_vehicle_reassignment_test_alignment
-- The database recorded this exact SQL in its statements[1] field.
-- rollback was NULL in Test migration history.
-- Keep this artifact under .github/tests/test-db-migrations/.
-- DO NOT move to supabase/migrations or apply to Production.
-- This file preserves the exact applied Test source for audit and disposable
-- local replay design; it does not authorize reapplying it to the live Test DB.

-- Controlled, auditable vehicle replacement for an existing shipment.
-- Only fleet managers, owners and dispatchers may reassign before delivery starts.
-- The operation is atomic: eligibility checks, shipment update and immutable audit event commit together.

CREATE TABLE IF NOT EXISTS public.shipment_vehicle_assignment_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fleet_id uuid NOT NULL REFERENCES public.fleets(id) ON DELETE CASCADE,
  shipment_id uuid NOT NULL,
  previous_vehicle_id uuid,
  previous_registration_number text,
  new_vehicle_id uuid NOT NULL,
  new_registration_number text NOT NULL,
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 5 AND 500),
  performed_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_vehicle_assignment_events_shipment_fkey
    FOREIGN KEY (fleet_id, shipment_id)
    REFERENCES public.shipments(fleet_id, id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS shipment_vehicle_assignment_events_history_idx
  ON public.shipment_vehicle_assignment_events(fleet_id, shipment_id, created_at DESC);

ALTER TABLE public.shipment_vehicle_assignment_events ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS shipment_vehicle_assignment_events_select_managers
  ON public.shipment_vehicle_assignment_events;
CREATE POLICY shipment_vehicle_assignment_events_select_managers
  ON public.shipment_vehicle_assignment_events
  FOR SELECT TO authenticated
  USING (
    private.has_fleet_role(
      fleet_id,
      ARRAY['owner','fleet_manager','dispatcher']::text[]
    )
  );

REVOKE ALL ON public.shipment_vehicle_assignment_events FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.shipment_vehicle_assignment_events TO authenticated;

CREATE OR REPLACE FUNCTION public.reassign_shipment_vehicle(
  p_fleet_id uuid,
  p_shipment_id uuid,
  p_new_vehicle_id uuid,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_shipment public.shipments%rowtype;
  v_new_vehicle public.vehicles%rowtype;
  v_previous_registration text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF NOT private.has_fleet_role(
    p_fleet_id,
    ARRAY['owner','fleet_manager','dispatcher']::text[]
  ) THEN
    RAISE EXCEPTION 'Only an authorized fleet manager may reassign a shipment vehicle';
  END IF;

  IF p_reason IS NULL OR length(btrim(p_reason)) < 5 OR length(btrim(p_reason)) > 500 THEN
    RAISE EXCEPTION 'A reassignment reason between 5 and 500 characters is required';
  END IF;

  IF p_new_vehicle_id IS NULL THEN
    RAISE EXCEPTION 'A replacement vehicle is required';
  END IF;

  -- Lock the candidate vehicle first. This serializes competing reservations
  -- against shipment, task, trip and daily-plan workflows.
  PERFORM private.assert_shipment_vehicle_eligible(p_fleet_id, p_new_vehicle_id);

  SELECT v.*
    INTO v_new_vehicle
  FROM public.vehicles v
  WHERE v.fleet_id = p_fleet_id
    AND v.id = p_new_vehicle_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Replacement vehicle does not belong to this fleet';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.daily_work_plans p
    WHERE p.fleet_id = p_fleet_id
      AND p.vehicle_id = p_new_vehicle_id
      AND p.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Replacement vehicle is reserved by an active daily work plan';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    WHERE s.fleet_id = p_fleet_id
      AND s.assigned_vehicle_id = p_new_vehicle_id
      AND s.id <> p_shipment_id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Replacement vehicle is already assigned to another open shipment';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.tasks t
    WHERE t.fleet_id = p_fleet_id
      AND t.assigned_vehicle_id = p_new_vehicle_id
      AND t.status IN ('assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Replacement vehicle is reserved by an assigned or in-progress task';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.trips tr
    WHERE tr.fleet_id = p_fleet_id
      AND tr.vehicle_id = p_new_vehicle_id
      AND tr.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Replacement vehicle is reserved by a planned or active trip';
  END IF;

  -- Lock the shipment only after locking the candidate vehicle. Recheck state
  -- after acquiring the row lock to avoid replacing a vehicle during delivery.
  SELECT s.*
    INTO v_shipment
  FROM public.shipments s
  WHERE s.id = p_shipment_id
    AND s.fleet_id = p_fleet_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Shipment does not belong to this fleet';
  END IF;

  IF v_shipment.status NOT IN ('planned','assigned') THEN
    RAISE EXCEPTION 'Vehicle can only be replaced before shipment delivery starts';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.shipment_stops st
    WHERE st.fleet_id = p_fleet_id
      AND st.shipment_id = p_shipment_id
      AND st.status <> 'pending'
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot be replaced after a shipment stop has started';
  END IF;

  IF v_shipment.assigned_vehicle_id IS NOT DISTINCT FROM p_new_vehicle_id THEN
    RAISE EXCEPTION 'The selected vehicle is already assigned to this shipment';
  END IF;

  IF v_shipment.assigned_vehicle_id IS NOT NULL THEN
    SELECT v.registration_number
      INTO v_previous_registration
    FROM public.vehicles v
    WHERE v.fleet_id = p_fleet_id
      AND v.id = v_shipment.assigned_vehicle_id;
  END IF;

  UPDATE public.shipments
  SET assigned_vehicle_id = p_new_vehicle_id,
      updated_at = now()
  WHERE id = p_shipment_id
    AND fleet_id = p_fleet_id;

  INSERT INTO public.shipment_vehicle_assignment_events (
    fleet_id, shipment_id, previous_vehicle_id, previous_registration_number,
    new_vehicle_id, new_registration_number, reason, performed_by
  )
  VALUES (
    p_fleet_id, p_shipment_id, v_shipment.assigned_vehicle_id, v_previous_registration,
    p_new_vehicle_id, v_new_vehicle.registration_number, btrim(p_reason), v_actor
  );

  RETURN p_new_vehicle_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.reassign_shipment_vehicle(uuid,uuid,uuid,text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reassign_shipment_vehicle(uuid,uuid,uuid,text)
  TO authenticated;


-- Reserve shipment vehicles consistently across task and trip assignment paths.
-- Every path locks the same vehicle row before checking the competing workflow,
-- so concurrent reservations serialize instead of racing past a read-only check.

CREATE OR REPLACE FUNCTION private.reject_task_vehicle_if_open_shipment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.assigned_vehicle_id IS NULL
     OR NEW.status NOT IN ('assigned','in_progress') THEN
    RETURN NEW;
  END IF;

  PERFORM 1
  FROM public.vehicles v
  WHERE v.fleet_id = NEW.fleet_id
    AND v.id = NEW.assigned_vehicle_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Assigned vehicle does not belong to this fleet';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    WHERE s.fleet_id = NEW.fleet_id
      AND s.assigned_vehicle_id = NEW.assigned_vehicle_id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Vehicle is already reserved by an open shipment';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_trip_vehicle_if_open_shipment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.vehicle_id IS NULL
     OR NEW.status NOT IN ('planned','active') THEN
    RETURN NEW;
  END IF;

  PERFORM 1
  FROM public.vehicles v
  WHERE v.fleet_id = NEW.fleet_id
    AND v.id = NEW.vehicle_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Trip vehicle does not belong to this fleet';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    WHERE s.fleet_id = NEW.fleet_id
      AND s.assigned_vehicle_id = NEW.vehicle_id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Vehicle is already reserved by an open shipment';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_shipment_vehicle_if_other_work_active()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.assigned_vehicle_id IS NULL
     OR NEW.status NOT IN ('planned','assigned','in_transit','partially_delivered','delivery_exception') THEN
    RETURN NEW;
  END IF;

  PERFORM 1
  FROM public.vehicles v
  WHERE v.fleet_id = NEW.fleet_id
    AND v.id = NEW.assigned_vehicle_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Assigned vehicle does not belong to this fleet';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    WHERE s.fleet_id = NEW.fleet_id
      AND s.assigned_vehicle_id = NEW.assigned_vehicle_id
      AND s.id IS DISTINCT FROM NEW.id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Vehicle is already assigned to another open shipment';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.tasks t
    WHERE t.fleet_id = NEW.fleet_id
      AND t.assigned_vehicle_id = NEW.assigned_vehicle_id
      AND t.status IN ('assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Vehicle is reserved by an assigned or in-progress task';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.trips tr
    WHERE tr.fleet_id = NEW.fleet_id
      AND tr.vehicle_id = NEW.assigned_vehicle_id
      AND tr.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Vehicle is reserved by a planned or active trip';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS zz_tasks_reject_open_shipment_vehicle ON public.tasks;
CREATE TRIGGER zz_tasks_reject_open_shipment_vehicle
BEFORE INSERT OR UPDATE OF fleet_id, assigned_vehicle_id, status
ON public.tasks
FOR EACH ROW
EXECUTE FUNCTION private.reject_task_vehicle_if_open_shipment();

DROP TRIGGER IF EXISTS zz_trips_reject_open_shipment_vehicle ON public.trips;
CREATE TRIGGER zz_trips_reject_open_shipment_vehicle
BEFORE INSERT OR UPDATE OF fleet_id, vehicle_id, status
ON public.trips
FOR EACH ROW
EXECUTE FUNCTION private.reject_trip_vehicle_if_open_shipment();

DROP TRIGGER IF EXISTS zz_shipments_reject_other_workflow_vehicle ON public.shipments;
CREATE TRIGGER zz_shipments_reject_other_workflow_vehicle
BEFORE INSERT OR UPDATE OF fleet_id, assigned_vehicle_id, status
ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION private.reject_shipment_vehicle_if_other_work_active();

REVOKE ALL ON FUNCTION private.reject_task_vehicle_if_open_shipment()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_trip_vehicle_if_open_shipment()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_shipment_vehicle_if_other_work_active()
  FROM PUBLIC, anon, authenticated;
