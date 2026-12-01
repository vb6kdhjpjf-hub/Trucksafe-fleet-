-- A planned daily work plan is already a reservation: the vehicle must not
-- be moved to maintenance/inactive until the plan is cancelled or completed.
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
      AND p.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while a planned or active daily work plan exists; complete or cancel the plan first'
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

REVOKE ALL ON FUNCTION private.assert_vehicle_has_no_active_work_before_maintenance(uuid,uuid)
  FROM PUBLIC, anon, authenticated;


-- The deferred vehicle constraint trigger must evaluate the status captured by
-- the row event (NEW), then inspect all reservations. Do not rely on a helper
-- that re-reads the vehicle row after deferred execution.
CREATE OR REPLACE FUNCTION private.check_vehicle_active_work_after_status_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $trigger$
BEGIN
  IF OLD.status IS NOT DISTINCT FROM NEW.status
     OR NEW.status NOT IN ('maintenance','inactive') THEN
    RETURN NULL;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.shipments s
    WHERE s.fleet_id = NEW.fleet_id
      AND s.assigned_vehicle_id = NEW.id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while assigned to an open shipment; reassign or complete the shipment first'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.daily_work_plans p
    WHERE p.fleet_id = NEW.fleet_id
      AND p.vehicle_id = NEW.id
      AND p.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while a planned or active daily work plan exists; complete or cancel the plan first'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.tasks t
    WHERE t.fleet_id = NEW.fleet_id
      AND t.assigned_vehicle_id = NEW.id
      AND t.status IN ('assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while it has an assigned or in-progress task'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.trips tr
    WHERE tr.fleet_id = NEW.fleet_id
      AND tr.vehicle_id = NEW.id
      AND tr.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while a planned or active trip exists'
      USING ERRCODE = '23514';
  END IF;

  RETURN NULL;
END;
$trigger$;

REVOKE ALL ON FUNCTION private.check_vehicle_active_work_after_status_change()
  FROM PUBLIC, anon, authenticated;


-- Enforce the reservation check synchronously in the UPDATE statement.
-- This avoids relying solely on deferred constraint-trigger timing and still
-- permits atomic workflows that clear reservations before updating the vehicle.
CREATE OR REPLACE FUNCTION private.prevent_vehicle_unavailable_with_reserved_work()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $before$
BEGIN
  IF OLD.status IS NOT DISTINCT FROM NEW.status
     OR NEW.status NOT IN ('maintenance','inactive') THEN
    RETURN NEW;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.shipments s
    WHERE s.fleet_id = NEW.fleet_id
      AND s.assigned_vehicle_id = NEW.id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while assigned to an open shipment; reassign or complete the shipment first'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.daily_work_plans p
    WHERE p.fleet_id = NEW.fleet_id
      AND p.vehicle_id = NEW.id
      AND p.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while a planned or active daily work plan exists; complete or cancel the plan first'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.tasks t
    WHERE t.fleet_id = NEW.fleet_id
      AND t.assigned_vehicle_id = NEW.id
      AND t.status IN ('assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while it has an assigned or in-progress task'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.trips tr
    WHERE tr.fleet_id = NEW.fleet_id
      AND tr.vehicle_id = NEW.id
      AND tr.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot become unavailable while a planned or active trip exists'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$before$;

REVOKE ALL ON FUNCTION private.prevent_vehicle_unavailable_with_reserved_work()
  FROM PUBLIC, anon, authenticated;

-- PostgreSQL fires same-kind triggers alphabetically. Run this guard first so
-- no later BEFORE trigger can suppress the reservation check by returning NULL.
DROP TRIGGER IF EXISTS vehicles_prevent_unavailable_with_reserved_work ON public.vehicles;
DROP TRIGGER IF EXISTS aa_vehicles_prevent_unavailable_with_reserved_work ON public.vehicles;
CREATE TRIGGER aa_vehicles_prevent_unavailable_with_reserved_work
BEFORE UPDATE OF status ON public.vehicles
FOR EACH ROW
EXECUTE FUNCTION private.prevent_vehicle_unavailable_with_reserved_work();
