#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP TABLE IF EXISTS public.daily_work_plan_tasks CASCADE;
DROP TABLE IF EXISTS public.daily_work_stop_shipment_stops CASCADE;
DROP TABLE IF EXISTS public.daily_work_stops CASCADE;
DROP TABLE IF EXISTS public.shipment_stops CASCADE;
DROP TABLE IF EXISTS public.shipments CASCADE;
DROP TABLE IF EXISTS public.tasks CASCADE;
DROP TABLE IF EXISTS public.daily_work_plans CASCADE;
DROP TABLE IF EXISTS public.drivers CASCADE;
DROP TABLE IF EXISTS public.vehicles CASCADE;
DROP SCHEMA IF EXISTS private CASCADE;
DROP SCHEMA IF EXISTS auth CASCADE;

CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS
  $$ SELECT '11111111-1111-1111-1111-111111111111'::uuid $$;
CREATE FUNCTION private.has_fleet_role(uuid,text[]) RETURNS boolean
  LANGUAGE sql STABLE AS $$ SELECT true $$;

CREATE TABLE public.drivers(id uuid PRIMARY KEY, fleet_id uuid NOT NULL);
CREATE TABLE public.vehicles(id uuid PRIMARY KEY, fleet_id uuid NOT NULL);
CREATE TABLE public.daily_work_plans(
  id uuid PRIMARY KEY, fleet_id uuid NOT NULL, status text NOT NULL,
  driver_id uuid NOT NULL, vehicle_id uuid NOT NULL
);
CREATE TABLE public.tasks(
  id uuid PRIMARY KEY, fleet_id uuid NOT NULL, task_type text NOT NULL,
  status text NOT NULL, assigned_driver_id uuid NOT NULL, assigned_vehicle_id uuid NOT NULL
);
CREATE TABLE public.daily_work_plan_tasks(
  fleet_id uuid NOT NULL, plan_id uuid NOT NULL, task_id uuid NOT NULL, added_by uuid NOT NULL,
  UNIQUE(fleet_id,plan_id,task_id)
);
CREATE TABLE public.shipments(
  id uuid PRIMARY KEY, fleet_id uuid NOT NULL, task_id uuid NOT NULL, status text NOT NULL,
  customer_id uuid NOT NULL, assigned_driver_id uuid NOT NULL, assigned_vehicle_id uuid NOT NULL
);
CREATE TABLE public.shipment_stops(
  id uuid PRIMARY KEY, fleet_id uuid NOT NULL, shipment_id uuid NOT NULL,
  stop_type text NOT NULL, status text NOT NULL
);
CREATE TABLE public.daily_work_stops(
  id uuid PRIMARY KEY, fleet_id uuid NOT NULL, plan_id uuid NOT NULL
);
CREATE TABLE public.daily_work_stop_shipment_stops(
  fleet_id uuid NOT NULL, shipment_id uuid NOT NULL, shipment_stop_id uuid NOT NULL,
  daily_work_stop_id uuid NOT NULL
);

CREATE FUNCTION public.attach_daily_work_plan_tasks(p_fleet_id uuid, p_plan_id uuid, p_task_ids uuid[])
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare
  v_actor uuid:=auth.uid();
  v_plan public.daily_work_plans%rowtype;
  v_task public.tasks%rowtype;
  v_task_id uuid;
  v_count integer:=0;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may add tasks to a daily route';
  end if;
  if p_task_ids is null or cardinality(p_task_ids) not between 1 and 30
     or exists(select 1 from unnest(p_task_ids) as input(task_id) where task_id is null)
     or cardinality(p_task_ids)<>(select count(distinct task_id) from unnest(p_task_ids) as input(task_id)) then
    raise exception 'Provide between 1 and 30 unique task identifiers';
  end if;
  select p.* into v_plan from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id for update;
  if not found or v_plan.status<>'planned' then raise exception 'Tasks can only be added to a planned daily route'; end if;

  foreach v_task_id in array p_task_ids loop
    select t.* into v_task from public.tasks t
    where t.id=v_task_id and t.fleet_id=p_fleet_id for update;
    if not found then raise exception 'A selected task does not belong to this fleet'; end if;
    if v_task.task_type not in ('cargo_delivery','multi_stop_delivery')
       or v_task.status is distinct from 'assigned'
       or v_task.assigned_driver_id is distinct from v_plan.driver_id
       or v_task.assigned_vehicle_id is distinct from v_plan.vehicle_id then
      raise exception 'Every task must be an assigned delivery task for this route driver and vehicle';
    end if;
    if exists (
      select 1 from public.daily_work_plan_tasks rpt
      join public.daily_work_plans p on p.fleet_id=rpt.fleet_id and p.id=rpt.plan_id
      where rpt.fleet_id=p_fleet_id and rpt.task_id=v_task_id
        and p.status in ('planned','active') and p.id<>p_plan_id
    ) then raise exception 'A selected task is already attached to another open daily route'; end if;
    if not exists(select 1 from public.shipments s where s.fleet_id=p_fleet_id and s.task_id=v_task_id) then
      raise exception 'A selected task must have at least one linked customer shipment';
    end if;
    if exists (
      select 1 from public.shipments s
      where s.fleet_id=p_fleet_id and s.task_id=v_task_id
        and (s.status not in ('planned','assigned')
          or s.customer_id is null or s.assigned_driver_id is distinct from v_plan.driver_id
          or s.assigned_vehicle_id is distinct from v_plan.vehicle_id
          or not exists(select 1 from public.shipment_stops st where st.fleet_id=s.fleet_id and st.shipment_id=s.id)
          or exists(select 1 from public.shipment_stops st where st.fleet_id=s.fleet_id and st.shipment_id=s.id
            and (st.stop_type is distinct from 'delivery' or st.status is distinct from 'pending')))
    ) then raise exception 'All task shipments must have customer delivery stops assigned to this route driver and vehicle'; end if;
    if exists (
      select 1 from public.shipments s join public.shipment_stops st on st.fleet_id=s.fleet_id and st.shipment_id=s.id
      where s.fleet_id=p_fleet_id and s.task_id=v_task_id
        and not exists (
          select 1 from public.daily_work_stop_shipment_stops a
          join public.daily_work_stops dws on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
          where a.fleet_id=st.fleet_id and a.shipment_id=st.shipment_id and a.shipment_stop_id=st.id and dws.plan_id=p_plan_id
        )
    ) then raise exception 'Attach every customer delivery stop to a physical stop on this route before adding the task'; end if;
    insert into public.daily_work_plan_tasks(fleet_id,plan_id,task_id,added_by)
    values(p_fleet_id,p_plan_id,v_task_id,v_actor) on conflict(fleet_id,plan_id,task_id) do nothing;
    if found then v_count:=v_count+1; end if;
  end loop;
  return v_count;
