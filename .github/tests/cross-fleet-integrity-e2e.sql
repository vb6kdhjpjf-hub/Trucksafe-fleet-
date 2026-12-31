-- Rollback-only cross-fleet integrity and delete-action tests.
-- Runs only against the dedicated TruckSafe Fleet Test database.
-- Fleet-scoped composite foreign keys and maintenance/incident vehicle matching are installed by the Test-only rollout, not replayed here.
BEGIN;


CREATE TEMP TABLE trucksafe_fk_results (
  scenario text PRIMARY KEY,
  outcome text NOT NULL
) ON COMMIT DROP;

CREATE FUNCTION pg_temp.assert_fk_rejects(statement text, scenario text)
RETURNS void LANGUAGE plpgsql AS $assert_fk$
BEGIN
  EXECUTE statement;
  RAISE EXCEPTION 'Expected foreign-key rejection: %', scenario;
EXCEPTION
  WHEN foreign_key_violation THEN
    INSERT INTO pg_temp.trucksafe_fk_results VALUES (scenario, 'PASS');
    RETURN;
  WHEN SQLSTATE 'P0001' THEN
    -- The trip vehicle guard can reject a cross-fleet vehicle before the
    -- composite FK is evaluated. Accept only that exact integrity guard.
    IF SQLERRM = 'Trip vehicle does not belong to this fleet' THEN
      INSERT INTO pg_temp.trucksafe_fk_results VALUES (scenario, 'PASS');
      RETURN;
    END IF;
    RAISE;
END;
$assert_fk$;

DO $test$
DECLARE
  u_a uuid := 'aa000000-0000-4000-8000-000000000001';
  u_b uuid := 'aa000000-0000-4000-8000-000000000002';
  f_a uuid := 'bb000000-0000-4000-8000-000000000001';
  f_b uuid := 'bb000000-0000-4000-8000-000000000002';
  d_a uuid := 'cc000000-0000-4000-8000-000000000001';
  d_b uuid := 'cc000000-0000-4000-8000-000000000002';
  d_extra uuid := 'cc000000-0000-4000-8000-000000000003';
  v_a uuid := 'dd000000-0000-4000-8000-000000000001';
  v_b uuid := 'dd000000-0000-4000-8000-000000000002';
  v_extra uuid := 'dd000000-0000-4000-8000-000000000003';
  task_a uuid := 'ee000000-0000-4000-8000-000000000001';
  task_b uuid := 'ee000000-0000-4000-8000-000000000002';
  task_extra uuid := 'ee000000-0000-4000-8000-000000000003';
  task_trip_extra uuid := 'ee000000-0000-4000-8000-000000000004';
  trip_a uuid := 'ff000000-0000-4000-8000-000000000001';
  trip_b uuid := 'ff000000-0000-4000-8000-000000000002';
  trip_extra uuid := 'ff000000-0000-4000-8000-000000000003';
  inc_a uuid := '11000000-0000-4000-8000-000000000001';
  inc_b uuid := '11000000-0000-4000-8000-000000000002';
  inc_extra uuid := '11000000-0000-4000-8000-000000000003';
  inc_trip_extra uuid := '11000000-0000-4000-8000-000000000004';
  insp_a uuid := '22000000-0000-4000-8000-000000000001';
  insp_b uuid := '22000000-0000-4000-8000-000000000002';
  insp_extra uuid := '22000000-0000-4000-8000-000000000003';
  mr_a uuid := '33000000-0000-4000-8000-000000000001';
  mr_b uuid := '33000000-0000-4000-8000-000000000002';
  mr_extra uuid := '33000000-0000-4000-8000-000000000003';
  mr_inc_extra uuid := '33000000-0000-4000-8000-000000000004';
  n integer;
BEGIN
  -- Auth identities are provisioned by the SQL runner through Auth Admin API; relational fixtures roll back here.
  -- @auth-fixture u_a fleet-a-fk-test@example.invalid
