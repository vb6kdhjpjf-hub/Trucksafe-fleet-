\set ON_ERROR_STOP on
begin;
create extension if not exists pgcrypto;
create schema if not exists auth;
create schema if not exists private;
do $roles$
begin
  if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
end
$roles$;

create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;

create table public.drivers(
  id uuid primary key,
  fleet_id uuid not null,
  user_id uuid not null,
  status text not null
);
create table public.vehicles(
  id uuid primary key,
  fleet_id uuid not null,
  registration_verification_status text not null,
  empty_weight_kg bigint not null,
  gross_weight_kg bigint not null,
  weight_per_axle_kg bigint not null
);
create table public.daily_work_plans(
  id uuid primary key,
  fleet_id uuid not null,
  driver_id uuid not null,
  vehicle_id uuid not null,
  status text not null,
  load_revision integer not null,
  current_gross_weight_kg bigint not null,
  current_heaviest_axle_kg bigint,
  tare_weight_kg bigint not null,
  registered_gross_limit_kg bigint not null,
  registered_axle_limit_kg bigint not null,
  measurement_at timestamptz,
  measurement_source text,
  measurement_reference text,
  updated_at timestamptz
);
create table public.daily_work_stops(
  id uuid primary key,
  fleet_id uuid not null,
  plan_id uuid not null,
  status text not null,
  operation_kind text not null,
  planned_quantity_kg bigint not null,
  actual_quantity_kg bigint,
  completed_at timestamptz,
  updated_at timestamptz
);
create table public.daily_load_events(
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  plan_id uuid not null,
  stop_id uuid not null,
  event_key uuid not null,
  operation_kind text not null,
  quantity_kg bigint not null,
  previous_gross_weight_kg bigint not null,
  resulting_gross_weight_kg bigint not null,
  resulting_heaviest_axle_kg bigint not null,
  measured_at timestamptz not null,
  measurement_source text not null,
  measurement_reference text not null,
  revision integer not null,
  performed_by uuid not null,
  unique(plan_id,event_key),
  unique(plan_id,revision)
);

create or replace function private.has_fleet_role(p_fleet_id uuid,p_roles text[])
returns boolean language sql stable
as $$ select auth.uid()='22000000-0000-4000-8000-000000000002'::uuid and 'owner'=any(p_roles) $$;
create or replace function private.is_active_assigned_fleet_driver(p_fleet_id uuid,p_driver_id uuid)
returns boolean language sql stable
as $$ select exists(select 1 from public.drivers d where d.id=p_driver_id and d.fleet_id=p_fleet_id and d.user_id=auth.uid() and d.status='active') $$;

\ir ../../supabase/migrations/20261230120000_replay_daily_load_operation_idempotency.sql

do $test$
declare
  v_fleet uuid := '22000000-0000-4000-8000-000000000001';
  v_driver uuid := '22000000-0000-4000-8000-000000000003';
  v_driver_user uuid := '22000000-0000-4000-8000-000000000004';
  v_owner_user uuid := '22000000-0000-4000-8000-000000000002';
  v_vehicle uuid := '22000000-0000-4000-8000-000000000005';
  v_plan uuid := '22000000-0000-4000-8000-000000000006';
  v_stop uuid := '22000000-0000-4000-8000-000000000007';
  v_event uuid := '22000000-0000-4000-8000-000000000008';
  v_measured_at timestamptz := clock_timestamp();
  v_result jsonb;
  v_rejected boolean := false;
begin
  insert into public.drivers values(v_driver,v_fleet,v_driver_user,'active');
  insert into public.vehicles values(v_vehicle,v_fleet,'verified',9000,26000,10000);
  insert into public.daily_work_plans(
    id,fleet_id,driver_id,vehicle_id,status,load_revision,current_gross_weight_kg,
    current_heaviest_axle_kg,tare_weight_kg,registered_gross_limit_kg,registered_axle_limit_kg
  ) values(v_plan,v_fleet,v_driver,v_vehicle,'active',0,21000,8500,9000,26000,10000);
  insert into public.daily_work_stops(id,fleet_id,plan_id,status,operation_kind,planned_quantity_kg)
  values(v_stop,v_fleet,v_plan,'pending','unload',3000);

  perform set_config('request.jwt.claim.sub',v_driver_user::text,true);
  v_result:=public.record_daily_load_operation(v_fleet,v_plan,v_stop,v_event,'unload',3000,18000,7200,v_measured_at,'weighbridge_ticket','WB-REPLAY-1',0);
  if (v_result->>'load_revision')::integer<>1 or (v_result->>'replayed')::boolean is distinct from false then
    raise exception 'First operation did not create revision one';
  end if;

  -- Simulate a committed event whose HTTP response was lost and is retried
  -- after the intake freshness window and after mutable plan/vehicle state changed.
  update public.daily_load_events set measured_at=v_measured_at-interval '25 hours' where plan_id=v_plan and event_key=v_event;
  update public.daily_work_plans set status='completed' where id=v_plan;
  update public.vehicles set registration_verification_status='pending' where id=v_vehicle;
  v_measured_at:=v_measured_at-interval '25 hours';

  v_result:=public.record_daily_load_operation(v_fleet,v_plan,v_stop,v_event,'unload',3000,18000,7200,v_measured_at,'weighbridge_ticket','WB-REPLAY-1',0);
  if (v_result->>'load_revision')::integer<>1
     or (v_result->>'current_gross_weight_kg')::bigint<>18000
     or (v_result->>'replayed')::boolean is distinct from true then
    raise exception 'Exact retry did not return the original committed result';
  end if;

  begin
    perform public.record_daily_load_operation(v_fleet,v_plan,v_stop,v_event,'unload',3000,17000,7000,v_measured_at,'weighbridge_ticket','WB-CHANGED',0);
  exception when unique_violation then
    v_rejected:=true;
  end;
  if not v_rejected then raise exception 'Changed measurement payload reused an existing event key'; end if;

  perform set_config('request.jwt.claim.sub',v_owner_user::text,true);
  v_rejected:=false;
  begin
    perform public.record_daily_load_operation(v_fleet,v_plan,v_stop,v_event,'unload',3000,18000,7200,v_measured_at,'weighbridge_ticket','WB-REPLAY-1',0);
  exception when unique_violation then
    v_rejected:=true;
  end;
  if not v_rejected then raise exception 'A different actor replayed another actor''s load event'; end if;

  if (select count(*) from public.daily_load_events where plan_id=v_plan and event_key=v_event)<>1 then
    raise exception 'Retries created duplicate daily load events';
  end if;
  if has_function_privilege('anon','public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)','EXECUTE')
     or not has_function_privilege('authenticated','public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)','EXECUTE') then
    raise exception 'RPC execution grants are not scoped correctly';
  end if;
  raise notice 'PASS: exact retry replay, expired measurement retry, completed-plan retry, changed payload rejection, actor mismatch rejection, one event only, and RPC grants';
end
$test$;
rollback;
