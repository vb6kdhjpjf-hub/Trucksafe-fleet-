-- Serialize task cancellation and trip activation/creation through a per-task
-- transaction lock. This closes the race where a planned trip could be inserted
-- after the cancellation trigger checked for existing trips.
CREATE OR REPLACE FUNCTION private.prevent_task_cancellation_during_trip()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status = 'cancelled'
     AND OLD.status IS DISTINCT FROM NEW.status THEN
    PERFORM pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(NEW.id::text, 718293)
    );

    IF EXISTS (
      SELECT 1
      FROM public.trips tr
      WHERE tr.fleet_id = NEW.fleet_id
        AND tr.task_id = NEW.id
        AND tr.status IN ('planned', 'active')
    ) THEN
      RAISE EXCEPTION 'A task cannot be cancelled while its linked trip is planned or active; cancel or finish the trip first'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.prevent_trip_for_cancelled_task()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_task_status text;
BEGIN
  IF NEW.task_id IS NULL OR NEW.status NOT IN ('planned', 'active') THEN
    RETURN NEW;
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(NEW.task_id::text, 718293)
  );

  SELECT t.status
    INTO v_task_status
  FROM public.tasks t
  WHERE t.id = NEW.task_id
    AND t.fleet_id = NEW.fleet_id
  FOR KEY SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Trip task does not belong to this fleet'
      USING ERRCODE = '23503';
  END IF;

  IF v_task_status = 'cancelled' THEN
    RAISE EXCEPTION 'A planned or active trip cannot be linked to a cancelled task'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_task_cancellation_during_trip()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.prevent_trip_for_cancelled_task()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS prevent_task_cancellation_during_trip
  ON public.tasks;
CREATE TRIGGER prevent_task_cancellation_during_trip
BEFORE UPDATE OF status
ON public.tasks
FOR EACH ROW
EXECUTE FUNCTION private.prevent_task_cancellation_during_trip();

DROP TRIGGER IF EXISTS zzz_trips_reject_cancelled_task
  ON public.trips;
CREATE TRIGGER zzz_trips_reject_cancelled_task
BEFORE INSERT OR UPDATE OF fleet_id, task_id, status
ON public.trips
FOR EACH ROW
EXECUTE FUNCTION private.prevent_trip_for_cancelled_task();