-- @auth-fixture u_b fleet-b-fk-test@example.invalid

  INSERT INTO public.fleets (id, name, owner_user_id)
  VALUES (f_a, 'FK Test Fleet A', u_a), (f_b, 'FK Test Fleet B', u_b);

  -- The fleet creation trigger creates each owner's membership row.
  -- Reuse those rows for RLS tests rather than inserting duplicate memberships.

  INSERT INTO public.drivers (id, fleet_id, user_id, full_name)
  VALUES
    (d_a, f_a, u_a, 'Synthetic Driver A'),
    (d_b, f_b, u_b, 'Synthetic Driver B'),
    (d_extra, f_a, NULL, 'Synthetic Optional Driver');

  INSERT INTO public.vehicles (id, fleet_id, registration_number, assigned_driver_id)
  VALUES
    (v_a, f_a, 'FKTEST-A-001', d_a),
    (v_b, f_b, 'FKTEST-B-001', d_b),
    (v_extra, f_a, 'FKTEST-A-EXTRA', NULL);

  INSERT INTO public.tasks (id, fleet_id, title, assigned_driver_id, assigned_vehicle_id)
  VALUES
    (task_a, f_a, 'Fleet A task', d_a, v_a),
    (task_b, f_b, 'Fleet B task', d_b, v_b),
    (task_extra, f_a, 'Optional links task', d_extra, v_extra),
    (task_trip_extra, f_a, 'Task deletion behavior', d_a, v_a);

  -- The production trip trigger requires a signed-in actor context.
  PERFORM set_config('request.jwt.claim.sub', u_a::text, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);

  INSERT INTO public.trips (id, fleet_id, task_id, driver_id, vehicle_id)
  VALUES
    (trip_a, f_a, task_a, d_a, v_a),
    (trip_b, f_b, task_b, d_b, v_b),
    (trip_extra, f_a, task_trip_extra, d_a, v_a);

  INSERT INTO public.incidents
    (id, fleet_id, trip_id, driver_id, vehicle_id, incident_type, description)
  VALUES
    (inc_a, f_a, trip_a, d_a, v_a, 'collision', 'Synthetic fleet A incident'),
    (inc_b, f_b, trip_b, d_b, v_b, 'collision', 'Synthetic fleet B incident'),
    (inc_extra, f_a, NULL, d_a, v_a, 'other', 'Incident delete behavior'),
    (inc_trip_extra, f_a, trip_extra, d_a, v_a, 'other', 'Trip delete behavior');

  INSERT INTO public.inspections
    (id, fleet_id, trip_id, vehicle_id, driver_id, checklist, passed)
  VALUES
    (insp_a, f_a, trip_a, v_a, d_a, '{}'::jsonb, true),
    (insp_b, f_b, trip_b, v_b, d_b, '{}'::jsonb, true),
    (insp_extra, f_a, trip_extra, v_a, d_a, '{}'::jsonb, true);

  INSERT INTO public.maintenance_records
    (id, fleet_id, vehicle_id, incident_id, maintenance_type)
  VALUES
    (mr_a, f_a, v_a, inc_a, 'inspection'),
    (mr_b, f_b, v_b, inc_b, 'inspection'),
    (mr_extra, f_a, v_extra, NULL, 'repair'),
    (mr_inc_extra, f_a, v_a, inc_extra, 'repair');

  INSERT INTO public.trip_locations (trip_id, driver_id, latitude, longitude)
  VALUES
    (trip_a, d_a, 32.0001, 34.0001),
    (trip_b, d_b, 32.0002, 34.0002),
    (trip_extra, d_a, 32.0003, 34.0003);

  -- Positive same-fleet references must remain accepted.
  INSERT INTO pg_temp.trucksafe_fk_results VALUES
    ('same-fleet task, trip, incident, inspection and maintenance links', 'PASS'),
    ('trip location matches its trip driver', 'PASS');

  -- Negative cross-fleet references must be rejected by the database itself.
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.vehicles (fleet_id, registration_number, assigned_driver_id) VALUES (%L,%L,%L)', f_a, 'FKTEST-CROSS-VEHICLE', d_b),
    'vehicle assigned driver cannot cross fleets');

  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.tasks (fleet_id,title,assigned_driver_id) VALUES (%L,%L,%L)', f_a, 'bad task driver', d_b),
    'task driver cannot cross fleets');
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.tasks (fleet_id,title,assigned_vehicle_id) VALUES (%L,%L,%L)', f_a, 'bad task vehicle', v_b),
    'task vehicle cannot cross fleets');

  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.trips (fleet_id,driver_id,vehicle_id,task_id) VALUES (%L,%L,%L,%L)', f_a, d_a, v_a, task_b),
    'trip task cannot cross fleets');
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.trips (fleet_id,driver_id,vehicle_id) VALUES (%L,%L,%L)', f_a, d_b, v_a),
    'trip driver cannot cross fleets');
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.trips (fleet_id,driver_id,vehicle_id) VALUES (%L,%L,%L)', f_a, d_a, v_b),
    'trip vehicle cannot cross fleets');

  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.incidents (fleet_id,trip_id,driver_id,vehicle_id,incident_type,description) VALUES (%L,%L,%L,%L,%L,%L)', f_a, trip_b, d_a, v_a, 'other', 'bad trip'),
    'incident trip cannot cross fleets');
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.incidents (fleet_id,driver_id,incident_type,description) VALUES (%L,%L,%L,%L)', f_a, d_b, 'other', 'bad driver'),
    'incident driver cannot cross fleets');
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.incidents (fleet_id,vehicle_id,incident_type,description) VALUES (%L,%L,%L,%L)', f_a, v_b, 'other', 'bad vehicle'),
    'incident vehicle cannot cross fleets');

  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.inspections (fleet_id,trip_id,vehicle_id,driver_id) VALUES (%L,%L,%L,%L)', f_a, trip_b, v_a, d_a),
    'inspection trip cannot cross fleets');
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.inspections (fleet_id,trip_id,vehicle_id,driver_id) VALUES (%L,%L,%L,%L)', f_a, trip_a, v_a, d_b),
    'inspection driver cannot cross fleets');
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.inspections (fleet_id,trip_id,vehicle_id,driver_id) VALUES (%L,%L,%L,%L)', f_a, trip_a, v_b, d_a),
    'inspection vehicle cannot cross fleets');

  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.maintenance_records (fleet_id,vehicle_id,maintenance_type,incident_id) VALUES (%L,%L,%L,%L)', f_a, v_b, 'repair', inc_a),
    'maintenance vehicle cannot cross fleets');
  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.maintenance_records (fleet_id,vehicle_id,maintenance_type,incident_id) VALUES (%L,%L,%L,%L)', f_a, v_a, 'repair', inc_b),
    'maintenance incident cannot cross fleets');

  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.maintenance_records (fleet_id,vehicle_id,maintenance_type,incident_id) VALUES (%L,%L,%L,%L)', f_a, v_extra, 'repair', inc_a),
    'maintenance incident must belong to the same vehicle');

  PERFORM pg_temp.assert_fk_rejects(
    format('INSERT INTO public.trip_locations (trip_id,driver_id,latitude,longitude) VALUES (%L,%L,32.1,34.1)', trip_a, d_b),
    'trip location driver must match trip driver');

  -- ON DELETE SET NULL preserves the owning fleet and only clears the optional reference.
  DELETE FROM public.drivers WHERE id = d_extra;
  SELECT count(*) INTO n FROM public.tasks
    WHERE id = task_extra AND fleet_id = f_a AND assigned_driver_id IS NULL;
  IF n <> 1 THEN RAISE EXCEPTION 'Task driver delete did not null only assigned_driver_id'; END IF;
  INSERT INTO pg_temp.trucksafe_fk_results VALUES ('task driver delete sets optional reference null', 'PASS');

  DELETE FROM public.vehicles WHERE id = v_extra;
  SELECT count(*) INTO n FROM public.tasks
    WHERE id = task_extra AND fleet_id = f_a AND assigned_vehicle_id IS NULL;
  IF n <> 1 THEN RAISE EXCEPTION 'Task vehicle delete did not null only assigned_vehicle_id'; END IF;
  SELECT count(*) INTO n FROM public.maintenance_records WHERE id = mr_extra;
  IF n <> 0 THEN RAISE EXCEPTION 'Vehicle delete did not cascade maintenance record'; END IF;
  INSERT INTO pg_temp.trucksafe_fk_results VALUES ('vehicle delete nulls task link and cascades maintenance', 'PASS');

  DELETE FROM public.incidents WHERE id = inc_extra;
  SELECT count(*) INTO n FROM public.maintenance_records
    WHERE id = mr_inc_extra AND incident_id IS NULL AND fleet_id = f_a;
  IF n <> 1 THEN RAISE EXCEPTION 'Incident delete did not null only incident_id'; END IF;
  INSERT INTO pg_temp.trucksafe_fk_results VALUES ('incident delete sets optional maintenance link null', 'PASS');

  DELETE FROM public.tasks WHERE id = task_trip_extra;
  SELECT count(*) INTO n FROM public.trips
    WHERE id = trip_extra AND task_id IS NULL AND fleet_id = f_a;
  IF n <> 1 THEN RAISE EXCEPTION 'Task delete did not null trip task_id'; END IF;
  INSERT INTO pg_temp.trucksafe_fk_results VALUES ('task delete sets trip task_id null', 'PASS');

  -- Trip deletion clears optional trip references and cascades location history.
  DELETE FROM public.trips WHERE id = trip_extra;
  SELECT count(*) INTO n FROM public.inspections
    WHERE id = insp_extra AND trip_id IS NULL AND fleet_id = f_a;
  IF n <> 1 THEN RAISE EXCEPTION 'Trip delete did not null inspection trip_id'; END IF;
  SELECT count(*) INTO n FROM public.trip_locations WHERE trip_id = trip_extra;
  IF n <> 0 THEN RAISE EXCEPTION 'Trip delete did not cascade trip locations'; END IF;
  SELECT count(*) INTO n FROM public.incidents
    WHERE id = inc_trip_extra AND trip_id IS NULL AND fleet_id = f_a;
  IF n <> 1 THEN RAISE EXCEPTION 'Trip delete did not null incident trip_id'; END IF;
  INSERT INTO pg_temp.trucksafe_fk_results VALUES ('trip delete nulls incident and inspection links and cascades locations', 'PASS');

  -- Driver and vehicle references on active trip/inspection rows remain NO ACTION.
  PERFORM pg_temp.assert_fk_rejects(
    format('DELETE FROM public.drivers WHERE id = %L', d_a),
    'driver delete is blocked while operational references exist');
  PERFORM pg_temp.assert_fk_rejects(
    format('DELETE FROM public.vehicles WHERE id = %L', v_a),
    'vehicle delete is blocked while operational references exist');
