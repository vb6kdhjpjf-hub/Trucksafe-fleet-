-- Durable idempotency for shipment and daily work plan creation.
-- The original create functions remain as internal implementation entry points;
-- browser clients must use the keyed wrappers below.

create table private.create_request_idempotency (
  fleet_id uuid not null references public.fleets(id) on delete cascade,
  operation text not null check (operation in ('create_shipment','create_daily_work_plan')),
  idempotency_key uuid not null,
  actor_id uuid not null references auth.users(id) on delete cascade,
  request_hash bytea not null check (octet_length(request_hash) = 32),
  result_id uuid,
  created_at timestamptz not null default now(),
  constraint create_request_idempotency_pkey
    primary key (fleet_id, operation, idempotency_key)
);

alter table private.create_request_idempotency enable row level security;
alter table private.create_request_idempotency force row level security;
revoke all on table private.create_request_idempotency from public, anon, authenticated, service_role;

create or replace function public.create_shipment(
  p_fleet_id uuid,
  p_customer_name text,
  p_customer_reference text,
  p_delivery_reference text,
  p_scheduled_at timestamptz,
  p_assigned_driver_id uuid,
  p_assigned_vehicle_id uuid,
  p_notes text,
  p_lines jsonb,
  p_stops jsonb,
  p_idempotency_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_request_hash bytea;
  v_existing_actor uuid;
  v_existing_hash bytea;
  v_result_id uuid;
  v_inserted integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may create shipments';
  end if;
  if p_idempotency_key is null then
    raise exception 'An idempotency key is required';
  end if;

  v_request_hash := extensions.digest(convert_to(jsonb_build_object(
    'p_fleet_id',p_fleet_id,
    'p_customer_name',p_customer_name,
    'p_customer_reference',p_customer_reference,
    'p_delivery_reference',p_delivery_reference,
    'p_scheduled_at',p_scheduled_at,
    'p_assigned_driver_id',p_assigned_driver_id,
    'p_assigned_vehicle_id',p_assigned_vehicle_id,
    'p_notes',p_notes,
    'p_lines',p_lines,
    'p_stops',p_stops
  )::text,'UTF8'),'sha256');

  insert into private.create_request_idempotency(
    fleet_id,operation,idempotency_key,actor_id,request_hash
  ) values (
    p_fleet_id,'create_shipment',p_idempotency_key,v_actor,v_request_hash
  )
  on conflict (fleet_id,operation,idempotency_key) do nothing;
  get diagnostics v_inserted = row_count;

  if v_inserted = 0 then
    select r.actor_id,r.request_hash,r.result_id
      into v_existing_actor,v_existing_hash,v_result_id
    from private.create_request_idempotency r
    where r.fleet_id=p_fleet_id
      and r.operation='create_shipment'
      and r.idempotency_key=p_idempotency_key
    for update;

    if not found then raise exception 'Idempotency record could not be resolved; retry the request'; end if;
    if v_existing_actor is distinct from v_actor then
      raise exception 'Idempotency key belongs to a different user';
    end if;
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used with a different request';
    end if;
    if v_result_id is null then
      raise exception 'Idempotency request is incomplete; retry the request';
    end if;
    return v_result_id;
  end if;

  v_result_id := public.create_shipment(
    p_fleet_id,p_customer_name,p_customer_reference,p_delivery_reference,
    p_scheduled_at,p_assigned_driver_id,p_assigned_vehicle_id,p_notes,p_lines,p_stops
  );

  update private.create_request_idempotency
  set result_id=v_result_id
  where fleet_id=p_fleet_id
    and operation='create_shipment'
    and idempotency_key=p_idempotency_key
    and actor_id=v_actor;

  return v_result_id;
end;
$function$;

create or replace function public.create_daily_work_plan(
  p_fleet_id uuid,
  p_work_date date,
  p_driver_id uuid,
  p_vehicle_id uuid,
  p_tare_weight_kg bigint,
  p_registered_gross_limit_kg bigint,
  p_registered_axle_limit_kg bigint,
  p_initial_gross_weight_kg bigint,
  p_initial_heaviest_axle_kg bigint,
  p_measurement_at timestamptz,
  p_measurement_source text,
  p_measurement_reference text,
  p_stops jsonb,
  p_idempotency_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_request_hash bytea;
  v_existing_actor uuid;
  v_existing_hash bytea;
  v_result_id uuid;
  v_inserted integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized fleet manager may create a daily work plan';
  end if;
  if p_idempotency_key is null then
    raise exception 'An idempotency key is required';
  end if;

  v_request_hash := extensions.digest(convert_to(jsonb_build_object(
    'p_fleet_id',p_fleet_id,
    'p_work_date',p_work_date,
    'p_driver_id',p_driver_id,
    'p_vehicle_id',p_vehicle_id,
    'p_tare_weight_kg',p_tare_weight_kg,
    'p_registered_gross_limit_kg',p_registered_gross_limit_kg,
    'p_registered_axle_limit_kg',p_registered_axle_limit_kg,
    'p_initial_gross_weight_kg',p_initial_gross_weight_kg,
    'p_initial_heaviest_axle_kg',p_initial_heaviest_axle_kg,
    'p_measurement_at',p_measurement_at,
    'p_measurement_source',p_measurement_source,
    'p_measurement_reference',p_measurement_reference,
    'p_stops',p_stops
  )::text,'UTF8'),'sha256');

  insert into private.create_request_idempotency(
    fleet_id,operation,idempotency_key,actor_id,request_hash
  ) values (
    p_fleet_id,'create_daily_work_plan',p_idempotency_key,v_actor,v_request_hash
  )
  on conflict (fleet_id,operation,idempotency_key) do nothing;
  get diagnostics v_inserted = row_count;

  if v_inserted = 0 then
    select r.actor_id,r.request_hash,r.result_id
      into v_existing_actor,v_existing_hash,v_result_id
    from private.create_request_idempotency r
    where r.fleet_id=p_fleet_id
      and r.operation='create_daily_work_plan'
      and r.idempotency_key=p_idempotency_key
    for update;

    if not found then raise exception 'Idempotency record could not be resolved; retry the request'; end if;
    if v_existing_actor is distinct from v_actor then
      raise exception 'Idempotency key belongs to a different user';
    end if;
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used with a different request';
    end if;
    if v_result_id is null then
      raise exception 'Idempotency request is incomplete; retry the request';
    end if;
    return v_result_id;
  end if;

  v_result_id := public.create_daily_work_plan(
    p_fleet_id,p_work_date,p_driver_id,p_vehicle_id,
    p_tare_weight_kg,p_registered_gross_limit_kg,p_registered_axle_limit_kg,
    p_initial_gross_weight_kg,p_initial_heaviest_axle_kg,
    p_measurement_at,p_measurement_source,p_measurement_reference,p_stops
  );

  update private.create_request_idempotency
  set result_id=v_result_id
  where fleet_id=p_fleet_id
    and operation='create_daily_work_plan'
    and idempotency_key=p_idempotency_key
    and actor_id=v_actor;

  return v_result_id;
end;
$function$;

-- Browser clients must use the durable keyed entry points. The unkeyed
-- functions are retained for trusted server-side service_role callers only.
revoke all on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)
  from public, anon, authenticated;
grant execute on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)
  to service_role;
revoke all on function public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb)
  from public, anon, authenticated;
grant execute on function public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb)
  to service_role;

revoke all on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid)
  from public, anon;
grant execute on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid)
  to authenticated, service_role;
revoke all on function public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb,uuid)
  from public, anon;
grant execute on function public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb,uuid)
  to authenticated, service_role;

comment on table private.create_request_idempotency is
  'Private durable idempotency ledger for shipment and daily work plan creation; inaccessible to browser roles.';
