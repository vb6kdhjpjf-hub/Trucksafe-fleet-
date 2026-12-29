-- Prevent standalone task-trip start from bypassing an assigned daily plan.
-- This guard is intentionally read-only: task row locking has already occurred
-- in start_trip_with_inspection, so do not add FOR UPDATE to the membership check.
-- The plan start RPC remains the only path that may start tasks attached to a
-- planned or active daily work plan; it enforces fresh weighing and stop evidence.

DO $migration$
DECLARE
  v_definition text;
  v_old_match text := $old$IF v_task.status NOT IN ('pending', 'assigned') THEN
    RAISE EXCEPTION 'המשימה אינה זמינה לפתיחת נסיעה';
  END IF;$old$;
  v_new_match text := $new$IF v_task.status NOT IN ('pending', 'assigned') THEN
    RAISE EXCEPTION 'המשימה אינה זמינה לפתיחת נסיעה';
  END IF;

  -- Tasks reserved by a planned/active daily plan must use the plan-start
  -- RPC, which checks weighing evidence and the complete physical-stop set.
  -- Keep this query MVCC/read-only: taking a plan or membership row lock here
  -- would add a new lock edge after the task row is already locked.
  IF EXISTS (
    SELECT 1
    FROM public.daily_work_plan_tasks rpt
    JOIN public.daily_work_plans p
      ON p.fleet_id = rpt.fleet_id
     AND p.id = rpt.plan_id
    WHERE rpt.fleet_id = p_fleet_id
      AND rpt.task_id = p_task_id
      AND p.status IN ('planned', 'active')
  ) THEN
    RAISE EXCEPTION 'המשימה משויכת לקו חלוקה. יש להתחיל את הנסיעה דרך קו החלוקה';
  END IF;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_match IN v_definition) = 0
     OR length(v_definition) - length(replace(v_definition, v_old_match, '')) <> length(v_old_match)
     OR position('daily_work_plan_tasks' IN lower(v_definition)) > 0 THEN
    RAISE EXCEPTION 'Expected single standalone task status guard was not found, or plan-membership guard already exists; refusing to patch an unexpected function definition';
  END IF;

  v_definition := replace(v_definition, v_old_match, v_new_match);
  EXECUTE v_definition;
END;
$migration$;
