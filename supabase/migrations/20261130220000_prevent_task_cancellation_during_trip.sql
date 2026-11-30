-- Prevent cancelling a task while its linked trip is planned or active.
-- The UI performs the same check for feedback, but this trigger protects direct
-- database writes and concurrent requests at the database boundary.

CREATE OR REPLACE FUNCTION private.prevent_task_cancellation_during_trip()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status = 'cancelled'
     AND OLD.status IS DISTINCT FROM NEW.status
     AND EXISTS (
       SELECT 1
       FROM public.trips tr
       WHERE tr.fleet_id = NEW.fleet_id
         AND tr.task_id = NEW.id
         AND tr.status IN ('planned', 'active')
     ) THEN
    RAISE EXCEPTION 'A task cannot be cancelled while its linked trip is planned or active; cancel or finish the trip first'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_task_cancellation_during_trip()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS prevent_task_cancellation_during_trip
  ON public.tasks;

CREATE TRIGGER prevent_task_cancellation_during_trip
BEFORE UPDATE OF status
ON public.tasks
FOR EACH ROW
EXECUTE FUNCTION private.prevent_task_cancellation_during_trip();