end;
$function$;
SQL

psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261229055140_parent_first_daily_plan_task_attachment.sql

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $verify$
DECLARE
  v_definition text;
  v_driver integer;
  v_vehicle integer;
  v_plan integer;
  v_task_order integer;
  v_attached integer;
BEGIN
  SELECT pg_get_functiondef('public.attach_daily_work_plan_tasks(uuid,uuid,uuid[])'::regprocedure)
    INTO v_definition;
  v_definition := lower(v_definition);
  v_driver := position('perform 1 from public.drivers d' in v_definition);
  v_vehicle := position('perform 1 from public.vehicles v' in v_definition);
  v_plan := position('select p.* into v_plan from public.daily_work_plans p' in v_definition);
  v_task_order := position('order by input.task_id' in v_definition);
  IF v_driver=0 OR v_vehicle<=v_driver OR v_plan<=v_vehicle OR v_task_order<=v_plan
     OR position('foreach v_task_id in array p_task_ids' in v_definition)>0 THEN
    RAISE EXCEPTION 'Daily-plan task attachment function did not receive expected parent-first sorted lock protocol (driver %, vehicle %, plan %, task %, foreach %)', v_driver, v_vehicle, v_plan, v_task_order, position('foreach v_task_id in array p_task_ids' in v_definition);
  END IF;
END;
$verify$;

INSERT INTO public.drivers VALUES
 ('22222222-2222-2222-2222-222222222222','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
INSERT INTO public.vehicles VALUES
 ('33333333-3333-3333-3333-333333333333','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
INSERT INTO public.daily_work_plans VALUES
 ('44444444-4444-4444-4444-444444444444','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','planned',
  '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333');
INSERT INTO public.tasks VALUES
 ('55555555-5555-5555-5555-555555555555','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','cargo_delivery','assigned',
  '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333'),
 ('66666666-6666-6666-6666-666666666666','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','multi_stop_delivery','assigned',
  '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333');
INSERT INTO public.shipments VALUES
 ('77777777-7777-7777-7777-777777777777','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','55555555-5555-5555-5555-555555555555','planned',
  'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333'),
 ('88888888-8888-8888-8888-888888888888','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','66666666-6666-6666-6666-666666666666','assigned',
  'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333');
INSERT INTO public.shipment_stops VALUES
 ('99999999-9999-9999-9999-999999999999','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','77777777-7777-7777-7777-777777777777','delivery','pending'),
 ('abababab-abab-abab-abab-abababababab','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','88888888-8888-8888-8888-888888888888','delivery','pending');
INSERT INTO public.daily_work_stops VALUES
 ('cdcdcdcd-cdcd-cdcd-cdcd-cdcdcdcdcdcd','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','44444444-4444-4444-4444-444444444444');
INSERT INTO public.daily_work_stop_shipment_stops VALUES
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','77777777-7777-7777-7777-777777777777','99999999-9999-9999-9999-999999999999','cdcdcdcd-cdcd-cdcd-cdcd-cdcdcdcdcdcd'),
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','88888888-8888-8888-8888-888888888888','abababab-abab-abab-abab-abababababab','cdcdcdcd-cdcd-cdcd-cdcd-cdcdcdcdcdcd');

DO $assert$
DECLARE
  v_attached integer;
  v_count integer;
BEGIN
  SELECT public.attach_daily_work_plan_tasks(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '44444444-4444-4444-4444-444444444444',
    ARRAY[
      '66666666-6666-6666-6666-666666666666'::uuid,
      '55555555-5555-5555-5555-555555555555'::uuid
    ]
  ) INTO v_attached;
  SELECT count(*) INTO v_count FROM public.daily_work_plan_tasks;
  IF v_attached<>2 OR v_count<>2 THEN
    RAISE EXCEPTION 'Expected both tasks to attach exactly once; attached %, stored %',v_attached,v_count;
  END IF;
END;
$assert$;

DROP TABLE public.daily_work_plan_tasks;
DROP TABLE public.daily_work_stop_shipment_stops;
DROP TABLE public.daily_work_stops;
DROP TABLE public.shipment_stops;
DROP TABLE public.shipments;
DROP TABLE public.tasks;
DROP TABLE public.daily_work_plans;
DROP TABLE public.drivers;
DROP TABLE public.vehicles;
DROP FUNCTION public.attach_daily_work_plan_tasks(uuid,uuid,uuid[]);
DROP SCHEMA private CASCADE;
DROP SCHEMA auth CASCADE;
SQL

echo "Daily-plan task attachment migration fixture and RPC smoke test passed."