END
$test$;

-- Exercise the real PostgreSQL RLS policies as the authenticated role.
-- JWT claim GUCs are synthetic; this is not a signed-token/Supabase Auth E2E.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'aa000000-0000-4000-8000-000000000001', true);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);

DO $rls$
DECLARE
  visible_rows integer;
  changed_rows integer;
BEGIN
  SELECT count(*) INTO visible_rows
  FROM public.vehicles
  WHERE id IN (
    'dd000000-0000-4000-8000-000000000001',
    'dd000000-0000-4000-8000-000000000002'
  );
  IF visible_rows <> 1 THEN
    RAISE EXCEPTION 'RLS failure: Fleet A owner should see only Fleet A vehicle; saw % rows', visible_rows;
  END IF;

  SELECT count(*) INTO visible_rows
  FROM public.tasks
  WHERE id IN (
    'ee000000-0000-4000-8000-000000000001',
    'ee000000-0000-4000-8000-000000000002'
  );
  IF visible_rows <> 1 THEN
    RAISE EXCEPTION 'RLS failure: Fleet A owner should see only Fleet A task; saw % rows', visible_rows;
  END IF;

  SELECT count(*) INTO visible_rows
  FROM public.trips
  WHERE id IN (
    'ff000000-0000-4000-8000-000000000001',
    'ff000000-0000-4000-8000-000000000002'
  );
  IF visible_rows <> 1 THEN
    RAISE EXCEPTION 'RLS failure: Fleet A owner should see only Fleet A trip; saw % rows', visible_rows;
  END IF;

  SELECT count(*) INTO visible_rows
  FROM public.fleet_members
  WHERE fleet_id = 'bb000000-0000-4000-8000-000000000002';
  IF visible_rows <> 0 THEN
    RAISE EXCEPTION 'RLS failure: Fleet A owner can see Fleet B memberships';
  END IF;

  UPDATE public.vehicles
  SET registration_number = 'FKTEST-A-RLS-UPDATED'
  WHERE id = 'dd000000-0000-4000-8000-000000000001';
  GET DIAGNOSTICS changed_rows = ROW_COUNT;
  IF changed_rows <> 1 THEN
    RAISE EXCEPTION 'RLS failure: Fleet A owner could not update own vehicle';
  END IF;

  UPDATE public.vehicles
  SET registration_number = 'FKTEST-B-RLS-UNAUTHORIZED'
  WHERE id = 'dd000000-0000-4000-8000-000000000002';
  GET DIAGNOSTICS changed_rows = ROW_COUNT;
  IF changed_rows <> 0 THEN
    RAISE EXCEPTION 'RLS failure: Fleet A owner updated Fleet B vehicle';
  END IF;

  BEGIN
    INSERT INTO public.vehicles (fleet_id, registration_number)
    VALUES ('bb000000-0000-4000-8000-000000000002', 'FKTEST-CROSS-FLEET-INSERT');
    RAISE EXCEPTION 'RLS failure: Fleet A owner inserted a vehicle into Fleet B';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$rls$;

