-- Rollback-only integration tests against the dedicated TruckSafe Fleet Test project.
-- Every fixture is synthetic and the transaction is always rolled back.
begin;

-- Apply candidate migrations transactionally for this rollback-only test.
\ir ../../supabase/migrations/20261114130000_enforce_single_active_trip_assignments.sql
\ir ../../supabase/migrations/20261114141000_prevent_driver_deactivation_during_active_trip.sql
\ir ../../supabase/migrations/20261114143000_enforce_vehicle_active_trip_status.sql
\ir ../../supabase/migrations/20261114145000_lock_driver_before_trip_completion.sql
\ir ../../supabase/migrations/20261115100000_protect_referenced_private_evidence.sql
\ir ../../supabase/migrations/20261115113000_guard_vehicle_registration_insert_verification.sql
\ir ../../supabase/migrations/20261115120000_use_israel_local_date_for_trip_compliance.sql
\ir ../../supabase/migrations/20261117165300_harden_verified_bridge_country_and_verifier.sql
\ir ../../supabase/migrations/20261118193000_require_verified_vehicle_registration_for_trip.sql
\ir ../../supabase/migrations/20261201130000_allow_assigned_task_driver_vehicle_status_transition.sql

create temporary table trucksafe_e2e_results (
  scenario text not null,
  outcome text not null,
  detail text

) on commit drop;

do $public_schema_security_baseline_test$
declare
  unprotected_objects text[];
  anonymous_policies text[];
  anonymous_definers text[];
begin
  select array_agg(format('%I (%s)', c.relname, c.relkind) order by c.relname)
  into unprotected_objects
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public'
    and c.relkind in ('r', 'p')
    and not c.relrowsecurity;

  if unprotected_objects is not null then
    raise exception 'Public tables exposed through the Data API must have RLS enabled: %', unprotected_objects;
  end if;

  select array_agg(format('%I.%I [%s]', p.schemaname, p.tablename, p.policyname) order by p.tablename, p.policyname)
  into anonymous_policies
  from pg_policies p
  where p.schemaname = 'public'
    and p.roles && array['anon', 'public']::name[];

  if anonymous_policies is not null then
    raise exception 'Public schema must not define anonymous or PUBLIC row policies: %', anonymous_policies;
  end if;

  select array_agg(p.oid::regprocedure::text order by p.proname)
  into anonymous_definers
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.prokind = 'f'
    and p.prosecdef
    and has_function_privilege('anon', p.oid, 'EXECUTE');

  if anonymous_definers is not null then
    raise exception 'SECURITY DEFINER functions in exposed public schema must not be executable by anon: %', anonymous_definers;
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('public Data API RLS and anonymous privilege baseline', 'PASS',
     'All public tables have RLS; no anon/PUBLIC row policies or anon-executable public SECURITY DEFINER functions exist');
end
$public_schema_security_baseline_test$;

do $road_restriction_evidence_schema_test$
declare
  required_columns text[] := array[
    'structure_id', 'road_segment_id', 'lane_id', 'passage_length_m',
    'posted_clearance_status', 'posted_clearance_m', 'surveyor',
    'measurement_coverage'
  ];
  required_guard_fragments text[] := array[
    'COUNTRY_CODE = ''IL''',
    'COUNTRY_CODE IS NOT NULL',
    'DIRECTION IS NOT NULL',
    'PASSAGE_LENGTH_M IS NOT NULL',
    'MAX_HEIGHT_M IS NOT NULL',
    'MEASURED_CLEARANCE_M IS NOT NULL',
    'MEASUREMENT_DATE IS NOT NULL',
    'MEASUREMENT_ACCURACY_CM IS NOT NULL',
    'MEASUREMENT_METHOD',
    'MEASUREMENT_LOCATION_NOTE',
    'MEASUREMENT_DOCUMENT_URL IS NOT NULL',
    'VERIFIED_AT IS NOT NULL',
    'VERIFIED_BY IS NOT NULL',
    'SOURCE_NAME',
    'SOURCE_URL IS NOT NULL',
    'SOURCE_LAST_CHECKED_AT IS NOT NULL',
    'VERIFICATION_NOTE',
    'POSTED_CLEARANCE_STATUS IS NOT NULL',
    'SURVEYOR',
    'MEASUREMENT_COVERAGE IS NOT NULL'
  ];
  missing_columns text[];
  missing_constraints text[];
  guard_definition text;
  required_fragment text;
begin
  select array_agg(required.column_name order by required.column_name)
  into missing_columns
  from unnest(required_columns) as required(column_name)
  where not exists (
    select 1 from information_schema.columns c
    where c.table_schema = 'public'
      and c.table_name = 'road_restrictions'
      and c.column_name = required.column_name
  );

  if missing_columns is not null then
    raise exception 'Road restriction evidence schema is missing columns: %', missing_columns;
  end if;

  select array_agg(required.constraint_name order by required.constraint_name)
  into missing_constraints
  from unnest(array[
    'road_restrictions_passage_length_check',
    'road_restrictions_posted_clearance_status_check',
    'road_restrictions_posted_clearance_value_check',
    'road_restrictions_measurement_coverage_shape_check',
    'road_restrictions_verified_lane_level_height_evidence_check',
    'road_restrictions_verified_height_measurement_check'
  ]) as required(constraint_name)
  where not exists (
    select 1 from pg_constraint c
    where c.conrelid = 'public.road_restrictions'::regclass
      and c.conname = required.constraint_name
      and c.convalidated
  );

  if missing_constraints is not null then
    raise exception 'Road restriction evidence constraints are missing or unvalidated: %', missing_constraints;
  end if;

  -- The complete verification contract is intentionally split across
  -- independent CHECK constraints: lane-level provenance and the existing
  -- physical measurement/safety-margin guard. Inspect both together.
  select string_agg(upper(pg_get_constraintdef(c.oid)), ' AND ')
  into guard_definition
  from pg_constraint c
  where c.conrelid = 'public.road_restrictions'::regclass
    and c.conname in (
      'road_restrictions_verified_lane_level_height_evidence_check',
      'road_restrictions_verified_height_measurement_check'
    )
    and c.convalidated;

  if guard_definition is null then
    raise exception 'Verified height evidence constraints are missing or unvalidated';
  end if;

  foreach required_fragment in array required_guard_fragments loop
    if position(required_fragment in guard_definition) = 0 then
      raise exception 'Verified bridge evidence guard is missing required rule: %', required_fragment;
    end if;
  end loop;

  if exists (
    select 1 from public.road_restrictions
    where restriction_type = 'height'
      and verification_status = 'verified'
      and (
        nullif(btrim(structure_id), '') is null
        or nullif(btrim(road_segment_id), '') is null
        or nullif(btrim(lane_id), '') is null
        or direction is null
        or direction not in ('forward', 'backward')
        or passage_length_m is null
        or max_height_m is null
        or measured_clearance_m is null
        or measurement_date is null
        or measurement_accuracy_cm is null
        or nullif(btrim(measurement_method), '') is null
        or nullif(btrim(measurement_location_note), '') is null
        or nullif(btrim(measurement_document_url), '') is null
        or verified_at is null
        or verified_by is null
        or nullif(btrim(source_name), '') is null
        or nullif(btrim(source_url), '') is null
        or source_last_checked_at is null
        or nullif(btrim(verification_note), '') is null
        or posted_clearance_status is null
        or nullif(btrim(surveyor), '') is null
        or measurement_coverage is null
      )
  ) then
    raise exception 'A verified height restriction lacks required physical survey or provenance evidence';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('lane-level bridge clearance evidence schema', 'PASS',
     'Required fields and complete verified-evidence constraints exist; no verified height row lacks evidence');
end
$road_restriction_evidence_schema_test$;

do $israel_date_guard_test$
declare
  definition text := lower(pg_get_functiondef(
    'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure
  ));
  today_reference_count integer;
begin
  today_reference_count := (length(definition) - length(replace(definition, 'v_today', ''))) / length('v_today');
  if position('asia/jerusalem' in definition) = 0
     or position('v_today date' in definition) = 0
     or position('current_date' in definition) > 0
     or today_reference_count <> 5 then
    raise exception 'Trip compliance must use one Israel-local calendar date for driver licence and all vehicle documents';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('Israel-local trip document expiry', 'PASS',
     'Driver licence, vehicle test, insurance and registration compare against one Asia/Jerusalem date');
end
$israel_date_guard_test$;

do $evidence_guard_test$
declare
  helper_definition text;
