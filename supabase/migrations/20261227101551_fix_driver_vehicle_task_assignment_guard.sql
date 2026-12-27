-- Restore task-assignment authorization while preserving daily-plan safeguards.
-- Drivers may change only vehicle status during the secured trip lifecycle.
CREATE OR REPLACE FUNCTION public.guard_driver_vehicle_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_is_daily_plan_driver boolean := false;
  v_is_task_driver boolean := false;
BEGIN
  IF private.has_fleet_role(
    OLD.fleet_id,
    ARRAY['owner','fleet_manager','dispatcher']::text[]
  ) THEN
    RETURN NEW;
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.daily_work_plans p
    JOIN public.drivers d
      ON d.id = p.driver_id
     AND d.fleet_id = p.fleet_id
    WHERE p.fleet_id = OLD.fleet_id
      AND p.vehicle_id = OLD.id
      AND p.status = 'active'
      AND d.user_id = (SELECT auth.uid())
  ) INTO v_is_daily_plan_driver;

  SELECT EXISTS (
    SELECT 1
    FROM public.tasks t
    JOIN public.drivers d
      ON d.id = t.assigned_driver_id
     AND d.fleet_id = t.fleet_id
    WHERE t.fleet_id = OLD.fleet_id
      AND t.assigned_vehicle_id = OLD.id
      AND t.status IN ('assigned','in_progress')
      AND d.user_id = (SELECT auth.uid())
  ) INTO v_is_task_driver;

  IF NOT (
    EXISTS (
      SELECT 1
      FROM public.drivers d
      WHERE d.id = OLD.assigned_driver_id
        AND d.fleet_id = OLD.fleet_id
        AND d.user_id = (SELECT auth.uid())
    )
    OR v_is_daily_plan_driver
    OR v_is_task_driver
  ) THEN
    RAISE EXCEPTION 'אין הרשאה לעדכן רכב זה';
  END IF;

  IF (to_jsonb(NEW) - ARRAY['status','updated_at'])
       IS DISTINCT FROM
     (to_jsonb(OLD) - ARRAY['status','updated_at']) THEN
    RAISE EXCEPTION 'נהג רשאי לעדכן רק את סטטוס הרכב';
  END IF;

  IF NOT (
    (OLD.status IN ('available','assigned') AND NEW.status = 'on_trip')
    OR (
      OLD.status = 'on_trip'
      AND NEW.status = 'available'
      AND NOT EXISTS (
        SELECT 1
        FROM public.trips tr
        WHERE tr.fleet_id = OLD.fleet_id
          AND tr.vehicle_id = OLD.id
          AND tr.status = 'active'
      )
    )
  ) THEN
    RAISE EXCEPTION 'מעבר סטטוס הרכב אינו מורשה';
  END IF;

  RETURN NEW;
END;
$function$;

-- Trigger-only function; callers cannot execute it directly.
REVOKE ALL ON FUNCTION public.guard_driver_vehicle_update()
  FROM PUBLIC, anon, authenticated;