RESET ROLE;

-- Reuse Fleet A's synthetic identity as a driver for a second RLS pass.
-- This changes only the rollback-only fixture membership, not any Auth account.
UPDATE public.fleet_members
SET role = 'driver'
WHERE fleet_id = 'bb000000-0000-4000-8000-000000000001'
  AND user_id = 'aa000000-0000-4000-8000-000000000001';

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'aa000000-0000-4000-8000-000000000001', true);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);

DO $driver_rls$
DECLARE
  visible_rows integer;
  changed_rows integer;
BEGIN
  SELECT count(*) INTO visible_rows
  FROM public.vehicles
  WHERE id IN (
    'dd000000-0000-4000-8000-000000000001',
    'dd000000-0000-4000-8000-000000000002',
    'dd000000-0000-4000-8000-000000000003'
  );
  IF visible_rows <> 1 THEN
    RAISE EXCEPTION 'Driver RLS failure: driver should see only assigned vehicle; saw % rows', visible_rows;
  END IF;

  SELECT count(*) INTO visible_rows
  FROM public.tasks
  WHERE id IN (
    'ee000000-0000-4000-8000-000000000001',
    'ee000000-0000-4000-8000-000000000002',
    'ee000000-0000-4000-8000-000000000003'
  );
  IF visible_rows <> 1 THEN
    RAISE EXCEPTION 'Driver RLS failure: driver should see only own assigned task; saw % rows', visible_rows;
  END IF;

  SELECT count(*) INTO visible_rows
  FROM public.trips
  WHERE id IN (
    'ff000000-0000-4000-8000-000000000001',
    'ff000000-0000-4000-8000-000000000002'
  );
  IF visible_rows <> 1 THEN
    RAISE EXCEPTION 'Driver RLS failure: driver should see only own trip; saw % rows', visible_rows;
  END IF;

  SELECT count(*) INTO visible_rows
  FROM public.trip_locations
  WHERE trip_id IN (
    'ff000000-0000-4000-8000-000000000001',
    'ff000000-0000-4000-8000-000000000002',
    'ff000000-0000-4000-8000-000000000003'
  );
  IF visible_rows <> 1 THEN
    RAISE EXCEPTION 'Driver RLS failure: driver should see only the remaining GPS point from own Fleet A trip; saw % rows', visible_rows;
  END IF;

  SELECT count(*) INTO visible_rows
  FROM public.trip_locations
  WHERE trip_id = 'ff000000-0000-4000-8000-000000000002';
  IF visible_rows <> 0 THEN
    RAISE EXCEPTION 'Driver RLS failure: driver can see Fleet B GPS locations';
  END IF;

  SELECT count(*) INTO visible_rows
  FROM public.inspections
  WHERE id IN (
    '22000000-0000-4000-8000-000000000001',
    '22000000-0000-4000-8000-000000000002',
    '22000000-0000-4000-8000-000000000003'
  );
  -- Fleet A driver owns two Fleet A inspections in this fixture; Fleet B's
  -- inspection must remain invisible.
  IF visible_rows <> 2 THEN
    RAISE EXCEPTION 'Driver RLS failure: driver should see exactly own two inspections; saw % rows', visible_rows;
  END IF;
  SELECT count(*) INTO visible_rows
  FROM public.inspections
  WHERE id = '22000000-0000-4000-8000-000000000002';
  IF visible_rows <> 0 THEN
    RAISE EXCEPTION 'Driver RLS failure: driver can see Fleet B inspection';
  END IF;

  -- A denied write may be enforced by RLS (zero affected rows) or by a
  -- stronger table privilege boundary (insufficient_privilege). Both are safe.
  BEGIN
    UPDATE public.vehicles
    SET registration_number = 'FKTEST-DRIVER-UNAUTHORIZED'
    WHERE id = 'dd000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows <> 0 THEN
      RAISE EXCEPTION 'Driver RLS failure: driver updated a vehicle';
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    UPDATE public.tasks
    SET title = title || ' unauthorized'
    WHERE id = 'ee000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows <> 0 THEN
      RAISE EXCEPTION 'Driver RLS failure: driver updated a task';
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    UPDATE public.trips
    SET status = status
    WHERE id = 'ff000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows <> 0 THEN
      RAISE EXCEPTION 'Driver RLS failure: driver updated a trip';
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    UPDATE public.inspections
    SET passed = passed
    WHERE id = '22000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows <> 0 THEN
      RAISE EXCEPTION 'Driver RLS failure: driver updated an inspection';
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    UPDATE public.incidents
    SET description = description || ' unauthorized'
    WHERE id = '11000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows <> 0 THEN
      RAISE EXCEPTION 'Driver RLS failure: driver updated an incident';
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    DELETE FROM public.vehicles
    WHERE id = 'dd000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows <> 0 THEN
      RAISE EXCEPTION 'Driver RLS failure: driver deleted a vehicle';
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$driver_rls$;

RESET ROLE;

SELECT scenario, outcome FROM pg_temp.trucksafe_fk_results ORDER BY scenario;

-- The populated, valid synthetic dataset must produce no preflight findings.
\ir ../../supabase/diagnostics/cross_fleet_integrity_preflight.sql
ROLLBACK;