begin
  helper_definition := lower(pg_get_functiondef(
    'private.storage_object_is_referenced(text,text)'::regprocedure
  ));

  if position('public.vehicles' in helper_definition) = 0
     or position('public.vehicle_special_equipment' in helper_definition) = 0
     or position('lifting_chart_document_path' in helper_definition) = 0
     or position('operating_manual_document_path' in helper_definition) = 0
     or position('public.incidents' in helper_definition) = 0 then
    raise exception 'Evidence reference guard must cover vehicle registrations, lifting charts, operating manuals, and incident photos';
  end if;

  if not (
    select prosecdef
    from pg_proc
    where oid = 'private.storage_object_is_referenced(text,text)'::regprocedure
  ) then
    raise exception 'Evidence reference guard must be SECURITY DEFINER so caller RLS cannot hide references';
  end if;

  if not has_function_privilege('authenticated',
       'private.storage_object_is_referenced(text,text)', 'EXECUTE')
     or has_function_privilege('anon',
       'private.storage_object_is_referenced(text,text)', 'EXECUTE') then
    raise exception 'Evidence reference guard must be executable by authenticated users only';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'storage' and tablename = 'objects'
      and policyname = 'vehicle_registrations_manager_delete'
      and cmd = 'DELETE'
      and coalesce(qual, '') ilike '%storage_object_is_referenced%'
  ) then
    raise exception 'Vehicle registration delete policy must block deletion of referenced evidence';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'storage' and tablename = 'objects'
      and policyname = 'incident_photos_member_delete_own'
      and cmd = 'DELETE'
      and coalesce(qual, '') ilike '%storage_object_is_referenced%'
  ) then
    raise exception 'Incident photo delete policy must block deletion of referenced evidence';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('referenced private evidence deletion guard', 'PASS',
     'Migration applies transactionally; helper is SECURITY DEFINER with restricted execution and both delete policies call it');
end
$evidence_guard_test$;

do $vehicle_insert_verification_test$
declare
  definition text;
begin
  definition := lower(pg_get_functiondef(
    'private.guard_vehicle_registration_verification()'::regprocedure
  ));

  if position('tg_op = ''insert''' in definition) = 0
     or position('registration_verification_status := ''unverified''' in definition) = 0
     or position('registration_document_path := null' in definition) = 0
     or position('registration_document_uploaded_at := null' in definition) = 0
     or position('registration_verified_at := null' in definition) = 0
     or position('registration_verified_by := null' in definition) = 0
     or position('registration_verification_note := null' in definition) = 0 then
    raise exception 'Vehicle registration guard must clear all client-supplied evidence and approval metadata on INSERT';
  end if;

  if (
    select count(distinct event_manipulation)
    from information_schema.triggers
    where trigger_schema = 'public'
      and event_object_table = 'vehicles'
      and trigger_name = 'guard_vehicle_registration_verification'
      and event_manipulation in ('INSERT','UPDATE')
  ) <> 2 then
    raise exception 'Vehicle registration verification guard must run on both INSERT and UPDATE';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('vehicle registration insert verification guard', 'PASS',
     'Trigger is attached to INSERT and UPDATE; client inserts cannot claim trusted verification');
end
$vehicle_insert_verification_test$;

do $guard_test$
declare
  finish_definition text := lower(pg_get_functiondef('public.finish_trip(uuid,uuid)'::regprocedure));
  task_query_position integer;
  driver_query_position integer;
  trip_lock_position integer;
  vehicle_query_position integer;
begin
  task_query_position := position('from public.tasks' in finish_definition);
  driver_query_position := position('from public.drivers' in finish_definition);
  -- The first trips query is an intentionally unlocked candidate lookup.
  -- The second trips query, after task and driver locks, must lock the trip row.
  if driver_query_position > 0 then
    trip_lock_position := driver_query_position
      + position('from public.trips' in substring(finish_definition from driver_query_position));
  end if;
  vehicle_query_position := position('from public.vehicles' in finish_definition);

  if task_query_position = 0 or driver_query_position = 0
     or trip_lock_position <= driver_query_position
     or vehicle_query_position = 0
     or not (task_query_position < driver_query_position
       and driver_query_position < trip_lock_position
       and trip_lock_position < vehicle_query_position)
     or position('for update' in substring(finish_definition from task_query_position for driver_query_position - task_query_position)) = 0
     or position('for update' in substring(finish_definition from driver_query_position for trip_lock_position - driver_query_position)) = 0
     or position('for update' in substring(finish_definition from trip_lock_position for vehicle_query_position - trip_lock_position)) = 0
     or position('for update' in substring(finish_definition from vehicle_query_position)) = 0 then
    raise exception 'finish_trip must lock task -> driver -> trip -> vehicle, matching trip-start lock order';
  end if;

  if position('v_trip.driver_id is distinct from v_candidate_driver_id' in finish_definition) = 0
     or position('v_trip.task_id is distinct from v_candidate_task_id' in finish_definition) = 0 then
    raise exception 'finish_trip must revalidate trip assignments after acquiring parent locks';
  end if;

  if position('for update' in lower(pg_get_functiondef(
    'private.assert_vehicle_trip_status(uuid,uuid)'::regprocedure
  ))) = 0 then
    raise exception 'Vehicle trip-state assertion must lock the vehicle row to serialize concurrent writes';
  end if;
  if position('for update' in lower(pg_get_functiondef(
    'private.assert_driver_trip_status(uuid,uuid)'::regprocedure
  ))) = 0 then
    raise exception 'Driver trip-state assertion must lock the driver row to serialize concurrent writes';
  end if;

  if has_function_privilege('anon', 'private.assert_vehicle_trip_status(uuid,uuid)', 'EXECUTE')
     or has_function_privilege('authenticated', 'private.assert_vehicle_trip_status(uuid,uuid)', 'EXECUTE')
     or has_function_privilege('anon', 'private.assert_driver_trip_status(uuid,uuid)', 'EXECUTE')
     or has_function_privilege('authenticated', 'private.assert_driver_trip_status(uuid,uuid)', 'EXECUTE')
     or has_function_privilege('anon', 'private.check_driver_state_after_driver_change()', 'EXECUTE')
     or has_function_privilege('authenticated', 'private.check_driver_state_after_driver_change()', 'EXECUTE')
     or has_function_privilege('anon', 'private.check_driver_state_after_trip_change()', 'EXECUTE')
     or has_function_privilege('authenticated', 'private.check_driver_state_after_trip_change()', 'EXECUTE') then
    raise exception 'Private trigger functions must not be executable through client roles';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('serialized driver and vehicle state guards', 'PASS',
     'Both state checks lock their parent row and private trigger functions are not client-executable');

  insert into pg_temp.trucksafe_e2e_results values
    ('finish-trip task-driver-trip-vehicle lock order', 'PASS',
     'Completion follows task -> driver -> trip -> vehicle and revalidates assignments');
end
$guard_test$;


do $trip_location_security_test$
declare
  insert_policy text;
  select_policy text;
  assigned_driver_helper text;
begin
  if not exists (
    select 1
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'trip_locations'
      and c.relrowsecurity
  ) then
    raise exception 'Trip location rows must have RLS enabled';
  end if;

  select lower(with_check) into insert_policy
  from pg_policies
  where schemaname = 'public'
    and tablename = 'trip_locations'
    and policyname = 'trip_locations_insert_authorized'
    and cmd = 'INSERT'
    and roles @> array['authenticated']::name[];

  if insert_policy is null
     or position('t.status = ''active''' in insert_policy) = 0
     or position('t.driver_id = trip_locations.driver_id' in insert_policy) = 0
     or position('d.user_id' in insert_policy) = 0
     or position('auth.uid()' in insert_policy) = 0
     or position('d.status = ''active''' in insert_policy) = 0
     or position('private.is_fleet_member' in insert_policy) = 0 then
    raise exception 'Trip location INSERT policy must require the assigned active driver, active trip, and fleet membership';
  end if;

  select lower(qual) into select_policy
  from pg_policies
  where schemaname = 'public'
    and tablename = 'trip_locations'
    and policyname = 'trip_locations_select_member'
    and cmd = 'SELECT'
    and roles @> array['authenticated']::name[];

  -- Current least-privilege policy intentionally delegates the assigned-driver
  -- identity check to a SECURITY DEFINER helper. Do not require auth.uid() or
  -- is_fleet_member() to appear inline in the policy: that would reject the
  -- stronger helper-based contract and could encourage duplicating auth logic.
  if select_policy is null
     or position('private.has_fleet_role' in select_policy) = 0
     or position('private.is_active_assigned_fleet_driver' in select_policy) = 0
     or position('owner' in select_policy) = 0
     or position('fleet_manager' in select_policy) = 0
     or position('dispatcher' in select_policy) = 0
     or position('safety_manager' in select_policy) = 0
     or position('finance_manager' in select_policy) > 0 then
    raise exception 'Trip location SELECT policy must allow only the approved operational roles and the active assigned driver';
  end if;

  select lower(pg_get_functiondef(
    'private.is_active_assigned_fleet_driver(uuid,uuid)'::regprocedure
  )) into assigned_driver_helper;

  if assigned_driver_helper is null
     or position('d.fleet_id=p_fleet_id' in assigned_driver_helper) = 0
     or position('d.id=p_driver_id' in assigned_driver_helper) = 0
     or position('d.user_id=(select auth.uid())' in assigned_driver_helper) = 0
     or position('fm.role=''driver''' in assigned_driver_helper) = 0
     or position('d.status=''active''' in assigned_driver_helper) = 0 then
    raise exception 'Assigned-driver GPS read helper must bind the same fleet and driver to the authenticated active driver membership';
  end if;

  if exists (
    select 1
    from pg_policies p
    cross join lateral unnest(p.roles) as role_name
    where p.schemaname = 'public'
      and p.tablename = 'trip_locations'
      and role_name::text in ('anon', 'public')
  ) then
    raise exception 'Trip locations must not be exposed to anon or PUBLIC policies';
  end if;

  if has_function_privilege('anon', 'public.finish_trip(uuid,uuid)', 'EXECUTE')
     or has_function_privilege('anon', 'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.finish_trip(uuid,uuid)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)', 'EXECUTE') then
    raise exception 'Trip lifecycle RPC grants must deny anon and permit authenticated callers';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('trip GPS location row-level security', 'PASS',
     'Only the assigned active driver can insert GPS points; only authorized fleet roles and that driver can read them');
  insert into pg_temp.trucksafe_e2e_results values
    ('trip lifecycle RPC grants', 'PASS',
     'Anonymous execution is denied and authenticated execution is granted');
