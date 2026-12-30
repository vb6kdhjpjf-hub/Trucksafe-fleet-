-- Rollback-only daily work plan and measured load ledger integration tests.
-- Runs only against the dedicated TruckSafe Fleet Test project.
begin;
\ir ../../supabase/migrations/20261130140000_enforce_driver_license_expiry_on_work_assignments.sql
\ir ../../supabase/migrations/20261130160000_revalidate_driver_license_on_daily_plan_activation.sql
\ir ../../supabase/migrations/20261130170000_guard_vehicle_status_for_active_work.sql
\ir ../../supabase/migrations/20261130180000_prevent_vehicle_cross_workflow_conflicts.sql
-- Schema is provisioned by the dedicated Test-only migration rollout; this file is rollback-only behavior coverage.

create temporary table daily_load_test_results(scenario text primary key,outcome text not null) on commit drop;
create temporary table daily_driver_guard_fixture(fleet_id uuid,driver_id uuid,owner_id uuid,plan_id uuid) on commit drop;

do $test$
<<test_block>>
declare
  owner_id uuid := 'a1000000-0000-4000-8000-000000000001';
  driver_user_id uuid := 'a1000000-0000-4000-8000-000000000002';
  dispatcher_user_id uuid := 'a1000000-0000-4000-8000-000000000004';
  other_owner_id uuid := 'a1000000-0000-4000-8000-000000000003';
  fleet_id uuid := 'b1000000-0000-4000-8000-000000000001';
  other_fleet_id uuid := 'b1000000-0000-4000-8000-000000000002';
  driver_id uuid := 'c1000000-0000-4000-8000-000000000001';
  vehicle_id uuid := 'd1000000-0000-4000-8000-000000000001';
  plan_id uuid := 'e1000000-0000-4000-8000-000000000001';
  v_fixture_fleet_id uuid := 'b1000000-0000-4000-8000-000000000001';
  v_fixture_driver_id uuid := 'c1000000-0000-4000-8000-000000000001';
  created_plan_id uuid;
  replayed_plan_id uuid;
  distinct_plan_id uuid;
  plan_idempotency_key uuid := '11000000-0000-4000-8000-000000000010';
  plan_measurement_at timestamptz := now();
  plan_stops jsonb := '[{"operation_kind":"unload","address":"מרכז חלוקה א׳","planned_quantity_kg":2500},{"operation_kind":"load","address":"מרכז חלוקה ב׳","planned_quantity_kg":1500}]'::jsonb;
  created_stop_count integer;
  created_stop_id uuid;
  stop_unload uuid := 'f1000000-0000-4000-8000-000000000001';
  stop_load uuid := 'f1000000-0000-4000-8000-000000000002';
  stop_overunload uuid := 'f1000000-0000-4000-8000-000000000003';
  event_unload uuid := '11000000-0000-4000-8000-000000000001';
  event_load uuid := '11000000-0000-4000-8000-000000000002';
  result jsonb;
  msg text;
  rejected boolean;
  event_count integer;
  affected integer;
  observed_status text;
  active_plan_count integer;
begin
  -- @auth-fixture owner_id daily-owner@example.invalid
