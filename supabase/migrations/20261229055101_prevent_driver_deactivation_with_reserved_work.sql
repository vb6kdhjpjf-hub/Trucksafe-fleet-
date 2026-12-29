-- Block driver off-duty transitions while reserved operational work remains.
-- All new/changed reservations are moved behind parent-first driver locks in the
-- companion migrations. This trigger checks children but never locks them.

CREATE OR REPLACE FUNCTION private.prevent_driver_deactivation_with_reserved_work()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status IS DISTINCT FROM 'active'
     AND OLD.status IS DISTINCT FROM NEW.status THEN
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
      RAISE EXCEPTION 'Driver cannot be set off duty while assigned, planned, or active operational work remains'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_driver_deactivation_with_reserved_work()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS prevent_driver_deactivation_with_reserved_work ON public.drivers;
CREATE TRIGGER prevent_driver_deactivation_with_reserved_work
BEFORE UPDATE OF status ON public.drivers
FOR EACH ROW
EXECUTE FUNCTION private.prevent_driver_deactivation_with_reserved_work();