end
$trip_location_security_test$;

do $private_storage_policy_test$
declare
  incident_upload text;
  incident_read text;
  incident_delete text;
  registration_upload text;
  registration_read text;
  registration_delete text;
begin
  if not exists (
    select 1 from storage.buckets
    where id = 'incident-photos' and public = false
      and file_size_limit = 5242880
      and allowed_mime_types @> array['image/jpeg','image/png','image/webp']::text[]
  ) then
    raise exception 'Incident photo bucket must be private, limited to 5MB, and restricted to approved image MIME types';
  end if;

  if not exists (
    select 1 from storage.buckets
    where id = 'vehicle-registrations' and public = false
      and file_size_limit = 8388608
      and allowed_mime_types @> array['application/pdf','image/jpeg','image/png','image/webp']::text[]
  ) then
    raise exception 'Vehicle registration bucket must be private, limited to 8MB, and restricted to approved document MIME types';
  end if;

  select lower(with_check) into incident_upload
  from pg_policies where schemaname = 'storage' and tablename = 'objects'
    and policyname = 'incident_photos_member_upload' and cmd = 'INSERT';
  select lower(qual) into incident_read
  from pg_policies where schemaname = 'storage' and tablename = 'objects'
    and policyname = 'incident_photos_member_read' and cmd = 'SELECT';
  select lower(qual) into incident_delete
  from pg_policies where schemaname = 'storage' and tablename = 'objects'
    and policyname = 'incident_photos_member_delete_own' and cmd = 'DELETE';

  -- The upload policy already uses the current least-privilege model:
  -- approved operational roles or the active assigned driver, scoped by fleet.
  if incident_upload is null
     or position('incident-photos' in incident_upload) = 0
     or position('private.has_fleet_role' in incident_upload) = 0
     or position('private.is_active_assigned_fleet_driver' in incident_upload) = 0
     or position('owner' in incident_upload) = 0
     or position('fleet_manager' in incident_upload) = 0
     or position('dispatcher' in incident_upload) = 0
     or position('safety_manager' in incident_upload) = 0
     or position('finance_manager' in incident_upload) > 0 then
    raise exception 'Incident photo uploads must be restricted to approved operational roles and the active assigned driver';
  end if;
  if incident_read is null
     or position('incident-photos' in incident_read) = 0
     or position('from incidents i' in incident_read) = 0
     or position('photo_path = objects.name' in incident_read) = 0 then
    raise exception 'Incident photo reads must be linked to an incident row protected by incident RLS';
  end if;
  if incident_delete is null
     or position('auth.uid()' in incident_delete) = 0
     or position('private.is_fleet_member' in incident_delete) = 0
     or position('storage_object_is_referenced' in incident_delete) = 0 then
    raise exception 'Incident photo deletion must require ownership, fleet membership, and no remaining evidence reference';
  end if;

  select lower(with_check) into registration_upload
  from pg_policies where schemaname = 'storage' and tablename = 'objects'
    and policyname = 'vehicle_registrations_manager_upload' and cmd = 'INSERT';
  select lower(qual) into registration_read
  from pg_policies where schemaname = 'storage' and tablename = 'objects'
    and policyname = 'vehicle_registrations_manager_read' and cmd = 'SELECT';
  select lower(qual) into registration_delete
  from pg_policies where schemaname = 'storage' and tablename = 'objects'
    and policyname = 'vehicle_registrations_manager_delete' and cmd = 'DELETE';

  if registration_upload is null or registration_read is null or registration_delete is null
     or position('vehicle-registrations' in registration_upload) = 0
     or position('vehicle-registrations' in registration_read) = 0
     or position('vehicle-registrations' in registration_delete) = 0
     or position('private.has_fleet_role' in registration_upload) = 0
     or position('private.has_fleet_role' in registration_read) = 0
     or position('private.has_fleet_role' in registration_delete) = 0
     or position('owner' in registration_upload) = 0
     or position('fleet_manager' in registration_upload) = 0
     or position('array_length' in registration_upload) = 0
     or position('array_length' in registration_read) = 0
     or position('storage_object_is_referenced' in registration_delete) = 0 then
    raise exception 'Vehicle registration object access must be fleet-manager scoped, path-structured, and reference-protected on delete';
  end if;

  if exists (
    select 1 from pg_policies p
    cross join lateral unnest(p.roles) as role_name
    where p.schemaname = 'storage' and p.tablename = 'objects'
      and role_name::text in ('anon','public')
  ) then
    raise exception 'Private evidence storage must not have anon or PUBLIC policies';
  end if;

  if not exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = 'incidents' and c.relrowsecurity
  ) then
    raise exception 'Incident rows backing photo access must have RLS enabled';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('private evidence storage access control', 'PASS',
     'Both evidence buckets are private and bounded; uploads, reads and deletes are role/fleet scoped with referenced evidence protected');
end
$private_storage_policy_test$;

