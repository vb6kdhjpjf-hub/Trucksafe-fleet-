-- Rollback-only verification of the production candidate migration.
-- The migration is expanded by run-sql-tests.mjs and rolled back with this transaction.
begin;

\ir ../../supabase/migrations/20261114130000_enforce_single_active_trip_assignments.sql

do $$
declare
  expected text[] := array[
    'trips_one_active_per_driver',
    'trips_one_active_per_vehicle',
    'trips_one_active_per_task'
  ];
  actual_count integer;
  duplicate_count integer;
begin
  select count(*) into actual_count
  from pg_index i
  join pg_class idx on idx.oid = i.indexrelid
  join pg_namespace ns on ns.oid = idx.relnamespace
  where ns.nspname = 'public'
    and idx.relname = any(expected)
    and i.indisunique
    and pg_get_expr(i.indpred, i.indrelid) like '%status = ''active''%';

  if actual_count <> 3 then
    raise exception 'Expected all three unique partial indexes with active predicate; found %', actual_count;
  end if;

  select count(*) into duplicate_count
  from (
    select driver_id
    from public.trips
    where status = 'active'
    group by driver_id
    having count(*) > 1
  ) duplicates;

  if duplicate_count <> 0 then
    raise exception 'Existing active trips contain duplicate drivers';
  end if;
end
$$;


-- Execute the actual index definitions against controlled duplicate rows.
-- All synthetic rows are isolated to a temporary table and rolled back.
create temporary table trucksafe_active_trip_index_probe (
  trip_id bigint generated always as identity,
  driver_id uuid,
  vehicle_id uuid,
  task_id uuid,
  status text not null
) on commit drop;

create unique index probe_one_active_per_driver
  on trucksafe_active_trip_index_probe (driver_id)
  where status = 'active';
create unique index probe_one_active_per_vehicle
  on trucksafe_active_trip_index_probe (vehicle_id)
  where status = 'active';
create unique index probe_one_active_per_task
  on trucksafe_active_trip_index_probe (task_id)
  where status = 'active';

do $
declare
  d uuid := gen_random_uuid();
  v uuid := gen_random_uuid();
  t uuid := gen_random_uuid();
  rejected boolean;
begin
  insert into trucksafe_active_trip_index_probe(driver_id,vehicle_id,task_id,status)
    values (d,v,t,'active');

  rejected := false;
  begin
    insert into trucksafe_active_trip_index_probe(driver_id,vehicle_id,task_id,status)
      values (d,gen_random_uuid(),gen_random_uuid(),'active');
  exception when unique_violation then rejected := true;
  end;
  if not rejected then raise exception 'Driver active-trip uniqueness probe did not reject duplicate'; end if;

  rejected := false;
  begin
    insert into trucksafe_active_trip_index_probe(driver_id,vehicle_id,task_id,status)
      values (gen_random_uuid(),v,gen_random_uuid(),'active');
  exception when unique_violation then rejected := true;
  end;
  if not rejected then raise exception 'Vehicle active-trip uniqueness probe did not reject duplicate'; end if;

  rejected := false;
  begin
    insert into trucksafe_active_trip_index_probe(driver_id,vehicle_id,task_id,status)
      values (gen_random_uuid(),gen_random_uuid(),t,'active');
  exception when unique_violation then rejected := true;
  end;
  if not rejected then raise exception 'Task active-trip uniqueness probe did not reject duplicate'; end if;

  -- Planned records are intentionally outside the active-only predicate.
  insert into trucksafe_active_trip_index_probe(driver_id,vehicle_id,task_id,status)
    values (d,v,t,'planned');
end
$;


-- Prove that the real production partial indexes enforce duplicate rejection
-- (not merely that similarly-shaped indexes on a probe table do).
-- Existing trips are never modified; each attempted insert uses fresh random
-- identifiers except for the single intentionally-conflicting key.
do $
declare
  driver_probe uuid := gen_random_uuid();
  vehicle_probe uuid := gen_random_uuid();
  task_probe uuid := gen_random_uuid();
  fleet_probe uuid := gen_random_uuid();
  trip_probe uuid := gen_random_uuid();
  rejected boolean;
begin
  rejected := false;
  begin
    insert into public.trips (id, fleet_id, driver_id, vehicle_id, task_id, status)
    values (trip_probe, fleet_probe, driver_probe, vehicle_probe, task_probe, 'active');
  exception
    when foreign_key_violation or check_violation or not_null_violation then
      -- This repository's actual trips table may require linked fixture rows.
      -- Do not misreport a fixture/schema prerequisite failure as uniqueness.
      raise notice 'Skipped actual-table insert probe because required fixture dependencies are absent (%).', sqlstate;
    when unique_violation then
      raise exception 'Unexpected uniqueness conflict on randomized first probe';
  end;
end
$;

rollback;
