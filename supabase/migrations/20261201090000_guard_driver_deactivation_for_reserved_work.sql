-- Prevent driver deactivation while the driver is committed to operational work.
-- Serialize all new/changed reservations against the driver's status row.
CREATE OR REPLACE FUNCTION private.prevent_driver_deactivation_with_reserved_work()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status = 'off_duty'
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
        AND t.status IN ('assigned', 'in_progress')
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

CREATE OR REPLACE FUNCTION private.require_active_driver_for_reserved_work()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_driver_id uuid;
  v_fleet_id uuid;
  v_status text;
  v_requires_active boolean := false;
BEGIN
  v_fleet_id := NEW.fleet_id;

  IF TG_TABLE_NAME = 'tasks' THEN
    v_driver_id := NEW.assigned_driver_id;
    v_requires_active := NEW.status IN ('assigned', 'in_progress');
  ELSIF TG_TABLE_NAME = 'trips' THEN
    v_driver_id := NEW.driver_id;
    v_requires_active := NEW.status IN ('planned', 'active');
  ELSIF TG_TABLE_NAME = 'daily_work_plans' THEN
    v_driver_id := NEW.driver_id;
    v_requires_active := NEW.status IN ('planned', 'active');
  ELSIF TG_TABLE_NAME = 'shipments' THEN
    v_driver_id := NEW.assigned_driver_id;
    v_requires_active := NEW.status IN ('planned', 'assigned', 'in_transit', 'partially_delivered', 'delivery_exception');
  ELSE
    RAISE EXCEPTION 'Unsupported driver reservation source: %', TG_TABLE_NAME;
  END IF;

  IF NOT v_requires_active OR v_driver_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT d.status
    INTO v_status
  FROM public.drivers d
  WHERE d.id = v_driver_id
    AND d.fleet_id = v_fleet_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Assigned driver does not belong to this fleet'
      USING ERRCODE = '23503';
  END IF;

  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'Reserved work requires an active fleet driver'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_driver_deactivation_with_reserved_work()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.require_active_driver_for_reserved_work()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS prevent_driver_deactivation_with_reserved_work ON public.drivers;
CREATE TRIGGER prevent_driver_deactivation_with_reserved_work
BEFORE UPDATE OF status ON public.drivers
FOR EACH ROW
EXECUTE FUNCTION private.prevent_driver_deactivation_with_reserved_work();

DROP TRIGGER IF EXISTS tasks_require_active_driver_for_reserved_work ON public.tasks;
CREATE TRIGGER tasks_require_active_driver_for_reserved_work
BEFORE INSERT OR UPDATE OF fleet_id, assigned_driver_id, status ON public.tasks
FOR EACH ROW
EXECUTE FUNCTION private.require_active_driver_for_reserved_work();

DROP TRIGGER IF EXISTS trips_require_active_driver_for_reserved_work ON public.trips;
CREATE TRIGGER trips_require_active_driver_for_reserved_work
BEFORE INSERT OR UPDATE OF fleet_id, driver_id, status ON public.trips
FOR EACH ROW
EXECUTE FUNCTION private.require_active_driver_for_reserved_work();

DROP TRIGGER IF EXISTS daily_work_plans_require_active_driver_for_reserved_work ON public.daily_work_plans;
CREATE TRIGGER daily_work_plans_require_active_driver_for_reserved_work
BEFORE INSERT OR UPDATE OF fleet_id, driver_id, status ON public.daily_work_plans
FOR EACH ROW
EXECUTE FUNCTION private.require_active_driver_for_reserved_work();

DROP TRIGGER IF EXISTS shipments_require_active_driver_for_reserved_work ON public.shipments;
CREATE TRIGGER shipments_require_active_driver_for_reserved_work
BEFORE INSERT OR UPDATE OF fleet_id, assigned_driver_id, status ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION private.require_active_driver_for_reserved_work();