do $test$
declare
  -- Successful lifecycle fixture
  u1 uuid := 'f8d0f66b-52e6-4e7e-a641-5c0f2f8eaf11';
  u3 uuid := 'f8d0f66b-52e6-4e7e-a641-5c0f2f8eaf13';
  u4 uuid := 'f8d0f66b-52e6-4e7e-a641-5c0f2f8eaf14';
  f1 uuid := 'b4fbe3c8-1a2f-4c7a-8c6e-6f9a1b0c2d33';
  d1 uuid := 'd1d0f66b-52e6-4e7e-a641-5c0f2f8eaf11';
  d1b uuid := 'd1d0f66b-52e6-4e7e-a641-5c0f2f8eaf15';
  v1 uuid := 'e2d0f66b-52e6-4e7e-a641-5c0f2f8eaf11';
  v1b uuid := 'e2d0f66b-52e6-4e7e-a641-5c0f2f8eaf15';
  t1 uuid := 'a3d0f66b-52e6-4e7e-a641-5c0f2f8eaf11';
  t1b uuid := 'a3d0f66b-52e6-4e7e-a641-5c0f2f8eaf16';
  t1c uuid := 'a3d0f66b-52e6-4e7e-a641-5c0f2f8eaf17';
  t1d uuid := 'a3d0f66b-52e6-4e7e-a641-5c0f2f8eaf18';
  v_trip_id uuid;
  affected_rows integer;
  driver_deactivation_blocked boolean := false;
  driver_reserved_work_blocked boolean := false;
  vehicle_available_blocked boolean := false;
  vehicle_on_trip_without_trip_blocked boolean := false;
  off_duty_start_blocked boolean := false;
  off_duty_assignment_blocked boolean := false;

  -- Safety-block fixtures
  u2 uuid := 'f8d0f66b-52e6-4e7e-a641-5c0f2f8eaf12';
  f2 uuid := 'b4fbe3c8-1a2f-4c7a-8c6e-6f9a1b0c2d34';
  d2a uuid := 'd1d0f66b-52e6-4e7e-a641-5c0f2f8eaf12';
  v2a uuid := 'e2d0f66b-52e6-4e7e-a641-5c0f2f8eaf12';
  t2a uuid := 'a3d0f66b-52e6-4e7e-a641-5c0f2f8eaf12';
  d2b uuid := 'd1d0f66b-52e6-4e7e-a641-5c0f2f8eaf13';
  v2b uuid := 'e2d0f66b-52e6-4e7e-a641-5c0f2f8eaf13';
  t2b uuid := 'a3d0f66b-52e6-4e7e-a641-5c0f2f8eaf13';
  d2c uuid := 'd1d0f66b-52e6-4e7e-a641-5c0f2f8eaf14';
  v2c uuid := 'e2d0f66b-52e6-4e7e-a641-5c0f2f8eaf14';
  t2c uuid := 'a3d0f66b-52e6-4e7e-a641-5c0f2f8eaf14';
  doc_d1 uuid := gen_random_uuid();
  doc_d1b uuid := gen_random_uuid();
  doc_v1_test uuid := gen_random_uuid();
  doc_v1_insurance uuid := gen_random_uuid();
  doc_v1b_test uuid := gen_random_uuid();
  doc_v1b_insurance uuid := gen_random_uuid();
  doc_d2a uuid := gen_random_uuid();
  doc_d2c uuid := gen_random_uuid();
  doc_v2a_test uuid := gen_random_uuid();
  doc_v2a_insurance uuid := gen_random_uuid();

  good_checklist jsonb := jsonb_build_object(
    'צמיגים ולחץ אוויר תקינים', true,
    'בלמים ובלם חניה תקינים', true,
    'אורות, איתותים וצופר תקינים', true,
    'מראות, שמשות ומגבים תקינים', true,
    'אין נזילות או נזק גלוי', true,
    'המטען מאובטח והמשקל מתאים', true,
    'מסמכי רכב ורישיון נהיגה בתוקף', true
  );
  failed_checklist jsonb := jsonb_build_object(
    'צמיגים ולחץ אוויר תקינים', true,
    'בלמים ובלם חניה תקינים', false,
    'אורות, איתותים וצופר תקינים', true,
    'מראות, שמשות ומגבים תקינים', true,
    'אין נזילות או נזק גלוי', true,
    'המטען מאובטח והמשקל מתאים', true,
    'מסמכי רכב ורישיון נהיגה בתוקף', true,
    '_defect_details', 'בדיקת CI: תקלה מדומה בבלמים'
  );
  msg text;
begin
  -- @auth-fixture u1 trucksafe-ci-lifecycle@example.invalid
