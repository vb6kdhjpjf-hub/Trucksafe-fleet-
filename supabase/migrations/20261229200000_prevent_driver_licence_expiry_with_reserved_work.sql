-- Do not shorten/clear a driver's licence validity while reserved work exists.
-- New reservations already validate licence expiry while holding the driver row;
-- this parent-side guard closes the reverse update path without child-row locks.

CREATE OR REPLACE FUNCTION private.prevent_driver_licence_expiry_with_reserved_work()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_today date := (now() at time zone 'Asia/Jerusalem')::date;
BEGIN
  IF NEW.license_expires_at IS DISTINCT FROM OLD.license_expires_at
     AND (NEW.license_expires_at IS NULL OR NEW.license_expires_at < v_today) THEN
    IF EXISTS (
      SELECT 1 FROM public.trips tr
      WHERE tr.fleet_id = NEW.fleet_id
        AND tr.driver_id = NEW.id
        AND tr.status IN ('planned', 'active')
    ) OR EXISTS (
      SELECT 1 FROM public.tasks t
      WHERE t.fleet_id = NEW.fleet_id
        AND t.assigned_driver_id = NEW.id
        AND t.status IN ('pending', 'assigned', 'in_progress')
    ) OR EXISTS (
      SELECT 1 FROM public.daily_work_plans p
      WHERE p.fleet_id = NEW.fleet_id
        AND p.driver_id = NEW.id
        AND p.status IN ('planned', 'active')
    ) OR EXISTS (
      SELECT 1 FROM public.shipments s
      WHERE s.fleet_id = NEW.fleet_id
        AND s.assigned_driver_id = NEW.id
        AND s.status IN ('planned', 'assigned', 'in_transit', 'partially_delivered', 'delivery_exception')
    ) THEN
      RAISE EXCEPTION 'Driver licence cannot be expired or cleared while assigned, planned, or active operational work remains'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_driver_licence_expiry_with_reserved_work()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS prevent_driver_licence_expiry_with_reserved_work ON public.drivers;
CREATE TRIGGER prevent_driver_licence_expiry_with_reserved_work
BEFORE UPDATE OF license_expires_at ON public.drivers
FOR EACH ROW
EXECUTE FUNCTION private.prevent_driver_licence_expiry_with_reserved_work();
