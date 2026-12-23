-- Enforce driver licence validity at the database boundary for daily work plans and shipments.
-- The task assignment and trip-start guards already perform equivalent checks.
-- Dates are evaluated using the Israel-local calendar day; missing expiry is unknown and rejected.

CREATE OR REPLACE FUNCTION private.assert_driver_assignment_eligible(
  p_fleet_id uuid,
  p_driver_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_status text;
  v_license_expires_at date;
  v_today date := (pg_catalog.now() AT TIME ZONE 'Asia/Jerusalem')::date;
BEGIN
  SELECT d.status, d.license_expires_at
    INTO v_status, v_license_expires_at
  FROM public.drivers d
  WHERE d.fleet_id = p_fleet_id
    AND d.id = p_driver_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Assigned driver does not belong to this fleet';
  END IF;

  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'Assigned driver is not active';
  END IF;

  IF v_license_expires_at IS NULL OR v_license_expires_at < v_today THEN
    RAISE EXCEPTION 'Assigned driver has a missing or expired driving licence';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION private.validate_daily_work_plan_driver_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  PERFORM private.assert_driver_assignment_eligible(NEW.fleet_id, NEW.driver_id);
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.validate_shipment_driver_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.assigned_driver_id IS NOT NULL THEN
    PERFORM private.assert_driver_assignment_eligible(NEW.fleet_id, NEW.assigned_driver_id);
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.assert_driver_assignment_eligible(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.validate_daily_work_plan_driver_eligibility()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.validate_shipment_driver_eligibility()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS validate_daily_work_plan_driver_eligibility ON public.daily_work_plans;
CREATE TRIGGER validate_daily_work_plan_driver_eligibility
BEFORE INSERT OR UPDATE OF fleet_id, driver_id
ON public.daily_work_plans
FOR EACH ROW
EXECUTE FUNCTION private.validate_daily_work_plan_driver_eligibility();

DROP TRIGGER IF EXISTS validate_shipment_driver_eligibility ON public.shipments;
CREATE TRIGGER validate_shipment_driver_eligibility
BEFORE INSERT OR UPDATE OF fleet_id, assigned_driver_id
ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION private.validate_shipment_driver_eligibility();