-- @auth-fixture u2 trucksafe-ci-safety@example.invalid
-- @auth-fixture u3 trucksafe-ci-assigned-driver@example.invalid
-- @auth-fixture u4 trucksafe-ci-other-driver@example.invalid

  -- Test as authenticated fleet owners. Creating a fleet automatically creates its owner membership.
  perform set_config('request.jwt.claim.sub', u1::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  insert into public.fleets (id, name, owner_user_id) values (f1, 'CI lifecycle test fleet', u1);
  insert into public.drivers (id, fleet_id, full_name, license_expires_at, status)
    values (d1, f1, 'CI Test Driver', current_date + 365, 'active');
  insert into public.vehicles (id, fleet_id, registration_number, make, model, vehicle_type, status,
    test_due_at, insurance_due_at, registration_due_at, is_demo)
    values
      (v1, f1, 'CI-TEST-001', 'Test', 'Truck', 'truck', 'available',
        current_date + 365, current_date + 365, current_date + 365, false),
      (v1b, f1, 'CI-TEST-002', 'Test', 'Truck', 'truck', 'available',
        current_date + 365, current_date + 365, current_date + 365, false);

  -- Synthetic registration objects and review metadata exist only inside this rollback transaction.
  perform set_config('request.jwt.claim.role', 'service_role', true);
  insert into storage.objects (bucket_id, name, metadata) values
    ('vehicle-registrations', f1::text || '/' || v1::text || '/ci-registration.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('vehicle-registrations', f1::text || '/' || v1b::text || '/ci-registration.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb);
  -- Model the real two-stage flow: attach evidence first (which invalidates prior approval),
  -- then record the independent review without changing the vehicle identity/evidence path.
  update public.vehicles
  set registration_document_path = fleet_id::text || '/' || id::text || '/ci-registration.pdf',
      registration_document_uploaded_at = now()
  where id in (v1, v1b) and fleet_id = f1;
  update public.vehicles
  set registration_verification_status = 'verified',
      registration_verified_at = now(),
      registration_verified_by = u1,
      registration_verification_note = 'CI synthetic registration review'
  where id in (v1, v1b) and fleet_id = f1;
  perform set_config('request.jwt.claim.role', 'authenticated', true);

  insert into public.drivers (id, fleet_id, full_name, license_expires_at, status)
    values (d1b, f1, 'CI Second Driver', current_date + 365, 'active');
  update public.drivers set user_id = u3 where id = d1 and fleet_id = f1;
  update public.drivers set user_id = u4 where id = d1b and fleet_id = f1;
  insert into public.fleet_members (fleet_id, user_id, role)
  values (f1, u3, 'driver'), (f1, u4, 'driver')
  on conflict do nothing;

  -- New-trip compliance requires a current licence class and independently
  -- verified document rows backed by private Storage objects. Each path is bound
  -- to fleet/entity/document IDs, matching the audit trigger's immutable contract.
  update public.drivers set license_class = 'C'
  where fleet_id = f1 and id in (d1, d1b);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  insert into storage.objects (bucket_id, name, metadata) values
    ('fleet-compliance-documents', f1::text || '/driver/' || d1::text || '/' || doc_d1::text || '/driver-license.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('fleet-compliance-documents', f1::text || '/driver/' || d1b::text || '/' || doc_d1b::text || '/driver-license.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('fleet-compliance-documents', f1::text || '/vehicle/' || v1::text || '/' || doc_v1_test::text || '/vehicle-test.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('fleet-compliance-documents', f1::text || '/vehicle/' || v1::text || '/' || doc_v1_insurance::text || '/vehicle-insurance.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('fleet-compliance-documents', f1::text || '/vehicle/' || v1b::text || '/' || doc_v1b_test::text || '/vehicle-test.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('fleet-compliance-documents', f1::text || '/vehicle/' || v1b::text || '/' || doc_v1b_insurance::text || '/vehicle-insurance.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  insert into public.fleet_compliance_documents (
    id, fleet_id, entity_type, driver_id, vehicle_id, document_type, title, file_path,
    original_filename, mime_type, file_size_bytes, issued_at, expires_at,
    verification_status, verified_at, verified_by, verification_note, uploaded_by
  ) values
    (doc_d1, f1, 'driver', d1, null, 'driver_license', 'CI verified driver licence', f1::text || '/driver/' || d1::text || '/' || doc_d1::text || '/driver-license.pdf', 'driver-license.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u1, 'CI synthetic verification', u1),
    (doc_d1b, f1, 'driver', d1b, null, 'driver_license', 'CI verified driver licence', f1::text || '/driver/' || d1b::text || '/' || doc_d1b::text || '/driver-license.pdf', 'driver-license.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u1, 'CI synthetic verification', u1),
    (doc_v1_test, f1, 'vehicle', null, v1, 'vehicle_test', 'CI verified vehicle inspection', f1::text || '/vehicle/' || v1::text || '/' || doc_v1_test::text || '/vehicle-test.pdf', 'vehicle-test.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u1, 'CI synthetic verification', u1),
    (doc_v1_insurance, f1, 'vehicle', null, v1, 'vehicle_insurance', 'CI verified vehicle insurance', f1::text || '/vehicle/' || v1::text || '/' || doc_v1_insurance::text || '/vehicle-insurance.pdf', 'vehicle-insurance.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u1, 'CI synthetic verification', u1),
    (doc_v1b_test, f1, 'vehicle', null, v1b, 'vehicle_test', 'CI verified vehicle inspection', f1::text || '/vehicle/' || v1b::text || '/' || doc_v1b_test::text || '/vehicle-test.pdf', 'vehicle-test.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u1, 'CI synthetic verification', u1),
    (doc_v1b_insurance, f1, 'vehicle', null, v1b, 'vehicle_insurance', 'CI verified vehicle insurance', f1::text || '/vehicle/' || v1b::text || '/' || doc_v1b_insurance::text || '/vehicle-insurance.pdf', 'vehicle-insurance.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u1, 'CI synthetic verification', u1);
  insert into public.tasks (id, fleet_id, title, pickup_address, delivery_address,
    assigned_driver_id, assigned_vehicle_id, status, created_by)
    values
      (t1, f1, 'CI end-to-end test task', 'Test origin', 'Test destination', d1, v1, 'assigned', u1),
      (t1b, f1, 'CI unverified registration rejection', 'Test origin', 'Test destination', d1b, v1b, 'assigned', u1);

  -- An otherwise eligible vehicle with a pending registration review must be blocked server-side.
  update public.vehicles set registration_verification_status = 'pending'
  where id = v1b and fleet_id = f1;
  begin
    perform public.start_trip_with_inspection(
      f1, t1b, d1b, v1b, 'Test origin', 'Test destination', good_checklist
    );
    raise exception 'Unverified vehicle registration unexpectedly opened a trip';
  exception when others then
    if sqlerrm not like '%רישיון הרכב טרם אומת%' then
      raise;
    end if;
  end;
  if exists (select 1 from public.trips where task_id = t1b) then
    raise exception 'Trip exists despite unverified vehicle registration';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('unverified vehicle registration blocks trip start', 'PASS',
     'The server RPC rejected the vehicle and created no trip');

  -- Restore the synthetic second vehicle to a verified state so the later
  -- direct INSERT tests reach the active-trip unique indexes rather than being
  -- intercepted first by the compliance-document guard.
  perform set_config('request.jwt.claim.role', 'service_role', true);
  update public.vehicles
  set registration_verification_status = 'verified',
      registration_verified_at = now(),
      registration_verified_by = u1,
      registration_verification_note = 'CI synthetic registration review'
  where id = v1b and fleet_id = f1;
  perform set_config('request.jwt.claim.role', 'authenticated', true);

  v_trip_id := public.start_trip_with_inspection(
    f1, t1, d1, v1, 'Test origin', 'Test destination', good_checklist
  );
  if v_trip_id is null then raise exception 'Lifecycle test: trip was not created'; end if;

  -- A manager's direct table update must not deactivate a driver during an active trip.
  execute 'set local role authenticated';
  begin
    update public.drivers set status = 'off_duty' where id = d1 and fleet_id = f1;
    set constraints all immediate;
    raise exception 'Active-trip driver deactivation unexpectedly succeeded';
  exception when check_violation then
    driver_deactivation_blocked := true;
  end;
  execute 'reset role';
  execute 'set constraints all deferred';
  if not driver_deactivation_blocked then
    raise exception 'Database trigger did not reject driver deactivation during an active trip';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('driver cannot go off duty during active trip', 'PASS',
     'Database trigger rejected the direct status update');
  if (select status from public.drivers where id = d1) <> 'active' then
    raise exception 'Driver status changed while a trip was active';
  end if;

  -- Deferred constraint must reject a manager making an active-trip vehicle available.
  execute 'set local role authenticated';
  begin
    update public.vehicles set status = 'available' where id = v1 and fleet_id = f1;
    set constraints all immediate;
    raise exception 'Active-trip vehicle was incorrectly marked available';
  exception when check_violation then
    vehicle_available_blocked := true;
  end;
  execute 'reset role';
  execute 'set constraints all deferred';
  if not vehicle_available_blocked then
    raise exception 'Vehicle status guard did not block availability during an active trip';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('active-trip vehicle cannot become available', 'PASS',
     'Deferred database constraint rejected the inconsistent status');

  -- Each partial unique index must independently reject a second active assignment.
  begin
    insert into public.trips (fleet_id, driver_id, vehicle_id, status)
    values (f1, d1, v1b, 'active');
    raise exception 'Active-driver uniqueness test unexpectedly accepted a duplicate';
  exception when unique_violation then
    insert into pg_temp.trucksafe_e2e_results values
      ('one active trip per driver', 'PASS', 'Second active trip for the same driver was rejected');
  end;

  begin
    insert into public.trips (fleet_id, driver_id, vehicle_id, status)
    values (f1, d1b, v1, 'active');
    raise exception 'Active-vehicle uniqueness test unexpectedly accepted a duplicate';
  exception when unique_violation then
    insert into pg_temp.trucksafe_e2e_results values
      ('one active trip per vehicle', 'PASS', 'Second active trip for the same vehicle was rejected');
  end;

  begin
    insert into public.trips (fleet_id, task_id, driver_id, vehicle_id, status)
    values (f1, t1, d1b, v1b, 'active');
    raise exception 'Active-task uniqueness test unexpectedly accepted a duplicate';
  exception when unique_violation then
    insert into pg_temp.trucksafe_e2e_results values
      ('one active trip per task', 'PASS', 'Second active trip for the same task was rejected');
  end;

  -- Authenticated users currently have no direct UPDATE grant on tasks;
  -- writes are routed through guarded RPCs. If a future migration grants UPDATE,
  -- the RLS policy must still block changes to an in-progress task.
  if has_table_privilege('authenticated', 'public.tasks', 'UPDATE') then
    execute 'set local role authenticated';
    update public.tasks set status = 'cancelled' where id = t1;
    get diagnostics affected_rows = row_count;
    if affected_rows <> 0 then
      raise exception 'Active-trip task cancellation unexpectedly changed a row';
    end if;
    update public.tasks set assigned_driver_id = d1b, assigned_vehicle_id = v1b where id = t1;
    get diagnostics affected_rows = row_count;
    if affected_rows <> 0 then
      raise exception 'Active-trip task reassignment unexpectedly changed a row';
    end if;
    execute 'reset role';
  end if;

  if (select status from public.tasks where id = t1) <> 'in_progress'
     or (select assigned_driver_id from public.tasks where id = t1) <> d1
     or (select assigned_vehicle_id from public.tasks where id = t1) <> v1 then
    raise exception 'Active-trip task mutation protection did not preserve the assignment';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('active task cannot be cancelled or reassigned', 'PASS',
     case when has_table_privilege('authenticated', 'public.tasks', 'UPDATE')
       then 'RLS blocks direct cancellation and reassignment while a trip is active'
       else 'Authenticated has no direct UPDATE grant; task writes remain behind guarded RPCs'
     end);

  perform public.finish_trip(f1, v_trip_id);

  if (select status from public.trips where id = v_trip_id) <> 'completed'
     or (select status from public.tasks where id = t1) <> 'completed'
     or (select status from public.vehicles where id = v1) <> 'available'
     or not exists (select 1 from public.inspections i where i.trip_id = v_trip_id and i.passed = true) then
    raise exception 'Lifecycle test: trip/task/vehicle/inspection final state is incorrect';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('task → assigned driver/vehicle → inspection → trip completion', 'PASS',
     'Trip and task completed; vehicle returned to available; pre-trip inspection passed');

  -- A driver may start another trip after the previous trip has completed.
  insert into public.tasks (id, fleet_id, title, pickup_address, delivery_address,
    assigned_driver_id, assigned_vehicle_id, status, created_by)
    values (t1d, f1, 'CI second trip after completion', 'Test origin', 'Test destination',
      d1, v1, 'assigned', u1);
  -- A different signed-in fleet member must not start this assigned task.
  perform set_config('request.jwt.claim.sub', u4::text, true);
  execute 'set local role authenticated';
  begin
    perform public.start_trip_with_inspection(
      f1, t1d, d1, v1, 'Test origin', 'Test destination', good_checklist
    );
    raise exception 'A different fleet driver unexpectedly started another driver task';
  exception when others then
    if sqlerrm not like 'רק מנהל הצי או הנהג המשויך למשימה יכולים לפתוח נסיעה' then
      raise;
    end if;
  end;
  execute 'reset role';
  if exists (select 1 from public.trips where task_id = t1d)
     or (select status from public.vehicles where id = v1) <> 'available' then
    raise exception 'Rejected driver start changed the task, trip, or vehicle state';
  end if;

  -- Apply the real RPCs as the assigned driver with the candidate vehicle guard active.
  perform set_config('request.jwt.claim.sub', u3::text, true);
  execute 'set local role authenticated';
  v_trip_id := public.start_trip_with_inspection(
    f1, t1d, d1, v1, 'Test origin', 'Test destination', good_checklist
  );
  execute 'reset role';
  if v_trip_id is null
     or (select status from public.vehicles where id = v1) <> 'on_trip'
     or (select status from public.tasks where id = t1d) <> 'in_progress'
     or not exists (
       select 1 from public.inspections i
       where i.trip_id = v_trip_id and i.passed = true
     ) then
    raise exception 'Assigned driver could not persist the actual trip-start RPC lifecycle';
  end if;

  -- Another member cannot finish a trip that belongs to the assigned driver.
  perform set_config('request.jwt.claim.sub', u4::text, true);
  execute 'set local role authenticated';
  begin
    perform public.finish_trip(f1, v_trip_id);
    raise exception 'A different fleet driver unexpectedly finished another driver trip';
  exception when others then
    if sqlerrm not like 'רק מנהל הצי או הנהג המשויך לנסיעה יכולים לסיים אותה' then
      raise;
    end if;
  end;
  execute 'reset role';
  if (select status from public.trips where id = v_trip_id) <> 'active'
     or (select status from public.tasks where id = t1d) <> 'in_progress'
     or (select status from public.vehicles where id = v1) <> 'on_trip' then
    raise exception 'Rejected driver finish changed the active trip lifecycle';
  end if;

  perform set_config('request.jwt.claim.sub', u3::text, true);
  execute 'set local role authenticated';
  perform public.finish_trip(f1, v_trip_id);
  execute 'reset role';
  if (select status from public.trips where id = v_trip_id) <> 'completed'
     or (select status from public.tasks where id = t1d) <> 'completed'
     or (select status from public.vehicles where id = v1) <> 'available'
     or not exists (
       select 1 from public.inspections i
       where i.trip_id = v_trip_id and i.passed = true
     ) then
    raise exception 'Assigned driver could not persist the actual trip-finish RPC lifecycle';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('assigned driver persists trip start and finish through secured RPCs', 'PASS',
     'The assigned driver started and finished the trip; another fleet driver was denied both operations');

  perform set_config('request.jwt.claim.sub', u1::text, true);

  -- A driver with reserved work cannot be switched off duty. After the
  -- assignment is cancelled, the driver can go off duty; the assignment guard
  -- or the trip-start RPC must then reject any attempt to dispatch that driver.
  execute 'set local role authenticated';
  begin
    update public.drivers set status = 'off_duty' where id = d1b and fleet_id = f1;
    raise exception 'Driver with assigned work was unexpectedly set off duty';
  exception when check_violation then
    driver_reserved_work_blocked := true;
  end;
  execute 'reset role';
  if not driver_reserved_work_blocked
     or (select status from public.drivers where id = d1b) <> 'active' then
    raise exception 'Reserved-work guard did not preserve the assigned driver status';
  end if;

  update public.tasks set status = 'cancelled' where id = t1b and fleet_id = f1;
  update public.drivers set status = 'off_duty' where id = d1b and fleet_id = f1;

  begin
    insert into public.tasks (id, fleet_id, title, pickup_address, delivery_address,
      assigned_driver_id, assigned_vehicle_id, status, created_by)
      values (t1c, f1, 'CI off-duty driver rejection task', 'Test origin', 'Test destination',
        d1b, v1b, 'assigned', u1);
  exception when check_violation then
    off_duty_assignment_blocked := true;
  end;

  if not off_duty_assignment_blocked then
    perform set_config('request.jwt.claim.sub', u4::text, true);
    execute 'set local role authenticated';
    begin
      perform public.start_trip_with_inspection(
        f1, t1c, d1b, v1b, 'Test origin', 'Test destination', good_checklist
      );
      raise exception 'Off-duty driver was unexpectedly allowed to start a trip';
    exception when others then
      if sqlerrm not like 'הנהג אינו פעיל או שאינו שייך לצי%' then
        raise;
      end if;
      off_duty_start_blocked := true;
    end;
    execute 'reset role';
  end if;

  if not off_duty_assignment_blocked and not off_duty_start_blocked then
    raise exception 'Off-duty driver was unexpectedly assignable or able to start a trip';
  end if;
  if exists (select 1 from public.trips where task_id = t1c) then
    raise exception 'Off-duty driver rejection unexpectedly created a trip';
  end if;
  perform set_config('request.jwt.claim.sub', u1::text, true);
  insert into pg_temp.trucksafe_e2e_results values
    ('off-duty driver cannot be assigned or start a trip', 'PASS',
     case when off_duty_assignment_blocked
       then 'Task assignment guard rejected the off-duty driver'
       else 'start_trip_with_inspection rejected the off-duty driver'
     end);

  -- A vehicle cannot be marked on_trip after its last active trip has completed.
  execute 'set local role authenticated';
  begin
    update public.vehicles set status = 'on_trip' where id = v1 and fleet_id = f1;
    set constraints all immediate;
    raise exception 'Vehicle was incorrectly marked on_trip without an active trip';
  exception when check_violation then
    vehicle_on_trip_without_trip_blocked := true;
  end;
  execute 'reset role';
  execute 'set constraints all deferred';
  if not vehicle_on_trip_without_trip_blocked then
    raise exception 'Vehicle status guard allowed on_trip without an active trip';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('vehicle cannot be on_trip without active trip', 'PASS',
     'Deferred database constraint rejected the inconsistent status');

  -- Failed checklist must create an incident and must not open a trip.
  perform set_config('request.jwt.claim.sub', u2::text, true);
  insert into public.fleets (id, name, owner_user_id) values (f2, 'CI safety test fleet', u2);
  insert into public.drivers (id, fleet_id, full_name, license_expires_at, status) values
    (d2a, f2, 'CI Defect Driver', current_date + 365, 'active'),
    (d2b, f2, 'CI Expired License Driver', current_date - 1, 'active'),
    (d2c, f2, 'CI Valid Driver', current_date + 365, 'active');
  insert into public.vehicles (id, fleet_id, registration_number, vehicle_type, status,
    test_due_at, insurance_due_at, registration_due_at, is_demo) values
    (v2a, f2, 'CI-SAFE-001', 'truck', 'available', current_date + 365, current_date + 365, current_date + 365, false),
    (v2b, f2, 'CI-SAFE-002', 'truck', 'available', current_date + 365, current_date + 365, current_date + 365, false),
    (v2c, f2, 'CI-SAFE-003', 'truck', 'available', current_date - 1, current_date + 365, current_date + 365, false);

  perform set_config('request.jwt.claim.role', 'service_role', true);
  insert into storage.objects (bucket_id, name, metadata) values
    ('vehicle-registrations', f2::text || '/' || v2a::text || '/ci-registration.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('vehicle-registrations', f2::text || '/' || v2b::text || '/ci-registration.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('vehicle-registrations', f2::text || '/' || v2c::text || '/ci-registration.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb);
  update public.vehicles
  set registration_document_path = fleet_id::text || '/' || id::text || '/ci-registration.pdf',
      registration_document_uploaded_at = now()
  where id in (v2a, v2b, v2c) and fleet_id = f2;
  update public.vehicles
  set registration_verification_status = 'verified',
      registration_verified_at = now(),
      registration_verified_by = u2,
      registration_verification_note = 'CI synthetic registration review'
  where id in (v2a, v2b, v2c) and fleet_id = f2;

  update public.drivers set license_class = 'C'
  where fleet_id = f2 and id in (d2a, d2b, d2c);
  insert into storage.objects (bucket_id, name, metadata) values
    ('fleet-compliance-documents', f2::text || '/driver/' || d2a::text || '/' || doc_d2a::text || '/driver-license.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('fleet-compliance-documents', f2::text || '/driver/' || d2c::text || '/' || doc_d2c::text || '/driver-license.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('fleet-compliance-documents', f2::text || '/vehicle/' || v2a::text || '/' || doc_v2a_test::text || '/vehicle-test.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb),
    ('fleet-compliance-documents', f2::text || '/vehicle/' || v2a::text || '/' || doc_v2a_insurance::text || '/vehicle-insurance.pdf', '{"mimetype":"application/pdf","size":128}'::jsonb);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  insert into public.fleet_compliance_documents (
    id, fleet_id, entity_type, driver_id, vehicle_id, document_type, title, file_path,
    original_filename, mime_type, file_size_bytes, issued_at, expires_at,
    verification_status, verified_at, verified_by, verification_note, uploaded_by
  ) values
    (doc_d2a, f2, 'driver', d2a, null, 'driver_license', 'CI verified driver licence', f2::text || '/driver/' || d2a::text || '/' || doc_d2a::text || '/driver-license.pdf', 'driver-license.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u2, 'CI synthetic verification', u2),
    (doc_d2c, f2, 'driver', d2c, null, 'driver_license', 'CI verified driver licence', f2::text || '/driver/' || d2c::text || '/' || doc_d2c::text || '/driver-license.pdf', 'driver-license.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u2, 'CI synthetic verification', u2),
    (doc_v2a_test, f2, 'vehicle', null, v2a, 'vehicle_test', 'CI verified vehicle inspection', f2::text || '/vehicle/' || v2a::text || '/' || doc_v2a_test::text || '/vehicle-test.pdf', 'vehicle-test.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u2, 'CI synthetic verification', u2),
    (doc_v2a_insurance, f2, 'vehicle', null, v2a, 'vehicle_insurance', 'CI verified vehicle insurance', f2::text || '/vehicle/' || v2a::text || '/' || doc_v2a_insurance::text || '/vehicle-insurance.pdf', 'vehicle-insurance.pdf', 'application/pdf', 128, current_date - 365, current_date + 365, 'verified', now(), u2, 'CI synthetic verification', u2);

  insert into public.tasks (id, fleet_id, title, assigned_driver_id, assigned_vehicle_id, status, created_by) values
    (t2a, f2, 'CI failed inspection', d2a, v2a, 'assigned', u2),
    (t2b, f2, 'CI expired license', d2b, v2b, 'assigned', u2),
    (t2c, f2, 'CI expired vehicle docs', d2c, v2c, 'assigned', u2);

  v_trip_id := public.start_trip_with_inspection(f2, t2a, d2a, v2a, 'A', 'B', failed_checklist);
  if v_trip_id is not null
     or exists (select 1 from public.trips where task_id = t2a)
     or not exists (select 1 from public.inspections where vehicle_id = v2a and passed = false)
     or not exists (select 1 from public.incidents where vehicle_id = v2a and status in ('open','investigating')) then
    raise exception 'Failed checklist test: safety block did not behave as expected';
  end if;
  insert into pg_temp.trucksafe_e2e_results values
    ('failed pre-trip checklist', 'PASS', 'Defect and incident recorded; no trip opened');

  begin
    perform public.start_trip_with_inspection(f2, t2b, d2b, v2b, 'A', 'B', good_checklist);
    raise exception 'Expired driver test unexpectedly opened a trip';
  exception when others then
    get stacked diagnostics msg = message_text;
    if msg ilike '%פג תוקף%' then
      insert into pg_temp.trucksafe_e2e_results values ('expired driver license', 'PASS', msg);
    else
      raise;
    end if;
  end;

  begin
    perform public.start_trip_with_inspection(f2, t2c, d2c, v2c, 'A', 'B', good_checklist);
    raise exception 'Expired vehicle document test unexpectedly opened a trip';
  exception when others then
    get stacked diagnostics msg = message_text;
    if msg ilike '%פג תוקף%' then
      insert into pg_temp.trucksafe_e2e_results values ('expired vehicle documents', 'PASS', msg);
    else
      raise;
    end if;
  end;
  -- Test the table CHECK constraints independently of the separate verification
  -- authority trigger. Disable only that trigger inside this rollback-only test
  -- transaction; it is re-enabled before the transaction ends.
  alter table public.road_restrictions disable trigger road_restrictions_guard_verification;

  begin
    insert into public.road_restrictions (
      fleet_id, road_name, restriction_type, direction, max_height_m,
      is_active, country_code, verification_status, structure_id, road_segment_id,
      lane_id, passage_length_m, measured_clearance_m, measurement_date,
      measurement_accuracy_cm, measurement_method, measurement_location_note,
      measurement_document_url, verified_at, verified_by, source_name, source_url,
      source_last_checked_at, verification_note, posted_clearance_status,
      posted_clearance_m, surveyor, measurement_coverage
    ) values (
      f1, 'CI bridge missing verifier', 'height', 'forward', 4.00,
      true, 'IL', 'verified', 'CI-STRUCTURE-001', 'CI-SEGMENT-001',
      'lane-1', 15.00, 4.25, current_date,
      0.5, 'laser survey', 'CI synthetic bridge measurement location',
      'https://example.invalid/measurement.pdf', now(), null, 'CI test authority',
      'https://example.invalid/bridge', now(), 'CI synthetic evidence fixture',
      'not_posted', null, 'CI surveyor',
      '{"both_sides_measured":true,"lane_center_measured":true,"left_edge_measured":true,"right_edge_measured":true,"hanging_installations_checked":true,"passage_center_measured":false}'::jsonb
    );
    raise exception 'Verified bridge without verifier unexpectedly inserted';
  exception when check_violation then
    insert into pg_temp.trucksafe_e2e_results values
      ('verified bridge requires verifier identity', 'PASS',
       'Database CHECK rejected a verified height row with verified_by NULL');
  end;

  begin
    insert into public.road_restrictions (
      fleet_id, road_name, restriction_type, direction, max_height_m,
      is_active, country_code, verification_status, structure_id, road_segment_id,
      lane_id, passage_length_m, measured_clearance_m, measurement_date,
      measurement_accuracy_cm, measurement_method, measurement_location_note,
      measurement_document_url, verified_at, verified_by, source_name, source_url,
      source_last_checked_at, verification_note, posted_clearance_status,
      posted_clearance_m, surveyor, measurement_coverage
    ) values (
      f1, 'CI bridge future measurement', 'height', 'forward', 4.00,
      true, 'IL', 'verified', 'CI-STRUCTURE-002', 'CI-SEGMENT-002',
      'lane-1', 15.00, 4.25, current_date + 1,
      0.5, 'laser survey', 'CI synthetic bridge measurement location',
      'https://example.invalid/measurement.pdf', now(), u1, 'CI test authority',
      'https://example.invalid/bridge', now(), 'CI synthetic evidence fixture',
      'not_posted', null, 'CI surveyor',
      '{"both_sides_measured":true,"lane_center_measured":true,"left_edge_measured":true,"right_edge_measured":true,"hanging_installations_checked":true,"passage_center_measured":false}'::jsonb
    );
    raise exception 'Verified bridge with future measurement date unexpectedly inserted';
  exception when check_violation then
    insert into pg_temp.trucksafe_e2e_results values
      ('verified bridge rejects future measurement date', 'PASS',
       'Database CHECK rejected a verified height row measured after the Israel-local current date');
  end;

  begin
    insert into public.road_restrictions (
      fleet_id, road_name, restriction_type, direction, max_height_m,
      is_active, country_code, verification_status, structure_id, road_segment_id,
      lane_id, passage_length_m, measured_clearance_m, measurement_date,
      measurement_accuracy_cm, measurement_method, measurement_location_note,
      measurement_document_url, verified_at, verified_by, source_name, source_url,
      source_last_checked_at, verification_note, posted_clearance_status,
      posted_clearance_m, surveyor, measurement_coverage
    ) values (
      f1, 'CI bridge missing coverage', 'height', 'forward', 4.00,
      true, 'IL', 'verified', 'CI-STRUCTURE-003', 'CI-SEGMENT-003',
      'lane-1', 15.00, 4.25, current_date,
      0.5, 'laser survey', 'CI synthetic bridge measurement location',
      'https://example.invalid/measurement.pdf', now(), u1, 'CI test authority',
      'https://example.invalid/bridge', now(), 'CI synthetic evidence fixture',
      'not_posted', null, 'CI surveyor', null
    );
    raise exception 'Verified bridge without measurement coverage unexpectedly inserted';
  exception when check_violation then
    insert into pg_temp.trucksafe_e2e_results values
      ('verified bridge requires complete measurement coverage', 'PASS',
       'Database CHECK rejected a verified height row without measurement_coverage');
  end;

  alter table public.road_restrictions enable trigger road_restrictions_guard_verification;

end
$test$;


do $israel_midnight_boundary_test$
begin
  -- Winter UTC+2: Israeli midnight is 22:00 UTC.
  if (timestamptz '2026-11-14 21:59:59.999+00' at time zone 'Asia/Jerusalem')::date <> date '2026-11-14'
     or (timestamptz '2026-11-14 22:00:00+00' at time zone 'Asia/Jerusalem')::date <> date '2026-11-15' then
    raise exception 'Israel winter midnight boundary calculation is incorrect';
  end if;

  -- Summer UTC+3: Israeli midnight is 21:00 UTC.
  if (timestamptz '2026-07-01 20:59:59.999+00' at time zone 'Asia/Jerusalem')::date <> date '2026-07-01'
     or (timestamptz '2026-07-01 21:00:00+00' at time zone 'Asia/Jerusalem')::date <> date '2026-07-02' then
    raise exception 'Israel summer midnight boundary calculation is incorrect';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('Israel winter and summer midnight boundaries', 'PASS',
     'Expiry calendar date changes at midnight in Asia/Jerusalem for UTC+2 and UTC+3');
end
$israel_midnight_boundary_test$;

do $referenced_evidence_delete_behavior$
declare
  evidence_user uuid := 'f8d0f66b-52e6-4e7e-a641-5c0f2f8eaf31';
  evidence_fleet uuid := 'b4fbe3c8-1a2f-4c7a-8c6e-6f9a1b0c2d61';
  evidence_vehicle uuid := 'e2d0f66b-52e6-4e7e-a641-5c0f2f8eaf31';
  evidence_incident uuid := '11000000-0000-4000-8000-000000000061';
  evidence_equipment uuid := '22000000-0000-4000-8000-000000000061';
  registration_object uuid := '33000000-0000-4000-8000-000000000061';
  lifting_chart_object uuid := '33000000-0000-4000-8000-000000000062';
  operating_manual_object uuid := '33000000-0000-4000-8000-000000000063';
  incident_photo_object uuid := '33000000-0000-4000-8000-000000000064';
  unused_registration_object uuid := '33000000-0000-4000-8000-000000000065';
  unused_incident_photo_object uuid := '33000000-0000-4000-8000-000000000066';
  registration_path text;
  lifting_chart_path text;
  operating_manual_path text;
  incident_photo_path text;
begin
  -- @auth-fixture evidence_user trucksafe-ci-evidence-guard@example.invalid

  perform set_config('request.jwt.claim.sub',evidence_user::text,true);
  perform set_config('request.jwt.claim.role','service_role',true);

  insert into public.fleets(id,name,owner_user_id)
  values(evidence_fleet,'CI evidence deletion guard fleet',evidence_user);

  insert into public.vehicles(
    id,fleet_id,registration_number,make,model,vehicle_type,status,
    test_due_at,insurance_due_at,registration_due_at,is_demo
  ) values(
    evidence_vehicle,evidence_fleet,'CI-EVIDENCE-001','Test','Truck','truck','available',
    current_date+365,current_date+365,current_date+365,false
  );

  registration_path := evidence_fleet::text || '/' || evidence_vehicle::text || '/registration.pdf';
  lifting_chart_path := evidence_fleet::text || '/' || evidence_vehicle::text || '/lifting-chart.pdf';
  operating_manual_path := evidence_fleet::text || '/' || evidence_vehicle::text || '/operating-manual.pdf';
  incident_photo_path := evidence_fleet::text || '/incidents/' || evidence_incident::text || '/photo.jpg';

  update public.vehicles
  set registration_document_path=registration_path
  where id=evidence_vehicle and fleet_id=evidence_fleet;

  insert into public.vehicle_special_equipment(
    id,fleet_id,vehicle_id,equipment_kind,
    lifting_chart_document_path,operating_manual_document_path
  ) values(
    evidence_equipment,evidence_fleet,evidence_vehicle,'crane',
    lifting_chart_path,operating_manual_path
  );

  insert into public.incidents(
    id,fleet_id,vehicle_id,incident_type,description,status,created_by,photo_path
  ) values(
    evidence_incident,evidence_fleet,evidence_vehicle,'other',
    'CI evidence reference fixture','open',evidence_user,incident_photo_path
  );

  insert into storage.objects(id,bucket_id,name,owner,metadata) values
    (registration_object,'vehicle-registrations',registration_path,evidence_user,'{}'::jsonb),
    (lifting_chart_object,'vehicle-registrations',lifting_chart_path,evidence_user,'{}'::jsonb),
    (operating_manual_object,'vehicle-registrations',operating_manual_path,evidence_user,'{}'::jsonb),
    (incident_photo_object,'incident-photos',incident_photo_path,evidence_user,'{}'::jsonb),
    (unused_registration_object,'vehicle-registrations',
      evidence_fleet::text || '/' || evidence_vehicle::text || '/unused.pdf',evidence_user,'{}'::jsonb),
    (unused_incident_photo_object,'incident-photos',
      evidence_fleet::text || '/incidents/unused.jpg',evidence_user,'{}'::jsonb);

  if not private.storage_object_is_referenced('vehicle-registrations',registration_path)
     or not private.storage_object_is_referenced('vehicle-registrations',lifting_chart_path)
     or not private.storage_object_is_referenced('vehicle-registrations',operating_manual_path)
     or not private.storage_object_is_referenced('incident-photos',incident_photo_path) then
    raise exception 'Referenced-evidence helper missed one or more document/photo reference types';
  end if;

  -- Supabase Storage forbids direct DELETE statements on storage.objects.
  -- Exercise the exact reference predicate used by Storage RLS policies instead.
  if private.storage_object_is_referenced('vehicle-registrations',registration_path) is not true
     or private.storage_object_is_referenced('vehicle-registrations',lifting_chart_path) is not true
     or private.storage_object_is_referenced('vehicle-registrations',operating_manual_path) is not true
     or private.storage_object_is_referenced('incident-photos',incident_photo_path) is not true then
    raise exception 'Referenced-evidence helper failed to protect a linked document or incident photo';
  end if;

  if private.storage_object_is_referenced(
       'vehicle-registrations',
       evidence_fleet::text || '/' || evidence_vehicle::text || '/unused.pdf'
     ) is not false
     or private.storage_object_is_referenced(
       'incident-photos',
       evidence_fleet::text || '/incidents/unused.jpg'
     ) is not false then
    raise exception 'Referenced-evidence helper incorrectly blocks an unreferenced file';
  end if;

  if not exists (
       select 1 from pg_policies
       where schemaname='storage' and tablename='objects'
         and policyname='vehicle_registrations_manager_delete'
         and cmd='DELETE'
         and lower(coalesce(qual,'')) like '%not private.storage_object_is_referenced%'
     )
     or not exists (
       select 1 from pg_policies
       where schemaname='storage' and tablename='objects'
         and policyname='incident_photos_member_delete_own'
         and cmd='DELETE'
         and lower(coalesce(qual,'')) like '%not private.storage_object_is_referenced%'
     ) then
    raise exception 'Storage DELETE policies do not deny deletion when evidence is referenced';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('referenced private evidence delete predicate','PASS',
     'The exact Storage RLS helper recognizes vehicle registration, lifting chart, operating manual and incident photo references');
  insert into pg_temp.trucksafe_e2e_results values
    ('unreferenced private evidence remains deletable','PASS',
     'The helper returns false for unreferenced files and both Storage DELETE policies use its negated predicate');
end
$referenced_evidence_delete_behavior$;


do $trip_rpc_security_contract$
declare
  v_oid oid;
  v_definition text;
  v_public_execute boolean;
begin
  -- These two public RPCs intentionally remain SECURITY DEFINER because
  -- their transactions update multiple RLS-protected fleet tables. The
  -- exposed warning is accepted only while the exact caller gates below
  -- remain true and anonymous/PUBLIC execution stays revoked.
  foreach v_oid in array array[
    'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure::oid,
    'public.finish_trip(uuid,uuid)'::regprocedure::oid
  ] loop
    select lower(pg_get_functiondef(v_oid)) into v_definition;

    if not (select prosecdef from pg_proc where oid = v_oid) then
      raise exception 'Trip RPC must remain SECURITY DEFINER under the reviewed authorization contract';
    end if;

    if not (select coalesce(proconfig, '{}'::text[]) @> array['search_path=""']::text[]
            from pg_proc where oid = v_oid) then
      raise exception 'Trip SECURITY DEFINER RPC must pin an empty search_path';
    end if;

    if has_function_privilege('anon', v_oid, 'EXECUTE')
       or has_function_privilege('authenticated', v_oid, 'EXECUTE') is false
       or has_function_privilege('service_role', v_oid, 'EXECUTE') is false then
      raise exception 'Trip RPC execution must be limited to authenticated and service_role, never anon';
    end if;

    select exists (
      select 1
      from pg_proc p
      cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
      where p.oid = v_oid
        and a.grantee = 0
        and a.privilege_type = 'EXECUTE'
    ) into v_public_execute;

    if v_public_execute then
      raise exception 'Trip RPC must not grant EXECUTE to PUBLIC';
    end if;

    if position('auth.uid()' in v_definition) = 0
       or position('private.is_fleet_member' in v_definition) = 0
       or position('private.has_fleet_role' in v_definition) = 0 then
      raise exception 'Trip RPC must authenticate the caller and validate active fleet membership and role';
    end if;
  end loop;

  if position('v_driver.user_id is distinct from v_user_id' in lower(pg_get_functiondef(
       'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure
     ))) = 0
     or position('v_driver.user_id is distinct from auth.uid()' in lower(pg_get_functiondef(
       'public.finish_trip(uuid,uuid)'::regprocedure
     ))) = 0 then
    raise exception 'Non-manager trip RPC access must remain bound to the assigned driver''s authenticated user';
  end if;

  insert into pg_temp.trucksafe_e2e_results values
    ('trip RPC SECURITY DEFINER authorization contract', 'PASS',
     'Reviewed RPCs pin an empty search_path, require authenticated fleet membership and role checks, bind driver actions to auth.uid(), and deny anon/PUBLIC execution');
end
$trip_rpc_security_contract$;

select scenario, outcome, detail from pg_temp.trucksafe_e2e_results order by scenario;

-- CI fixtures must never persist, even when all assertions pass.
rollback;