-- @auth-fixture driver_user_id daily-driver@example.invalid
-- @auth-fixture dispatcher_user_id daily-dispatcher@example.invalid
-- @auth-fixture other_owner_id daily-other-owner@example.invalid

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  insert into public.fleets(id,name,owner_user_id)
  values(fleet_id,'Daily Load Test Fleet',owner_id),
        (other_fleet_id,'Other Daily Load Test Fleet',other_owner_id);

  insert into public.fleet_members(fleet_id,user_id,role)
  values(fleet_id,owner_id,'owner'),(fleet_id,driver_user_id,'driver'),
        (fleet_id,dispatcher_user_id,'dispatcher')
  on conflict do nothing;

  insert into public.drivers(id,fleet_id,user_id,full_name,license_expires_at,status)
  values(driver_id,fleet_id,driver_user_id,'Daily Test Driver',current_date+365,'active');

  insert into public.vehicles(id,fleet_id,registration_number,vehicle_type,status,empty_weight_kg,gross_weight_kg,weight_per_axle_kg)
  values(vehicle_id,fleet_id,'DAILY-TEST-001','truck','available',9000,26000,10000);

  rejected := false;
  begin
    perform public.create_daily_work_plan(
      fleet_id,current_date+1,driver_id,vehicle_id,9000,26000,10000,21000,8500,now(),
      'weighbridge_ticket','WB-UNVERIFIED',
      '[{"operation_kind":"unload","address":"מרכז חלוקה","planned_quantity_kg":1000}]'::jsonb
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%verified%';
  end;
  if not rejected then raise exception 'An unverified vehicle was allowed into daily planning'; end if;
  insert into pg_temp.daily_load_test_results values('daily planning rejects a vehicle before registration verification','PASS');

  -- Synthetic privileged fixture update inside this rollback-only test; this is
  -- not a live Auth/service-role integration test and creates no persistent record.
  perform set_config('request.jwt.claim.role','service_role',true);
  update public.vehicles set registration_document_path=test_block.fleet_id::text||'/'||vehicle_id::text||'/registration.pdf'
    where public.vehicles.id=vehicle_id and public.vehicles.fleet_id=test_block.fleet_id;
  update public.vehicles set
    registration_verification_status='verified',
    registration_verified_at=now(),
    registration_verified_by=owner_id,
    registration_verification_note='Synthetic test fixture approval'
    where public.vehicles.id=vehicle_id and public.vehicles.fleet_id=test_block.fleet_id;
  perform set_config('request.jwt.claim.role','authenticated',true);
  rejected := false;
  begin
    perform public.create_daily_work_plan(
      fleet_id,current_date+1,driver_id,vehicle_id,8000,26000,10000,21000,8500,now(),
      'weighbridge_ticket','WB-FORGED-LIMIT',
      '[{"operation_kind":"unload","address":"מרכז חלוקה","planned_quantity_kg":1000}]'::jsonb
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%do not match%';
  end;
  if not rejected then raise exception 'A caller-supplied vehicle limit overrode the verified registration profile'; end if;
  insert into pg_temp.daily_load_test_results values('daily plan rejects caller-supplied limits that differ from the verified registration profile','PASS');

  -- The database must reject an expired licence even when the UI is bypassed.
  update public.drivers set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date-1
    where public.drivers.id=test_block.driver_id and public.drivers.fleet_id=test_block.fleet_id;
  if (select d.license_expires_at from public.drivers d where d.id=v_fixture_driver_id and d.fleet_id=v_fixture_fleet_id)
       >= (now() at time zone 'Asia/Jerusalem')::date then
    raise exception 'Daily-load fixture did not persist the intentionally expired driver licence';
  end if;
  if not exists (
    select 1 from pg_trigger t
    join pg_class c on c.oid=t.tgrelid
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relname='daily_work_plans'
      and t.tgname='validate_daily_work_plan_driver_eligibility'
      and not t.tgisinternal and t.tgenabled <> 'D'
  ) then
    raise exception 'Daily-plan driver eligibility trigger was not installed by the included migration';
  end if;
  rejected:=false;
  begin
    perform private.assert_driver_assignment_eligible(fleet_id,driver_id);
  exception when others then
    get stacked diagnostics msg=message_text;
    rejected:=msg ilike '%missing or expired%';
  end;
  if not rejected then
    raise exception 'Driver eligibility helper accepted the intentionally expired licence';
  end if;
  if exists (select 1 from public.daily_work_plans p
      where p.fleet_id=v_fixture_fleet_id and p.work_date=(now() at time zone 'Asia/Jerusalem')::date+1
        and p.driver_id=v_fixture_driver_id)
     or exists (select 1 from private.create_request_idempotency i
      where i.fleet_id=v_fixture_fleet_id and i.operation='create_daily_work_plan'
        and i.idempotency_key='11000000-0000-4000-8000-000000000012') then
    raise exception 'Expired-driver fixture unexpectedly has a pre-existing plan or idempotency record';
  end if;
  rejected:=false;
  begin
    insert into public.daily_work_plans (
      id,fleet_id,work_date,driver_id,vehicle_id,status,tare_weight_kg,
      registered_gross_limit_kg,registered_axle_limit_kg,current_gross_weight_kg,
      current_heaviest_axle_kg,measurement_at,measurement_source,measurement_reference,created_by
    ) values (
      'e1000000-0000-4000-8000-000000000099',v_fixture_fleet_id,(now() at time zone 'Asia/Jerusalem')::date+1,
      v_fixture_driver_id,vehicle_id,'planned',9000,26000,10000,10000,
      8500,now(),'weighbridge_ticket','expired-driver-direct-trigger-test',owner_id
    );
  exception when others then
    get stacked diagnostics msg=message_text;
    rejected:=msg ilike '%missing or expired%';
  end;
  if not rejected then
    raise exception 'Daily-plan eligibility trigger did not reject direct insert for expired driver';
  end if;
  rejected:=false;
  begin
    perform public.create_daily_work_plan(
      fleet_id,current_date+1,driver_id,vehicle_id,
      9000,26000,10000,21000,8500,plan_measurement_at,
      'weighbridge_ticket','WB-EXPIRED-DRIVER',plan_stops,
      '11000000-0000-4000-8000-000000000012'::uuid
    );
  exception when others then
    get stacked diagnostics msg=message_text;
    rejected:=msg ilike '%missing or expired%' or msg ilike '%expired or missing%';
  end;
  update public.drivers set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date+365
    where public.drivers.id=test_block.driver_id and public.drivers.fleet_id=test_block.fleet_id;
  if not rejected then raise exception 'Daily work plan accepted a driver with an expired licence'; end if;
  insert into pg_temp.daily_load_test_results values('daily work plan rejects an expired driver licence at the database boundary','PASS');

  created_plan_id := public.create_daily_work_plan(
    fleet_id,current_date+1,driver_id,vehicle_id,
    9000,26000,10000,21000,8500,plan_measurement_at,
    'weighbridge_ticket','WB-INITIAL-PLAN',plan_stops,plan_idempotency_key
  );
  replayed_plan_id := public.create_daily_work_plan(
    fleet_id,current_date+1,driver_id,vehicle_id,
    9000,26000,10000,21000,8500,plan_measurement_at,
    'weighbridge_ticket','WB-INITIAL-PLAN',plan_stops,plan_idempotency_key
  );
  if replayed_plan_id<>created_plan_id
     or (select count(*) from public.daily_work_plans where public.daily_work_plans.fleet_id=test_block.fleet_id and public.daily_work_plans.measurement_reference='WB-INITIAL-PLAN')<>1 then
    raise exception 'Repeated daily plan request did not return the original plan without duplication';
  end if;
  rejected:=false;
  begin
    perform public.create_daily_work_plan(
      fleet_id,current_date+1,driver_id,vehicle_id,
      9000,26000,10000,21000,8500,plan_measurement_at,
      'weighbridge_ticket','WB-IDEMPOTENCY-CHANGED',plan_stops,plan_idempotency_key
    );
  exception when others then
    get stacked diagnostics msg=message_text;
    rejected:=msg ilike '%different request%';
  end;
  if not rejected then raise exception 'Daily plan idempotency key accepted a different payload'; end if;
  update public.fleet_members set role='dispatcher'
  where public.fleet_members.fleet_id=test_block.fleet_id and public.fleet_members.user_id=test_block.driver_user_id;
  perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
  rejected:=false;
  begin
    perform public.create_daily_work_plan(
      fleet_id,current_date+1,driver_id,vehicle_id,
      9000,26000,10000,21000,8500,plan_measurement_at,
      'weighbridge_ticket','WB-INITIAL-PLAN',plan_stops,plan_idempotency_key
    );
  exception when others then
    get stacked diagnostics msg=message_text;
    rejected:=msg ilike '%different user%';
  end;
  if not rejected then raise exception 'A different fleet member reused another daily plan idempotency key'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  update public.fleet_members set role='driver'
  where public.fleet_members.fleet_id=test_block.fleet_id and public.fleet_members.user_id=test_block.driver_user_id;
  distinct_plan_id := public.create_daily_work_plan(
    fleet_id,current_date+1,driver_id,vehicle_id,
    9000,26000,10000,21000,8500,plan_measurement_at,
    'weighbridge_ticket','WB-INITIAL-PLAN',plan_stops,'11000000-0000-4000-8000-000000000011'::uuid
  );
  if distinct_plan_id=created_plan_id then raise exception 'A different daily plan idempotency key did not create a distinct plan'; end if;
  insert into pg_temp.daily_load_test_results values('daily plan creation replays same key, rejects changed payload and separates distinct keys','PASS');
  select count(*) into created_stop_count from public.daily_work_stops where public.daily_work_stops.plan_id=created_plan_id;
  if created_stop_count <> 2
     or (select status from public.daily_work_plans where id=created_plan_id) <> 'planned' then
    raise exception 'Atomic daily plan creation did not persist its ordered stops';
  end if;
  insert into pg_temp.daily_load_test_results values('manager creates a daily plan and all ordered stops atomically with verified initial weights','PASS');

  -- Reuse Fleet A driver/vehicle UUIDs while claiming Fleet B as the target.
  -- The call must fail and must not create a plan or stops in either fleet.
  rejected := false;
  begin
    perform public.create_daily_work_plan(
      other_fleet_id,current_date+1,driver_id,vehicle_id,
      9000,26000,10000,21000,8500,now(),
      'weighbridge_ticket','WB-CROSS-FLEET-CREATE',
      '[{"operation_kind":"unload","address":"Cross-fleet probe","planned_quantity_kg":1000}]'::jsonb
    );
  exception when others then
    rejected := true;
  end;
  if not rejected
     or exists(select 1 from public.daily_work_plans p
               where p.fleet_id=other_fleet_id
                 and p.created_by=owner_id
                 and p.measurement_reference='WB-CROSS-FLEET-CREATE')
     or exists(select 1 from public.daily_work_plans p
               where p.fleet_id=test_block.fleet_id
                 and p.measurement_reference='WB-CROSS-FLEET-CREATE') then
    raise exception 'Cross-fleet daily plan creation with foreign fleet UUIDs was not rejected without side effects';
  end if;
  insert into pg_temp.daily_load_test_results
  values('daily plan creation rejects a foreign fleet ID combined with same-fleet driver and vehicle UUIDs without side effects','PASS');

  perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
  rejected := false;
  begin
    perform public.create_daily_work_plan(
      fleet_id,current_date+1,driver_id,vehicle_id,9000,26000,10000,21000,8500,now(),
      'weighbridge_ticket','WB-DRIVER-CREATE',
      '[{"operation_kind":"unload","address":"מרכז חלוקה","planned_quantity_kg":1000}]'::jsonb
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%Only an authorized fleet manager%';
  end;
  if not rejected then raise exception 'Assigned driver was able to create a daily work plan'; end if;
  insert into pg_temp.daily_load_test_results values('assigned driver cannot create or reassign fleet work plans','PASS');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);





  insert into public.daily_work_plans(
    id,fleet_id,work_date,driver_id,vehicle_id,status,
    tare_weight_kg,registered_gross_limit_kg,registered_axle_limit_kg,
    current_gross_weight_kg,current_heaviest_axle_kg,
    measurement_at,measurement_source,measurement_reference,created_by
  ) values (
    plan_id,fleet_id,current_date,driver_id,vehicle_id,'active',
    9000,26000,10000,21000,8500,
    now(),'weighbridge_ticket','WB-DAILY-001',owner_id
  );

  insert into public.daily_work_stops(id,fleet_id,plan_id,sequence_no,operation_kind,address,planned_quantity_kg)
  values
    (stop_unload,fleet_id,plan_id,1,'unload','לקוח א׳',3000),
    (stop_load,fleet_id,plan_id,2,'load','לקוח ב׳',2000),
    (stop_overunload,fleet_id,plan_id,3,'unload','בדיקת פריקה עודפת',10000);

  perform set_config('request.jwt.claim.sub',driver_user_id::text,true);

  result := public.record_daily_load_operation(
    fleet_id,plan_id,stop_unload,event_unload,'unload',3000,18000,7200,
    now(),'certified_onboard_scale','SCALE-001',0
  );
  if (result->>'current_gross_weight_kg')::bigint <> 18000
     or (result->>'load_revision')::integer <> 1 then
    raise exception 'First unload did not update the daily load snapshot';
  end if;
  insert into pg_temp.daily_load_test_results values('driver can complete assigned unloading stop with fresh measured gross and axle loads','PASS');

  rejected := false;
  begin
    perform public.record_daily_load_operation(
      fleet_id,plan_id,stop_unload,event_unload,'unload',3000,15000,7000,
      now(),'certified_onboard_scale','SCALE-DUP',1
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%Duplicate%';
  end;
  if not rejected then raise exception 'Duplicate event was not rejected'; end if;
  insert into pg_temp.daily_load_test_results values('duplicate event cannot apply a load change twice','PASS');

  rejected := false;
  begin
    perform public.record_daily_load_operation(
      fleet_id,plan_id,stop_load,'11000000-0000-4000-8000-000000000003'::uuid,
      'load',1000,19000,8000,now(),'certified_onboard_scale','SCALE-STALE',0
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%Stale%';
  end;
  if not rejected then raise exception 'Stale revision was not rejected'; end if;
  insert into pg_temp.daily_load_test_results values('stale concurrent update is rejected','PASS');

  rejected := false;
  begin
    perform public.record_daily_load_operation(
      fleet_id,plan_id,stop_load,'11000000-0000-4000-8000-000000000004'::uuid,
      'load',1000,19000,11000,now(),'certified_onboard_scale','SCALE-AXLE',1
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%axle%';
  end;
  if not rejected then raise exception 'Overloaded axle reading was not rejected'; end if;
  insert into pg_temp.daily_load_test_results values('measured axle overload is rejected','PASS');

  rejected := false;
  begin
    perform public.record_daily_load_operation(
      fleet_id,plan_id,stop_overunload,'11000000-0000-4000-8000-000000000005'::uuid,
      'unload',10000,8000,4000,now(),'certified_onboard_scale','SCALE-EMPTY',1
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%remaining cargo%';
  end;
  if not rejected then raise exception 'Unloading below tare was not rejected'; end if;
  insert into pg_temp.daily_load_test_results values('unloading beyond remaining cargo is rejected','PASS');

  result := public.record_daily_load_operation(
    fleet_id,plan_id,stop_load,event_load,'load',2000,20000,9000,
    now(),'weighbridge_ticket','WB-DAILY-002',1
  );
  if (result->>'current_gross_weight_kg')::bigint <> 20000
     or (result->>'load_revision')::integer <> 2 then
    raise exception 'Second stop did not build on the first stop load state';
  end if;
  if (select count(*) from public.daily_load_events e where e.plan_id=test_block.plan_id) <> 2 then
    raise exception 'Expected exactly two append-only load events';
  end if;
  if (select current_gross_weight_kg from public.daily_work_plans where id=test_block.plan_id) <> 20000 then
    raise exception 'Daily load snapshot is not equal to final event state';
  end if;
  insert into pg_temp.daily_load_test_results values('multiple stops update one daily load snapshot in order','PASS');

  rejected := false;
  begin
    perform public.record_daily_load_operation(
      other_fleet_id,plan_id,stop_load,'11000000-0000-4000-8000-000000000006'::uuid,
      'load',1000,21000,9000,now(),'certified_onboard_scale','SCALE-CROSS',2
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%not found%';
  end;
  if not rejected then raise exception 'Cross-fleet plan access was not rejected'; end if;
  insert into pg_temp.daily_load_test_results values('daily plan cannot be accessed across fleets','PASS');

  -- Resolve every physical stop before closing this synthetic run. The two
  -- measured load operations are completed in this fixture; the untouched
  -- third stop is explicitly skipped through the audited driver RPC.
  update public.daily_work_stops as dws
     set status='completed',updated_at=now()
   where dws.fleet_id=test_block.fleet_id and dws.plan_id=test_block.plan_id
     and dws.id in (test_block.stop_unload,test_block.stop_load);
  perform public.skip_daily_work_stop(
    test_block.fleet_id,test_block.plan_id,test_block.stop_overunload,
    'Synthetic test fixture: no unloading was required at this stop'
  );

  update public.daily_work_plans as dwp set status='completed' where dwp.id=test_block.plan_id;

  -- A daily plan must not activate while an open shipment already reserves its vehicle.
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  insert into public.shipments(fleet_id,customer_name,status,assigned_vehicle_id,created_by)
  values(test_block.fleet_id,'Cross-workflow shipment fixture','planned',test_block.vehicle_id,test_block.owner_id);
  rejected := false;
  begin
    perform public.activate_daily_work_plan(fleet_id,created_plan_id);
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%open shipment%';
  end;
  if not rejected then raise exception 'Daily plan activated while an open shipment reserved the vehicle'; end if;
  delete from public.shipments s
  where s.fleet_id=test_block.fleet_id and s.customer_name='Cross-workflow shipment fixture';

  -- A daily plan must also wait for an already-assigned task to be cleared.
  insert into public.tasks(fleet_id,title,assigned_driver_id,assigned_vehicle_id,status,created_by)
  values(test_block.fleet_id,'Cross-workflow task fixture',test_block.driver_id,test_block.vehicle_id,'assigned',test_block.owner_id);
  rejected := false;
  begin
    perform public.activate_daily_work_plan(fleet_id,created_plan_id);
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%assigned or in-progress task%';
  end;
  if not rejected then raise exception 'Daily plan activated while an assigned task reserved the vehicle'; end if;
  delete from public.tasks t
  where t.fleet_id=test_block.fleet_id and t.title='Cross-workflow task fixture';

  -- A planned assignment prevents ordinary licence expiry. Verify that
  -- guard first, then simulate a legacy/out-of-band expiry write with triggers
  -- disabled only for this one rollback-only fixture update; activation must
  -- independently revalidate and reject the now-expired licence.
  rejected := false;
  begin
    update public.drivers
       set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date-1
     where public.drivers.id=test_block.driver_id
       and public.drivers.fleet_id=test_block.fleet_id;
  exception when check_violation then
    get stacked diagnostics msg=message_text;
    rejected := msg ilike '%cannot be expired or cleared%';
  end;
  if not rejected then
    raise exception 'Driver licence expiry was not blocked while planned work remained';
  end if;
  insert into pg_temp.daily_load_test_results
  values('driver licence cannot expire while planned operational work remains','PASS');

  execute 'ALTER TABLE public.drivers DISABLE TRIGGER prevent_driver_licence_expiry_with_reserved_work';
  update public.drivers
     set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date-1
   where public.drivers.id=test_block.driver_id
     and public.drivers.fleet_id=test_block.fleet_id;
  execute 'ALTER TABLE public.drivers ENABLE TRIGGER prevent_driver_licence_expiry_with_reserved_work';
  if (select d.license_expires_at from public.drivers d
      where d.id=v_fixture_driver_id and d.fleet_id=v_fixture_fleet_id)
       >= (now() at time zone 'Asia/Jerusalem')::date then
    raise exception 'Out-of-band fixture update did not persist the expired licence';
  end if;
  if not exists (
    select 1 from pg_trigger t
    join pg_class c on c.oid=t.tgrelid
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relname='daily_work_plans'
      and t.tgname='validate_daily_work_plan_activation_driver'
      and not t.tgisinternal and t.tgenabled in ('O','A')
  ) then
    raise exception 'Daily-plan activation licence revalidation trigger is missing or disabled';
  end if;
  rejected := false;
  begin
    perform private.assert_driver_assignment_eligible(fleet_id,driver_id);
  exception when others then
    get stacked diagnostics msg=message_text;
    rejected := msg ilike '%missing or expired%';
  end;
  if not rejected then
    raise exception 'Driver eligibility helper did not detect the expired licence after the out-of-band update';
  end if;

  perform set_config('request.jwt.claim.sub',dispatcher_user_id::text,true);
  rejected := false;
  msg := null;
  begin
    perform public.activate_daily_work_plan(fleet_id,created_plan_id);
  exception when others then
    get stacked diagnostics msg=message_text;
    rejected := msg ilike '%missing or expired%' or msg ilike '%expired or missing%';
  end;
  if not rejected then
    raise exception 'Daily plan activation did not reject the expired licence; actual error: %',
      coalesce(msg,'<no error raised>');
  end if;
  insert into pg_temp.daily_load_test_results
  values('daily work plan activation rechecks driver licence expiry at the database boundary','PASS');

  update public.drivers
     set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date+365
   where public.drivers.id=test_block.driver_id
     and public.drivers.fleet_id=test_block.fleet_id;

  -- Dispatchers are explicitly included in the activation policy. Activate
  -- the primary plan as dispatcher; the same plan is then used by load tests.
  result := jsonb_build_object('plan_id',public.activate_daily_work_plan(fleet_id,created_plan_id));
  if result->>'plan_id' <> created_plan_id::text then
    raise exception 'Authorized dispatcher could not activate a verified daily plan';
  end if;
  insert into pg_temp.daily_load_test_results values('same-fleet dispatcher can activate a verified daily work plan','PASS');

  -- Use the privileged rollback-only fixture role so RLS does not turn the
  -- UPDATE into a silent zero-row no-op before the constraint trigger runs.
  perform set_config('request.jwt.claim.role','service_role',true);
  rejected := false;
  begin
    set constraints vehicles_active_work_status_consistency immediate;
    update public.vehicles
       set status='maintenance'
     where public.vehicles.id=test_block.vehicle_id
       and public.vehicles.fleet_id=test_block.fleet_id;
    if not found then raise exception 'Daily-plan maintenance fixture did not update its vehicle'; end if;
    set constraints vehicles_active_work_status_consistency deferred;
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%active daily work plan%';
  end;
  perform set_config('request.jwt.claim.role','authenticated',true);
  if not rejected then
    raise exception 'Vehicle entered maintenance while an active daily work plan still referenced it';
  end if;
  insert into pg_temp.daily_load_test_results
  values('vehicle cannot enter maintenance while an active daily work plan references it','PASS');

  -- The same committed-work protection applies to administrative deactivation.
  perform set_config('request.jwt.claim.role','service_role',true);
  rejected := false;
  begin
    set constraints vehicles_active_work_status_consistency immediate;
    update public.vehicles
       set status='inactive'
     where public.vehicles.id=test_block.vehicle_id
       and public.vehicles.fleet_id=test_block.fleet_id;
    if not found then raise exception 'Daily-plan deactivation fixture did not update its vehicle'; end if;
    set constraints vehicles_active_work_status_consistency deferred;
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%active daily work plan%';
  end;
  perform set_config('request.jwt.claim.role','authenticated',true);
  if not rejected then
    raise exception 'Vehicle became inactive while an active daily work plan still referenced it';
  end if;
  insert into pg_temp.daily_load_test_results
  values('vehicle cannot become inactive while an active daily work plan references it','PASS');

  select id into created_stop_id from public.daily_work_stops
  where public.daily_work_stops.plan_id=created_plan_id and public.daily_work_stops.fleet_id=test_block.fleet_id order by public.daily_work_stops.sequence_no limit 1;
  perform set_config('request.jwt.claim.role','service_role',true);
  update public.vehicles set registration_verification_status='pending'
    where public.vehicles.id=vehicle_id and public.vehicles.fleet_id=test_block.fleet_id;
  perform set_config('request.jwt.claim.role','authenticated',true);
  perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
  rejected := false;
  begin
    perform public.record_daily_load_operation(
      fleet_id,created_plan_id,created_stop_id,'11000000-0000-4000-8000-000000000099'::uuid,
      'unload',2500,18500,7200,now(),'weighbridge_ticket','WB-CHANGED-REG',0
    );
  exception when others then
    get stacked diagnostics msg = message_text;
    rejected := msg ilike '%re-verification%';
  end;
  if not rejected then raise exception 'Load update continued after vehicle registration approval was withdrawn'; end if;
  insert into pg_temp.daily_load_test_results values('active load operations fail closed when vehicle registration approval is withdrawn','PASS');

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claim.role','service_role',true);
  update public.vehicles set registration_verification_status='verified'
    where public.vehicles.id=vehicle_id and public.vehicles.fleet_id=test_block.fleet_id;
  perform set_config('request.jwt.claim.role','authenticated',true);
  perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
  result := public.record_daily_load_operation(
    fleet_id,created_plan_id,created_stop_id,'11000000-0000-4000-8000-000000000100'::uuid,
    'unload',2500,18500,7200,now(),'weighbridge_ticket','WB-PLAN-STOP-001',0
  );
  if (result->>'current_gross_weight_kg')::bigint <> 18500 then
    raise exception 'New daily plan did not accept the measured first stop';
  end if;
  insert into pg_temp.daily_load_test_results values('driver completes first stop on a newly activated daily plan','PASS');

  if has_table_privilege('authenticated','public.daily_work_plans','INSERT')
     or has_table_privilege('authenticated','public.daily_work_plans','UPDATE')
     or has_table_privilege('authenticated','public.daily_work_plans','DELETE')
     or has_table_privilege('authenticated','public.daily_work_stops','INSERT')
     or has_table_privilege('authenticated','public.daily_work_stops','UPDATE')
     or has_table_privilege('authenticated','public.daily_work_stops','DELETE')
     or not has_table_privilege('authenticated','public.daily_work_plans','SELECT')
     or not has_table_privilege('authenticated','public.daily_work_stops','SELECT') then
    raise exception 'Daily plan and stop tables must be read-only to authenticated clients';
  end if;
  insert into pg_temp.daily_load_test_results values('daily plans and stops are read-only to browser clients; writes require authorized RPCs','PASS');

  if has_table_privilege('authenticated','public.daily_load_events','INSERT')
     or has_table_privilege('authenticated','public.daily_load_events','UPDATE')
     or has_table_privilege('authenticated','public.daily_load_events','DELETE')
     or not has_table_privilege('authenticated','public.daily_load_events','SELECT')
     or not has_function_privilege('authenticated','public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)','EXECUTE')
     or has_function_privilege('anon','public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)','EXECUTE')
     or has_function_privilege('authenticated','public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb)','EXECUTE')
     or not has_function_privilege('authenticated','public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb,uuid)','EXECUTE')
     or has_function_privilege('anon','public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb)','EXECUTE')
     or has_function_privilege('anon','public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb,uuid)','EXECUTE')
     or has_table_privilege('authenticated','private.create_request_idempotency','SELECT')
     or has_table_privilege('anon','private.create_request_idempotency','SELECT')
     or has_table_privilege('service_role','private.create_request_idempotency','SELECT')
     or not has_function_privilege('authenticated','public.activate_daily_work_plan(uuid,uuid)','EXECUTE')
     or has_function_privilege('anon','public.activate_daily_work_plan(uuid,uuid)','EXECUTE') then
    raise exception 'Daily load ledger privileges are not safely scoped';
  end if;
  insert into pg_temp.daily_load_test_results values('load event ledger is read-only to clients and writable only through RPC','PASS');

  insert into pg_temp.daily_driver_guard_fixture(fleet_id,driver_id,owner_id,plan_id)
  values(fleet_id,driver_id,owner_id,created_plan_id);
end
$test$;

-- Force the deferred constraint trigger to run during the following rollback-only test.
SET CONSTRAINTS drivers_active_trip_state_consistency IMMEDIATE;

do $driver_guard_test$
declare
  v_fleet_id uuid;
  v_driver_id uuid;
  v_owner_id uuid;
  v_plan_id uuid;
  v_active_plans integer;
  v_affected integer;
  v_stop_id uuid;
  v_stop_plan_id uuid;
  rejected boolean := false;
begin
  select fleet_id,driver_id,owner_id,plan_id
    into v_fleet_id,v_driver_id,v_owner_id,v_plan_id
  from pg_temp.daily_driver_guard_fixture;

  if not exists (
    select 1 from supabase_migrations.schema_migrations
    where name='test_reapply_driver_constraint_trigger_daily_plan_guard_v5'
  ) then
    raise exception 'CI Test database is missing the driver constraint-trigger guard migration v4';
  end if;

  if position('daily_work_plans' in pg_get_functiondef(
    'private.check_driver_state_after_driver_change()'::regprocedure
  )) = 0
     or position('v_has_active_plan' in pg_get_functiondef(
       'private.check_driver_state_after_driver_change()'::regprocedure
     )) = 0 then
    raise exception 'Driver constraint trigger is missing the active daily-plan guard';
  end if;

  perform set_config('request.jwt.claim.sub',v_owner_id::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  select count(*) into v_active_plans
  from public.daily_work_plans p
  where p.driver_id=v_driver_id and p.fleet_id=v_fleet_id and p.status='active';
  if v_active_plans < 1 then
    raise exception 'Driver guard test fixture has no active daily work plan (driver %, fleet %)', v_driver_id, v_fleet_id;
  end if;

  begin
    set constraints drivers_active_trip_state_consistency immediate;
    update public.drivers d set status='off_duty'
    where d.id=v_driver_id and d.fleet_id=v_fleet_id;
    get diagnostics v_affected = row_count;
    if v_affected <> 1 then
      raise exception 'Driver guard test update affected % rows instead of one', v_affected;
    end if;
  exception when others then
    if SQLSTATE <> '23514' then
      raise;
    end if;
    rejected := true;
  end;
  if not rejected then
    raise exception 'Driver deactivation was allowed while an active daily work plan existed';
  end if;
  if (select d.status from public.drivers d where d.id=v_driver_id and d.fleet_id=v_fleet_id) <> 'active' then
    raise exception 'Driver status changed despite an active daily work plan';
  end if;
  insert into pg_temp.daily_load_test_results values('driver cannot be deactivated while an assigned daily work plan is active','PASS');

  -- Resolve pending stops for active plans through the audited RPC before
  -- completing them. Planned-but-never-started plans are cancelled as fixtures.
  for v_stop_plan_id,v_stop_id in
    select s.plan_id,s.id
    from public.daily_work_stops s
    join public.daily_work_plans p on p.id=s.plan_id and p.fleet_id=s.fleet_id
    where s.fleet_id=v_fleet_id and p.driver_id=v_driver_id
      and p.status='active' and s.status in ('pending','in_progress')
    order by p.work_date,s.sequence_no
  loop
    perform public.skip_daily_work_stop(
      v_fleet_id,v_stop_plan_id,v_stop_id,
      'Synthetic test fixture: stop intentionally not executed'
    );
  end loop;
  update public.daily_work_plans
     set status='completed'
   where fleet_id=v_fleet_id and driver_id=v_driver_id and status='active';
  update public.daily_work_plans
     set status='cancelled'
   where fleet_id=v_fleet_id and driver_id=v_driver_id and status='planned';
  -- Completing/cancelling plans does not implicitly complete linked dispatch tasks.
  -- Mark every fixture task attached to this driver's plans completed.
  update public.tasks t
     set status='completed',updated_at=now()
   where t.fleet_id=v_fleet_id
     and t.id in (
       select dpt.task_id
       from public.daily_work_plan_tasks dpt
       join public.daily_work_plans p on p.id=dpt.plan_id and p.fleet_id=dpt.fleet_id
       where dpt.fleet_id=v_fleet_id and p.driver_id=v_driver_id
     )
     and t.status in ('pending','assigned','in_progress');
  if exists (
    select 1 from public.daily_work_plans p
    where p.fleet_id=v_fleet_id and p.driver_id=v_driver_id
      and p.status in ('planned','active')
  ) then
    raise exception 'Daily-plan fixture still has a planned or active plan after completion/cancellation';
  end if;
  if exists (
    select 1 from public.tasks t
    where t.fleet_id=v_fleet_id and t.assigned_driver_id=v_driver_id
      and t.status in ('pending','assigned','in_progress')
  ) then
    raise exception 'Daily-plan fixture still has reserved tasks after completion';
  end if;
  update public.drivers d set status='off_duty' where d.id=v_driver_id and d.fleet_id=v_fleet_id;
  if (select d.status from public.drivers d where d.id=v_driver_id and d.fleet_id=v_fleet_id) <> 'off_duty' then
    raise exception 'Driver could not be deactivated after the assigned daily work plan was completed';
  end if;
  insert into pg_temp.daily_load_test_results values('driver can be deactivated after all assigned daily work plans are completed','PASS');
end
$driver_guard_test$;

select scenario,outcome from pg_temp.daily_load_test_results order by scenario;
rollback;
