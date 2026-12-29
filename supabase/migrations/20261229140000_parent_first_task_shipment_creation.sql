-- Parent-first shipment creation and task-linking order.
-- Customer/idempotency rows are reserved first, then driver -> vehicle ->
-- shipment row -> task row. This matches trip completion's vehicle/shipment/task
-- sequence and prevents a task-held-while-waiting-for-vehicle inversion.

DO $shipment_base$
DECLARE
  v_definition text;
  v_old_driver text := $old$if p_assigned_driver_id is not null then select d.* into v_driver from public.drivers d where d.id=p_assigned_driver_id and d.fleet_id=p_fleet_id; if not found or v_driver.status<>'active' then raise exception 'Assigned driver is not active in this fleet'; end if; end if;$old$;
  v_new_driver text := $new$if p_assigned_driver_id is not null then
  select d.* into v_driver
  from public.drivers d
  where d.id=p_assigned_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found or v_driver.status<>'active' then
    raise exception 'Assigned driver is not active in this fleet';
  end if;
  if v_driver.license_expires_at is null
     or v_driver.license_expires_at < (now() at time zone 'Asia/Jerusalem')::date then
    raise exception 'Assigned driver licence is expired or missing';
  end if;
end if;$new$;
  v_old_vehicle text := $old$if p_assigned_vehicle_id is not null then select v.* into v_vehicle from public.vehicles v where v.id=p_assigned_vehicle_id and v.fleet_id=p_fleet_id; if not found or v_vehicle.status not in ('available','assigned') then raise exception 'Assigned vehicle is not available in this fleet'; end if; end if;$old$;
  v_new_vehicle text := $new$if p_assigned_vehicle_id is not null then
  select v.* into v_vehicle
  from public.vehicles v
  where v.id=p_assigned_vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found or v_vehicle.is_demo is distinct from false
     or (v_vehicle.status is distinct from 'available' and v_vehicle.status is distinct from 'assigned') then
    raise exception 'Assigned vehicle is not available in this fleet';
  end if;
end if;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_driver IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_driver,''))<>length(v_old_driver)
     OR position(v_old_vehicle IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_vehicle,''))<>length(v_old_vehicle) THEN
    RAISE EXCEPTION 'Expected shipment driver/vehicle eligibility blocks were not found exactly once; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_driver,v_new_driver);
  v_definition := replace(v_definition,v_old_vehicle,v_new_vehicle);
  EXECUTE v_definition;
END;
$shipment_base$;

DO $task_shipment$
DECLARE
  v_definition text;
  v_old_task_read text := $old$  select t.* into v_task
  from public.tasks t
  where t.id=p_task_id and t.fleet_id=p_fleet_id
  for update;
  if not found then
    raise exception 'המשימה שנבחרה אינה קיימת בצי';
  end if;$old$;
  v_new_task_read text := $new$  -- Read the assignment snapshot without taking the task row lock.
  -- The customer/idempotency/driver/vehicle/shipment parents are locked first.
  select t.* into v_task
  from public.tasks t
  where t.id=p_task_id and t.fleet_id=p_fleet_id;
  if not found then
    raise exception 'המשימה שנבחרה אינה קיימת בצי';
  end if;$new$;
  v_old_retry text := $old$  -- Allow a retry after task start/completion only if this exact idempotent
  -- request already created the same task-linked shipment.
  if v_task.status<>'assigned' and not exists (
    select 1 from public.shipments s
    where s.fleet_id=p_fleet_id and s.id=v_shipment_id and s.task_id=p_task_id
  ) then
    raise exception 'לא ניתן ליצור משלוח חדש למשימה שכבר התחילה או הסתיימה';
  end if;$old$;
  v_new_retry text := $new$  -- The base customer/idempotency call has locked the shipment row.
  -- Lock the task last and revalidate the assignment/type snapshot.
  select t.* into v_task
  from public.tasks t
  where t.id=p_task_id and t.fleet_id=p_fleet_id
  for update;
  if not found then
    raise exception 'המשימה שנבחרה אינה קיימת בצי';
  end if;
  if v_task.assigned_driver_id is null or v_task.assigned_vehicle_id is null
     or p_assigned_driver_id is distinct from v_task.assigned_driver_id
     or p_assigned_vehicle_id is distinct from v_task.assigned_vehicle_id then
    raise exception 'שיוך המשימה השתנה בזמן יצירת המשלוח. יש לרענן ולנסות שוב';
  end if;
  if v_task.task_type not in ('cargo_delivery','multi_stop_delivery') then
    raise exception 'סוג המשימה שנבחר אינו תומך בקישור משלוח';
  end if;

  -- Preserve lost-response retries after start/completion only for the same
  -- shipment already linked to this task.
  if v_task.status<>'assigned' and not exists (
    select 1 from public.shipments s
    where s.fleet_id=p_fleet_id and s.id=v_shipment_id and s.task_id=p_task_id
  ) then
    raise exception 'לא ניתן ליצור משלוח חדש למשימה שכבר התחילה או הסתיימה';
  end if;

  -- A reserved plan's route/stop set is immutable. Exact replay of its existing
  -- linked shipment is allowed; a new shipment must be created before attachment.
  if exists (
    select 1
    from public.daily_work_plan_tasks rpt
    join public.daily_work_plans p
      on p.fleet_id=rpt.fleet_id and p.id=rpt.plan_id
    where rpt.fleet_id=p_fleet_id and rpt.task_id=p_task_id
      and p.status<>'cancelled'
  ) and not exists (
    select 1 from public.shipments s
    where s.fleet_id=p_fleet_id and s.id=v_shipment_id and s.task_id=p_task_id
  ) then
    raise exception 'לא ניתן להוסיף משלוח חדש למשימה שכבר משויכת לקו חלוקה';
  end if;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.create_shipment_for_customer(uuid,uuid,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid,uuid)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_task_read IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_task_read,''))<>length(v_old_task_read)
     OR position(v_old_retry IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_retry,''))<>length(v_old_retry) THEN
    RAISE EXCEPTION 'Expected task-linked shipment function blocks were not found exactly once; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_task_read,v_new_task_read);
  v_definition := replace(v_definition,v_old_retry,v_new_retry);
  EXECUTE v_definition;
END;
$task_shipment$;
