-- Prevent vehicles from entering maintenance while still committed to active work.
-- The deferred check permits an atomic transaction that first completes/reassigns work
-- and then changes the vehicle status, while rejecting an inconsistent final state.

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

  IF NOT FOUND OR v_status IS DISTINCT FROM 'maintenance' THEN
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    WHERE s.fleet_id = p_fleet_id
      AND s.assigned_vehicle_id = p_vehicle_id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot enter maintenance while assigned to an open shipment; reassign or complete the shipment first'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.daily_work_plans p
    WHERE p.fleet_id = p_fleet_id
      AND p.vehicle_id = p_vehicle_id
      AND p.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Vehicle cannot enter maintenance while an active daily work plan exists; complete or cancel the plan first'
      USING ERRCODE = '23514';
  END IF;
END;
$guard$;

CREATE OR REPLACE FUNCTION private.check_vehicle_active_work_after_status_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $guard$
BEGIN
  IF OLD.status IS DISTINCT FROM NEW.status THEN
    PERFORM private.assert_vehicle_has_no_active_work_before_maintenance(NEW.fleet_id, NEW.id);
  END IF;
  RETURN NULL;
END;
$guard$;

REVOKE ALL ON FUNCTION private.assert_vehicle_has_no_active_work_before_maintenance(uuid,uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.check_vehicle_active_work_after_status_change()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS vehicles_active_work_status_consistency ON public.vehicles;
CREATE CONSTRAINT TRIGGER vehicles_active_work_status_consistency
AFTER UPDATE ON public.vehicles
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION private.check_vehicle_active_work_after_status_change();
