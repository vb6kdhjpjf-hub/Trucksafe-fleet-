-- Revalidate task driver eligibility when a pending task becomes assigned.
-- Assignment fields may have been saved while the task was pending; the licence
-- can expire between that write and the later status transition.

CREATE OR REPLACE FUNCTION private.validate_task_driver_on_assignment_activation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_vehicle_status text;
  v_vehicle_is_demo boolean;
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status
     AND NEW.status = 'assigned' THEN
    IF NEW.assigned_driver_id IS NULL OR NEW.assigned_vehicle_id IS NULL THEN
      RAISE EXCEPTION 'An assigned task requires both a driver and a vehicle'
        USING ERRCODE = '23514';
    END IF;

    PERFORM private.assert_driver_assignment_eligible(
      NEW.fleet_id,
      NEW.assigned_driver_id
    );

    SELECT v.status, v.is_demo
      INTO v_vehicle_status, v_vehicle_is_demo
    FROM public.vehicles v
    WHERE v.fleet_id = NEW.fleet_id
      AND v.id = NEW.assigned_vehicle_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Assigned task vehicle does not belong to this fleet'
        USING ERRCODE = '23503';
    END IF;

    IF v_vehicle_is_demo IS TRUE
       OR v_vehicle_status NOT IN ('available', 'assigned') THEN
      RAISE EXCEPTION 'Assigned task vehicle is not eligible for assignment'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.validate_task_driver_on_assignment_activation()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS validate_task_driver_on_assignment_activation
  ON public.tasks;

CREATE TRIGGER validate_task_driver_on_assignment_activation
BEFORE UPDATE OF status
ON public.tasks
FOR EACH ROW
EXECUTE FUNCTION private.validate_task_driver_on_assignment_activation();
