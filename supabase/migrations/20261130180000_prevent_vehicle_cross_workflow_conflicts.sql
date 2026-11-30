-- A vehicle may be committed to only one active operational workflow.
-- Serialize every reservation/activation through the vehicle row so concurrent
-- shipment, task, trip and daily-plan writes cannot claim the same vehicle.

CREATE OR REPLACE FUNCTION private.assert_vehicle_not_reserved_by_active_daily_work_plan(
  p_fleet_id uuid,
  p_vehicle_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  PERFORM 1
  FROM public.vehicles v
  WHERE v.fleet_id = p_fleet_id
    AND v.id = p_vehicle_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Vehicle does not belong to this fleet';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.daily_work_plans p
    WHERE p.fleet_id = p_fleet_id
      AND p.vehicle_id = p_vehicle_id
      AND p.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Vehicle is committed to an active daily work plan';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_shipment_if_daily_plan_active()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.assigned_vehicle_id IS NOT NULL
     AND NEW.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception') THEN
    PERFORM private.assert_vehicle_not_reserved_by_active_daily_work_plan(
      NEW.fleet_id, NEW.assigned_vehicle_id
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_task_if_daily_plan_active()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.assigned_vehicle_id IS NOT NULL
     AND NEW.status IN ('assigned','in_progress') THEN
    PERFORM private.assert_vehicle_not_reserved_by_active_daily_work_plan(
      NEW.fleet_id, NEW.assigned_vehicle_id
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_trip_if_daily_plan_active()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.vehicle_id IS NOT NULL
     AND NEW.status IN ('planned','active') THEN
    PERFORM private.assert_vehicle_not_reserved_by_active_daily_work_plan(
      NEW.fleet_id, NEW.vehicle_id
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_daily_plan_if_other_work_active()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status IS DISTINCT FROM 'active' THEN
    RETURN NEW;
  END IF;

  PERFORM 1
  FROM public.vehicles v
  WHERE v.fleet_id = NEW.fleet_id
    AND v.id = NEW.vehicle_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Daily work plan vehicle does not belong to this fleet';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.shipments s
    WHERE s.fleet_id = NEW.fleet_id
      AND s.assigned_vehicle_id = NEW.vehicle_id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Cannot activate daily work plan while the vehicle is assigned to an open shipment';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.tasks t
    WHERE t.fleet_id = NEW.fleet_id
      AND t.assigned_vehicle_id = NEW.vehicle_id
      AND t.status IN ('assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Cannot activate daily work plan while the vehicle has an assigned or in-progress task';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.trips tr
    WHERE tr.fleet_id = NEW.fleet_id
      AND tr.vehicle_id = NEW.vehicle_id
      AND tr.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Cannot activate daily work plan while the vehicle has a planned or active trip';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.daily_work_plans p
    WHERE p.fleet_id = NEW.fleet_id
      AND p.vehicle_id = NEW.vehicle_id
      AND p.status = 'active'
      AND p.id IS DISTINCT FROM NEW.id
  ) THEN
    RAISE EXCEPTION 'Vehicle already has another active daily work plan';
  END IF;

  RETURN NEW;
END;
$function$;

-- A scheduled task may not become an active reservation while a daily plan
-- already owns the vehicle. Existing task validation runs first and locks it.
DROP TRIGGER IF EXISTS z_tasks_reject_active_daily_plan ON public.tasks;
CREATE TRIGGER z_tasks_reject_active_daily_plan
BEFORE INSERT OR UPDATE OF fleet_id, assigned_vehicle_id, status
ON public.tasks
FOR EACH ROW
EXECUTE FUNCTION private.reject_task_if_daily_plan_active();

-- Shipment vehicle eligibility runs first and locks the vehicle row.
DROP TRIGGER IF EXISTS z_shipments_reject_active_daily_plan ON public.shipments;
CREATE TRIGGER z_shipments_reject_active_daily_plan
BEFORE INSERT OR UPDATE OF fleet_id, assigned_vehicle_id, status
ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION private.reject_shipment_if_daily_plan_active();

-- Starting or scheduling a trip must not bypass an active daily work plan.
DROP TRIGGER IF EXISTS z_trips_reject_active_daily_plan ON public.trips;
CREATE TRIGGER z_trips_reject_active_daily_plan
BEFORE INSERT OR UPDATE OF fleet_id, vehicle_id, status
ON public.trips
FOR EACH ROW
EXECUTE FUNCTION private.reject_trip_if_daily_plan_active();

-- The activation RPC locks the vehicle before changing the plan to active.
-- This trigger also protects privileged/direct SQL paths and concurrent writes.
DROP TRIGGER IF EXISTS z_daily_work_plans_reject_other_active_work ON public.daily_work_plans;
CREATE TRIGGER z_daily_work_plans_reject_other_active_work
BEFORE INSERT OR UPDATE OF fleet_id, vehicle_id, status
ON public.daily_work_plans
FOR EACH ROW
EXECUTE FUNCTION private.reject_daily_plan_if_other_work_active();

-- Maintenance must also wait until assigned tasks and trips are cleared.
CREATE OR REPLACE FUNCTION private.assert_vehicle_has_no_active_work_before_maintenance(
  p_fleet_id uuid,
  p_vehicle_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $guard$
DECLARE
  v_status text;
BEGIN
  SELECT v.status
    INTO v_status
  FROM public.vehicles v
  WHERE v.fleet_id = p_fleet_id
    AND v.id = p_vehicle_id;

  IF NOT FOUND OR v_status NOT IN ('maintenance','inactive') THEN
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.shipments s
    WHERE s.fleet_id = p_fleet_id
      AND s.assigned_vehicle_id = p_vehicle_id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while assigned to an open shipment; reassign or complete the shipment first'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.daily_work_plans p
    WHERE p.fleet_id = p_fleet_id
      AND p.vehicle_id = p_vehicle_id
      AND p.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while an active daily work plan exists; complete or cancel the plan first'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.tasks t
    WHERE t.fleet_id = p_fleet_id
      AND t.assigned_vehicle_id = p_vehicle_id
      AND t.status IN ('assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while it has an assigned or in-progress task'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.trips tr
    WHERE tr.fleet_id = p_fleet_id
      AND tr.vehicle_id = p_vehicle_id
      AND tr.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while a planned or active trip exists'
      USING ERRCODE = '23514';
  END IF;
END;
$guard$;

REVOKE ALL ON FUNCTION private.assert_vehicle_not_reserved_by_active_daily_work_plan(uuid,uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_shipment_if_daily_plan_active()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_task_if_daily_plan_active()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_trip_if_daily_plan_active()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_daily_plan_if_other_work_active()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.assert_vehicle_has_no_active_work_before_maintenance(uuid,uuid)
  FROM PUBLIC, anon, authenticated;
