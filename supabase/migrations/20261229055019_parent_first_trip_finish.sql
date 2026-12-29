-- Parent-first lock order for trip completion:
-- driver -> vehicle -> daily plan (if any) -> standalone task (if any)
-- -> shipment evidence -> shipment stops -> attached plan tasks -> trip row.

DO $migration$
DECLARE
  v_definition text;
  v_old_block text := $old$  if v_candidate_task_id is not null then
    perform 1 from public.tasks
    where id=v_candidate_task_id and fleet_id=p_fleet_id for update;
    if not found then raise exception 'המשימה של הנסיעה לא נמצאה בצי'; end if;
  end if;

  select d.* into v_driver from public.drivers d
  where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'הנהג של הנסיעה לא נמצא בצי'; end if;

  if v_candidate_plan_id is not null then
    perform 1 from public.daily_work_plans
    where id=v_candidate_plan_id and fleet_id=p_fleet_id for update;
    if not found then raise exception 'תוכנית החלוקה של הנסיעה לא נמצאה בצי'; end if;
  end if;

  perform 1 from public.vehicles
  where id=v_candidate_vehicle_id and fleet_id=p_fleet_id for update;
  if not found then raise exception 'הרכב של הנסיעה לא נמצא בצי'; end if;$old$;
  v_new_block text := $new$  select d.* into v_driver from public.drivers d
  where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'הנהג של הנסיעה לא נמצא בצי'; end if;

  -- Lock the vehicle before any task, shipment or stop row.
  perform 1 from public.vehicles
  where id=v_candidate_vehicle_id and fleet_id=p_fleet_id for update;
  if not found then raise exception 'הרכב של הנסיעה לא נמצא בצי'; end if;

  if v_candidate_plan_id is not null then
    perform 1 from public.daily_work_plans
    where id=v_candidate_plan_id and fleet_id=p_fleet_id for update;
    if not found then raise exception 'תוכנית החלוקה של הנסיעה לא נמצאה בצי'; end if;
  end if;

  if v_candidate_task_id is not null then
    perform 1 from public.tasks
    where id=v_candidate_task_id and fleet_id=p_fleet_id for update;
    if not found then raise exception 'המשימה של הנסיעה לא נמצאה בצי'; end if;
  end if;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.finish_trip(uuid,uuid)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_block IN v_definition) = 0
     OR length(v_definition) - length(replace(v_definition,v_old_block,'')) <> length(v_old_block) THEN
    RAISE EXCEPTION 'Expected trip-finish lock block was not found exactly once; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_block,v_new_block);
  EXECUTE v_definition;
END;
$migration$;
