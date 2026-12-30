-- Exact retries of a committed physical load operation return the original ledger result.
-- A reused event key with a changed actor, stop, or measurement payload is rejected.
create or replace function public.record_daily_load_operation(
  p_fleet_id uuid,
  p_plan_id uuid,
  p_stop_id uuid,
  p_event_key uuid,
  p_operation_kind text,
  p_quantity_kg bigint,
  p_measured_gross_weight_kg bigint,
  p_measured_heaviest_axle_kg bigint,
  p_measured_at timestamptz,
  p_measurement_source text,
  p_measurement_reference text,
  p_expected_revision integer
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_plan public.daily_work_plans%rowtype;
  v_stop public.daily_work_stops%rowtype;
  v_event public.daily_load_events%rowtype;
  v_expected_gross bigint;
  v_next_revision integer;
  v_actor uuid := auth.uid();
  v_is_manager boolean;
  v_vehicle public.vehicles%rowtype;
  v_assigned_driver_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_event_key is null or p_stop_id is null or p_plan_id is null or p_fleet_id is null then
    raise exception 'Missing daily load operation identifiers';
  end if;
  if p_expected_revision is null or p_expected_revision < 0 then
    raise exception 'Invalid expected load revision';
  end if;
  if p_operation_kind is null or p_operation_kind not in ('load','unload') or p_quantity_kg is null or p_quantity_kg <= 0 then
    raise exception 'Invalid loading or unloading quantity';
  end if;
  if p_measurement_source is null or p_measurement_source not in ('weighbridge_ticket','certified_onboard_scale')
     or p_measurement_reference is null or length(btrim(p_measurement_reference)) = 0
     or p_measured_at is null
     or p_measured_gross_weight_kg is null or p_measured_heaviest_axle_kg is null then
    raise exception 'A recent, referenced gross and axle measurement is required';
  end if;

  v_is_manager := private.has_fleet_role(
    p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]
  );

  select p.driver_id into v_assigned_driver_id
  from public.daily_work_plans as p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;
  if not found then raise exception 'Daily work plan not found in this fleet'; end if;

  if not v_is_manager then
    perform 1 from public.drivers d
    where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for update;
    if not found then raise exception 'Only the active assigned driver or an authorized fleet manager may record this stop'; end if;
  end if;

  select * into v_plan
  from public.daily_work_plans as p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;

  if not found or v_plan.driver_id is distinct from v_assigned_driver_id then
    raise exception 'Daily work plan assignment changed; retry the operation';
  end if;
  if not v_is_manager and not private.is_active_assigned_fleet_driver(p_fleet_id,v_plan.driver_id) then
    raise exception 'Only the active assigned driver or an authorized fleet manager may record this stop';
  end if;

  -- The plan lock serializes all operations for this run. Resolve a committed
  -- event before checking current plan revision/status or mutable vehicle data:
  -- a lost HTTP response must not turn a successful write into a false failure.
  select e.* into v_event
  from public.daily_load_events as e
  where e.fleet_id=p_fleet_id and e.plan_id=p_plan_id and e.event_key=p_event_key
  for update;

  if found then
    if v_event.performed_by is distinct from v_actor
       or v_event.stop_id is distinct from p_stop_id
       or v_event.operation_kind is distinct from p_operation_kind
       or v_event.quantity_kg is distinct from p_quantity_kg
       or v_event.resulting_gross_weight_kg is distinct from p_measured_gross_weight_kg
       or v_event.resulting_heaviest_axle_kg is distinct from p_measured_heaviest_axle_kg
       or v_event.measured_at is distinct from p_measured_at
       or v_event.measurement_source is distinct from p_measurement_source
       or v_event.measurement_reference is distinct from btrim(p_measurement_reference)
       or v_event.revision is distinct from p_expected_revision + 1 then
      raise exception 'Load operation idempotency key was reused with a different actor or payload'
        using errcode='23505';
    end if;

    return jsonb_build_object(
      'plan_id',p_plan_id,
      'stop_id',v_event.stop_id,
      'load_revision',v_event.revision,
      'current_gross_weight_kg',v_event.resulting_gross_weight_kg,
      'current_heaviest_axle_kg',v_event.resulting_heaviest_axle_kg,
      'replayed',true
    );
  end if;

  -- Freshness is enforced for new writes only. An exact retry may legitimately
  -- arrive after the original measurement is older than the 24-hour intake window.
  if p_measured_at > now() + interval '5 minutes'
     or p_measured_at < now() - interval '24 hours' then
    raise exception 'A recent measurement is required for a new load operation';
  end if;

  if v_plan.status <> 'active' then raise exception 'Daily work plan is not active'; end if;
  select * into v_vehicle from public.vehicles as v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found or v_vehicle.registration_verification_status is distinct from 'verified'
     or v_vehicle.empty_weight_kg is distinct from v_plan.tare_weight_kg
     or v_vehicle.gross_weight_kg is distinct from v_plan.registered_gross_limit_kg
     or v_vehicle.weight_per_axle_kg is distinct from v_plan.registered_axle_limit_kg then
    raise exception 'Vehicle registration or verified weight profile changed; stop load updates until re-verification';
  end if;

  if v_plan.load_revision <> p_expected_revision then raise exception 'Stale load revision'; end if;

  select * into v_stop
  from public.daily_work_stops as s
  where s.id=p_stop_id and s.fleet_id=p_fleet_id and s.plan_id=p_plan_id
  for update;
  if not found then raise exception 'Stop not found in this daily work plan'; end if;
  if v_stop.status <> 'pending' then raise exception 'Stop is already completed or unavailable'; end if;
  if v_stop.operation_kind <> p_operation_kind then raise exception 'Operation does not match the planned stop'; end if;
  if p_quantity_kg > v_stop.planned_quantity_kg then raise exception 'Actual quantity exceeds the planned stop quantity'; end if;

  v_expected_gross := v_plan.current_gross_weight_kg
    + case when p_operation_kind='load' then p_quantity_kg else -p_quantity_kg end;

  if v_expected_gross < v_plan.tare_weight_kg then raise exception 'Unloading exceeds the remaining cargo'; end if;
  if v_expected_gross > v_plan.registered_gross_limit_kg then raise exception 'Registered gross weight limit exceeded'; end if;
  if p_measured_gross_weight_kg <> v_expected_gross then raise exception 'Measured gross weight does not match the declared operation'; end if;
  if p_measured_heaviest_axle_kg <= 0
     or p_measured_heaviest_axle_kg > p_measured_gross_weight_kg
     or p_measured_heaviest_axle_kg > v_plan.registered_axle_limit_kg then
    raise exception 'Measured axle load exceeds the registered axle limit';
  end if;

  v_next_revision := v_plan.load_revision + 1;

  insert into public.daily_load_events(
    fleet_id,plan_id,stop_id,event_key,operation_kind,quantity_kg,
    previous_gross_weight_kg,resulting_gross_weight_kg,resulting_heaviest_axle_kg,
    measured_at,measurement_source,measurement_reference,revision,performed_by
  ) values (
    p_fleet_id,p_plan_id,p_stop_id,p_event_key,p_operation_kind,p_quantity_kg,
    v_plan.current_gross_weight_kg,p_measured_gross_weight_kg,p_measured_heaviest_axle_kg,
    p_measured_at,p_measurement_source,btrim(p_measurement_reference),v_next_revision,v_actor
  );

  update public.daily_work_plans as p
  set current_gross_weight_kg=p_measured_gross_weight_kg,
      current_heaviest_axle_kg=p_measured_heaviest_axle_kg,
      load_revision=v_next_revision,
      measurement_at=p_measured_at,
      measurement_source=p_measurement_source,
      measurement_reference=btrim(p_measurement_reference),
      updated_at=now()
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;

  update public.daily_work_stops as s
  set status='completed',actual_quantity_kg=p_quantity_kg,completed_at=now(),updated_at=now()
  where s.id=p_stop_id and s.fleet_id=p_fleet_id;

  return jsonb_build_object(
    'plan_id',p_plan_id,
    'stop_id',p_stop_id,
    'load_revision',v_next_revision,
    'current_gross_weight_kg',p_measured_gross_weight_kg,
    'current_heaviest_axle_kg',p_measured_heaviest_axle_kg,
    'replayed',false
  );
end;
$function$;

revoke all on function public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer) from public, anon;
grant execute on function public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer) to authenticated;
