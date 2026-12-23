-- Repair driver-owned update guards to call the private fleet-role helper.
-- Keep the existing authorization rules and trigger behavior unchanged.
-- The helper intentionally lives in the private schema; do not expose a public wrapper.

CREATE OR REPLACE FUNCTION public.guard_driver_task_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF private.has_fleet_role(OLD.fleet_id, ARRAY['owner','fleet_manager','dispatcher']::text[]) THEN
    RETURN NEW;
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.drivers d
    WHERE d.id = OLD.assigned_driver_id
      AND d.fleet_id = OLD.fleet_id
      AND d.user_id = (SELECT auth.uid())
  ) THEN
    RAISE EXCEPTION 'אין הרשאה לעדכן משימה זו';
  END IF;

  IF (to_jsonb(NEW) - ARRAY['status','updated_at'])
       IS DISTINCT FROM
     (to_jsonb(OLD) - ARRAY['status','updated_at']) THEN
    RAISE EXCEPTION 'נהג רשאי לעדכן רק את סטטוס המשימה';
  END IF;

  IF NOT (
    (OLD.status IN ('pending','assigned') AND NEW.status = 'in_progress')
    OR (OLD.status = 'in_progress' AND NEW.status = 'completed')
  ) THEN
    RAISE EXCEPTION 'מעבר סטטוס המשימה אינו מורשה';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.guard_driver_trip_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF private.has_fleet_role(OLD.fleet_id, ARRAY['owner','fleet_manager','dispatcher']::text[]) THEN
    RETURN NEW;
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.drivers d
    WHERE d.id = OLD.driver_id
      AND d.fleet_id = OLD.fleet_id
      AND d.user_id = (SELECT auth.uid())
  ) THEN
    RAISE EXCEPTION 'אין הרשאה לעדכן נסיעה זו';
  END IF;

  IF (to_jsonb(NEW) - ARRAY['status','ended_at','updated_at'])
       IS DISTINCT FROM
     (to_jsonb(OLD) - ARRAY['status','ended_at','updated_at']) THEN
    RAISE EXCEPTION 'נהג רשאי לסיים נסיעה בלבד';
  END IF;

  IF OLD.status <> 'active' OR NEW.status <> 'completed' THEN
    RAISE EXCEPTION 'נהג רשאי להעביר נסיעה פעילה להושלמה בלבד';
  END IF;

  RETURN NEW;
END;
$function$;
