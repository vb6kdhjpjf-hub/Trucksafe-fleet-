-- Revalidate driver licence eligibility at the moment a daily work plan is activated.
-- A licence can expire after a plan is created; assignment-time checks alone are insufficient.
CREATE OR REPLACE FUNCTION private.validate_daily_work_plan_activation_driver()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status = 'active' AND OLD.status IS DISTINCT FROM 'active' THEN
    PERFORM private.assert_driver_assignment_eligible(NEW.fleet_id, NEW.driver_id);
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.validate_daily_work_plan_activation_driver()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS validate_daily_work_plan_activation_driver
  ON public.daily_work_plans;

CREATE TRIGGER validate_daily_work_plan_activation_driver
BEFORE UPDATE OF status
ON public.daily_work_plans
FOR EACH ROW
EXECUTE FUNCTION private.validate_daily_work_plan_activation_driver();
