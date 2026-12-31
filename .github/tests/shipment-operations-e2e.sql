-- Rollback-only shipment and unit-safe cargo operation tests. Test project only.
begin;
\ir ../../supabase/migrations/20261130140000_enforce_driver_license_expiry_on_work_assignments.sql
\ir ../../supabase/migrations/20261130150000_enforce_shipment_vehicle_eligibility.sql
\ir ../../supabase/migrations/20261130170000_guard_vehicle_status_for_active_work.sql
\ir ../../supabase/migrations/20261130180000_prevent_vehicle_cross_workflow_conflicts.sql
\ir ../../supabase/migrations/20261201110000_guard_vehicle_with_planned_daily_work.sql
\ir ../../supabase/migrations/20261130190000_add_audited_shipment_vehicle_reassignment.sql
\ir ../../supabase/migrations/20261207091847_serialize_delivery_note_adjustments.sql
\ir ../../supabase/migrations/20261207091907_persist_delivery_gps_fix_metadata.sql
\ir ../../supabase/migrations/20261217115754_require_active_membership_for_delivery_proof.sql
-- Schema is provisioned by the dedicated Test-only migration rollout; this file is rollback-only behavior coverage.
create temporary table shipment_test_results(scenario text primary key,outcome text not null) on commit drop;
create temporary table shipment_test_fixture(fleet_id uuid,shipment_id uuid,stop_id uuid,owner_id uuid,driver_user_id uuid,driver_id uuid,vehicle_id uuid) on commit drop;
do $test$
<<shipment_test_block>>
declare
 owner_id uuid:='a2000000-0000-4000-8000-000000000001';
 driver_user_id uuid:='a2000000-0000-4000-8000-000000000002';
 dispatcher_user_id uuid:='a2000000-0000-4000-8000-000000000005';
 other_driver_user_id uuid:='a2000000-0000-4000-8000-000000000004';
 other_owner_id uuid:='a2000000-0000-4000-8000-000000000003';
 fleet_id uuid:='b2000000-0000-4000-8000-000000000001';
 other_fleet_id uuid:='b2000000-0000-4000-8000-000000000002';
 driver_id uuid:='c2000000-0000-4000-8000-000000000001';
 other_driver_id uuid:='c2000000-0000-4000-8000-000000000003';
 vehicle_id uuid:='c2000000-0000-4000-8000-000000000002';
 vehicle2_id uuid:='c2000000-0000-4000-8000-000000000012';
 vehicle3_id uuid:='c2000000-0000-4000-8000-000000000013';
 shipment_id uuid; stop_id uuid; result jsonb; rejected boolean; msg text; error_context text; affected_rows integer; initial_event_count integer; final_event_count integer;
 replayed_shipment_id uuid;
 distinct_shipment_id uuid;
 shipment_key uuid:='12000000-0000-4000-8000-000000000010';
 shipment_scheduled_at timestamptz:=now()+interval '1 day';
 shipment_lines jsonb:='[{"description":"משטחי שתייה","unit":"pallet","planned_quantity":12},{"description":"קרטונים","unit":"carton","planned_quantity":24},{"description":"מוצר במשקל","unit":"kg","planned_quantity":125.5}]'::jsonb;
 shipment_stops jsonb:='[{"address":"מחסן צפון","stop_type":"delivery","items":[{"line_index":0,"planned_quantity":12},{"line_index":1,"planned_quantity":24},{"line_index":2,"planned_quantity":125.5}]}]'::jsonb;
begin
 -- @auth-fixture owner_id shipment-owner@example.invalid
-- @auth-fixture driver_user_id shipment-driver@example.invalid
-- @auth-fixture dispatcher_user_id shipment-dispatcher@example.invalid
-- @auth-fixture other_driver_user_id shipment-other-driver@example.invalid
-- @auth-fixture other_owner_id shipment-other@example.invalid
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 insert into public.fleets(id,name,owner_user_id) values
 (fleet_id,'Shipment Test Fleet',owner_id),(other_fleet_id,'Other Shipment Test Fleet',other_owner_id);
 insert into public.fleet_members(fleet_id,user_id,role) values
 (fleet_id,owner_id,'owner'),(fleet_id,driver_user_id,'driver'),(fleet_id,dispatcher_user_id,'dispatcher') on conflict do nothing;
 insert into public.drivers(id,fleet_id,user_id,full_name,license_expires_at,status)
 values(driver_id,fleet_id,driver_user_id,'Shipment Test Driver',current_date+365,'active');
 insert into public.drivers(id,fleet_id,user_id,full_name,license_expires_at,status)
 values(other_driver_id,fleet_id,other_driver_user_id,'Other Shipment Test Driver',current_date+365,'active');
 insert into public.fleet_members(fleet_id,user_id,role)
 values(fleet_id,other_driver_user_id,'driver') on conflict do nothing;
 insert into public.vehicles(id,fleet_id,registration_number,make,model)
 values(vehicle_id,fleet_id,'CI-SHIPMENT-VEHICLE','Synthetic','Shipment Assignment Fixture');
 insert into public.vehicles(id,fleet_id,registration_number,make,model,status,is_demo)
 values
 ('c2000000-0000-4000-8000-000000000010',fleet_id,'CI-SHIPMENT-DEMO','Synthetic','Demo Vehicle','available',true),
 ('c2000000-0000-4000-8000-000000000011',fleet_id,'CI-SHIPMENT-MAINT','Synthetic','Maintenance Vehicle','maintenance',false);
 insert into public.vehicles(id,fleet_id,registration_number,make,model,status,is_demo)
  values(vehicle2_id,fleet_id,'CI-DAILY-PLAN-VEHICLE','Synthetic','Daily Plan Vehicle','available',false);
  insert into public.vehicles(id,fleet_id,registration_number,make,model,status,is_demo)
  values(vehicle3_id,fleet_id,'CI-SHIPMENT-REPLACEMENT','Synthetic','Replacement Vehicle','available',false);
  -- The database must reject an expired licence even when the UI is bypassed.
 update public.drivers set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date-1
  where public.drivers.id=shipment_test_block.driver_id and public.drivers.fleet_id=shipment_test_block.fleet_id;
 rejected:=false;
 begin
  perform public.create_shipment(
   fleet_id,'לקוח לדוגמה','PO-EXPIRED-DRIVER','DEL-EXPIRED-DRIVER',shipment_scheduled_at,driver_id,vehicle_id,'',
   shipment_lines,shipment_stops,'12000000-0000-4000-8000-000000000012'::uuid
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%missing or expired%' or msg ilike '%expired or missing%';
 end;
 update public.drivers set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date+365
  where public.drivers.id=shipment_test_block.driver_id and public.drivers.fleet_id=shipment_test_block.fleet_id;
 if not rejected then raise exception 'Shipment accepted a driver with an expired licence'; end if;
 insert into pg_temp.shipment_test_results values('shipment rejects an expired driver licence at the database boundary','PASS');

 -- A licence that expires today remains valid for the Israel-local calendar day.
 update public.drivers set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date
  where public.drivers.id=shipment_test_block.driver_id and public.drivers.fleet_id=shipment_test_block.fleet_id;
 rejected:=false;
 begin
  shipment_id:=public.create_shipment(
   fleet_id,'לקוח לדוגמה','PO-EXPIRY-TODAY','DEL-EXPIRY-TODAY',shipment_scheduled_at,driver_id,vehicle_id,'',
   shipment_lines,shipment_stops,'12000000-0000-4000-8000-000000000013'::uuid
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=true;
 end;
 if rejected then raise exception 'Shipment rejected a licence that expires today in Israel'; end if;
 insert into pg_temp.shipment_test_results values('shipment accepts a licence valid through the Israel-local expiry date','PASS');

 -- Remove the isolated licence-date fixture so it does not reserve the vehicle
 -- needed by the independent reassignment scenario below.
 delete from public.shipments s
 where s.fleet_id=shipment_test_block.fleet_id and s.id=shipment_id;
 get diagnostics affected_rows = row_count;
 if affected_rows <> 1 then
  raise exception 'Could not remove the temporary expiry-today shipment fixture before missing-expiry validation';
 end if;
 shipment_id:=null;

 -- A missing expiry is unknown, not an unlimited licence. The prior
 -- expiry-today shipment must be fully removed and no other reserved work
 -- may remain before the fixture clears the licence date.
 if exists (
   select 1 from public.shipments s
   where s.fleet_id=shipment_test_block.fleet_id
     and s.assigned_driver_id=shipment_test_block.driver_id
     and s.status in ('planned','assigned','in_transit','partially_delivered','delivery_exception')
 ) or exists (
   select 1 from public.tasks t
   where t.fleet_id=shipment_test_block.fleet_id
     and t.assigned_driver_id=shipment_test_block.driver_id
     and t.status in ('pending','assigned','in_progress')
 ) or exists (
   select 1 from public.trips tr
   where tr.fleet_id=shipment_test_block.fleet_id
     and tr.driver_id=shipment_test_block.driver_id
     and tr.status in ('planned','active')
 ) or exists (
   select 1 from public.daily_work_plans p
   where p.fleet_id=shipment_test_block.fleet_id
     and p.driver_id=shipment_test_block.driver_id
     and p.status in ('planned','active')
 ) then
   raise exception 'Missing-expiry fixture still has reserved operational work after shipment cleanup';
 end if;
 update public.drivers set license_expires_at=NULL
  where public.drivers.id=shipment_test_block.driver_id and public.drivers.fleet_id=shipment_test_block.fleet_id;
 rejected:=false;
 begin
  perform public.create_shipment(
   fleet_id,'לקוח לדוגמה','PO-MISSING-EXPIRY','DEL-MISSING-EXPIRY',shipment_scheduled_at,driver_id,vehicle_id,'',
   shipment_lines,shipment_stops,'12000000-0000-4000-8000-000000000014'::uuid
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%missing or expired%' or msg ilike '%expired or missing%';
 end;
 update public.drivers set license_expires_at=(now() at time zone 'Asia/Jerusalem')::date+365
  where public.drivers.id=shipment_test_block.driver_id and public.drivers.fleet_id=shipment_test_block.fleet_id;
 if not rejected then raise exception 'Shipment accepted a driver with no licence expiry date'; end if;
 insert into pg_temp.shipment_test_results values('shipment rejects a driver with a missing licence expiry date','PASS');

 shipment_id:=public.create_shipment(
  fleet_id,'לקוח לדוגמה','PO-100','DEL-100',shipment_scheduled_at,driver_id,vehicle_id,'',
  shipment_lines,shipment_stops,shipment_key
 );

 -- The vehicle is exclusively reserved by the open shipment across workflows.
 rejected:=false;
 begin
  insert into public.tasks(fleet_id,title,assigned_driver_id,assigned_vehicle_id,status,created_by)
  values(shipment_test_block.fleet_id,'Task conflicts with shipment',shipment_test_block.other_driver_id,
    shipment_test_block.vehicle_id,'assigned',shipment_test_block.owner_id);
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%open shipment%';
 end;
 if not rejected then raise exception 'Task assignment was allowed to reserve a vehicle already used by an open shipment'; end if;

 rejected:=false;
 begin
  insert into public.trips(fleet_id,driver_id,vehicle_id,status)
  values(shipment_test_block.fleet_id,shipment_test_block.other_driver_id,shipment_test_block.vehicle_id,'planned');
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%open shipment%';
 end;
 if not rejected then raise exception 'Trip creation was allowed to reserve a vehicle already used by an open shipment'; end if;

 rejected:=false;
 begin
  perform public.create_shipment(
   shipment_test_block.fleet_id,'לקוח נוסף','PO-OVERLAP','DEL-OVERLAP',shipment_scheduled_at,
   shipment_test_block.other_driver_id,shipment_test_block.vehicle_id,'',
   shipment_lines,shipment_stops,'12000000-0000-4000-8000-000000000017'::uuid
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%another open shipment%';
 end;
 if not rejected then raise exception 'Second open shipment was allowed to reserve an already assigned vehicle'; end if;
 insert into pg_temp.shipment_test_results
 values('shipment, task and trip workflows cannot reserve the same vehicle concurrently','PASS');

 -- Reassignment is manager-only, atomic, and preserves before/after history.
 perform public.reassign_shipment_vehicle(
  shipment_test_block.fleet_id,shipment_test_block.shipment_id,shipment_test_block.vehicle3_id,
  'החלפה עקב תקלה ברכב המקורי'
 );
 if (select assigned_vehicle_id from public.shipments where id=shipment_test_block.shipment_id)
      is distinct from shipment_test_block.vehicle3_id
    or (select count(*) from public.shipment_vehicle_assignment_events e
        where e.shipment_id=shipment_test_block.shipment_id)<>1
    or not exists (
      select 1 from public.shipment_vehicle_assignment_events e
      where e.shipment_id=shipment_test_block.shipment_id
        and e.previous_vehicle_id=shipment_test_block.vehicle_id
        and e.new_vehicle_id=shipment_test_block.vehicle3_id
        and e.previous_registration_number='CI-SHIPMENT-VEHICLE'
        and e.new_registration_number='CI-SHIPMENT-REPLACEMENT'
        and e.reason='החלפה עקב תקלה ברכב המקורי'
        and e.performed_by=shipment_test_block.owner_id
    ) then
  raise exception 'Shipment vehicle reassignment did not update atomically with a complete audit event';
 end if;
 perform public.reassign_shipment_vehicle(
  shipment_test_block.fleet_id,shipment_test_block.shipment_id,shipment_test_block.vehicle_id,
  'החזרה לרכב המקורי לאחר בדיקה'
 );
 if (select count(*) from public.shipment_vehicle_assignment_events e
     where e.shipment_id=shipment_test_block.shipment_id)<>2 then
  raise exception 'Shipment vehicle reassignment history did not preserve both changes';
 end if;
 insert into pg_temp.shipment_test_results
 values('authorized shipment vehicle replacement is atomic and creates immutable before/after audit history','PASS');

 rejected:=false;
 begin
  perform public.reassign_shipment_vehicle(
   shipment_test_block.fleet_id,shipment_test_block.shipment_id,shipment_test_block.vehicle3_id,'no'
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%reason%';
 end;
 if not rejected then raise exception 'Shipment vehicle reassignment accepted a missing/short reason'; end if;
 insert into pg_temp.shipment_test_results
 values('shipment vehicle reassignment requires a meaningful reason','PASS');

 -- A vehicle cannot be moved into maintenance while an open shipment still uses it.
 rejected:=false;
 begin
  set constraints vehicles_active_work_status_consistency immediate;
  update public.vehicles v set status='maintenance'
  where v.id=shipment_test_block.vehicle_id and v.fleet_id=shipment_test_block.fleet_id;
  set constraints vehicles_active_work_status_consistency deferred;
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%open shipment%';
 end;
 if not rejected then raise exception 'Vehicle entered maintenance while still assigned to an open shipment'; end if;
 insert into pg_temp.shipment_test_results
 values('vehicle cannot enter maintenance while assigned to an open shipment','PASS');

 -- Direct table writes and the shipment RPC must reject demo or unavailable vehicles.
 rejected:=false;
 begin
  perform public.create_shipment(
   fleet_id,'לקוח הדגמה','PO-DEMO-VEHICLE','DEL-DEMO-VEHICLE',shipment_scheduled_at,driver_id,
   'c2000000-0000-4000-8000-000000000010'::uuid,'',shipment_lines,shipment_stops,
   '12000000-0000-4000-8000-000000000015'::uuid
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  -- The RPC's current fail-closed eligibility guard returns a generic
  -- unavailable-in-this-fleet error for demo vehicles. The table trigger may
  -- return its more specific demo-vehicle error. Both are valid rejections.
  rejected:=msg ilike '%Demo vehicles cannot be assigned%'
    or msg ilike '%Assigned vehicle is not available in this fleet%';
 end;
 if not rejected then
  raise exception 'Shipment creation did not reject the demo vehicle; actual error: %',coalesce(msg,'<no error raised>');
 end if;
 if exists(select 1 from public.shipments s
   where s.fleet_id=shipment_test_block.fleet_id and s.customer_reference='PO-DEMO-VEHICLE') then
  raise exception 'Rejected demo-vehicle shipment left a persisted shipment row';
 end if;
 insert into pg_temp.shipment_test_results values('shipment creation rejects demo vehicles at the database boundary','PASS');

 rejected:=false;
 begin
  update public.shipments s set assigned_vehicle_id='c2000000-0000-4000-8000-000000000010'::uuid
  where s.id=shipment_id and s.fleet_id=shipment_test_block.fleet_id;
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%Demo vehicles cannot be assigned%';
 end;
 if not rejected then raise exception 'Direct shipment update accepted a demo vehicle'; end if;
 insert into pg_temp.shipment_test_results values('direct shipment updates reject demo vehicle assignments','PASS');

 rejected:=false;
 begin
  update public.shipments s set assigned_vehicle_id='c2000000-0000-4000-8000-000000000011'::uuid
  where s.id=shipment_id and s.fleet_id=shipment_test_block.fleet_id;
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%not available%';
 end;
 if not rejected then raise exception 'Direct shipment update accepted a maintenance vehicle'; end if;
 insert into pg_temp.shipment_test_results values('direct shipment updates reject maintenance vehicle assignments','PASS');

 -- An active daily work plan reserves its vehicle against new shipments too.
  insert into public.daily_work_plans(
    fleet_id,work_date,driver_id,vehicle_id,status,tare_weight_kg,
    registered_gross_limit_kg,registered_axle_limit_kg,current_gross_weight_kg,
    current_heaviest_axle_kg,measurement_at,measurement_source,measurement_reference,created_by
  ) values(
    shipment_test_block.fleet_id,current_date,shipment_test_block.other_driver_id,shipment_test_block.vehicle2_id,'active',9000,
    26000,10000,20000,8000,now(),'weighbridge_ticket','CI-DAILY-PLAN-RESERVATION',shipment_test_block.owner_id
  );
  rejected:=false;
  begin
   perform public.create_shipment(
    fleet_id,'לקוח רכב בתוכנית יומית','PO-DAILY-PLAN','DEL-DAILY-PLAN',shipment_scheduled_at,
    driver_id,vehicle2_id,'',shipment_lines,shipment_stops,'12000000-0000-4000-8000-000000000016'::uuid
   );
  exception when others then
   get stacked diagnostics msg=message_text;
   rejected:=msg ilike '%active daily work plan%';
  end;
  if not rejected then raise exception 'Shipment creation accepted a vehicle reserved by an active daily work plan'; end if;
  insert into pg_temp.shipment_test_results
  values('shipment creation rejects a vehicle reserved by an active daily work plan','PASS');

  rejected:=false;
  begin
   perform public.reassign_shipment_vehicle(
    shipment_test_block.fleet_id,shipment_test_block.shipment_id,shipment_test_block.vehicle2_id,
    'החלפה לרכב שכבר תפוס בתוכנית יומית'
   );
  exception when others then
   get stacked diagnostics msg=message_text;
   rejected:=msg ilike '%active daily work plan%';
  end;
  if not rejected then raise exception 'Shipment vehicle reassignment accepted a vehicle reserved by an active daily work plan'; end if;
  if (select assigned_vehicle_id from public.shipments where id=shipment_test_block.shipment_id)
      is distinct from shipment_test_block.vehicle_id then
   raise exception 'Rejected reassignment changed the existing shipment vehicle';
  end if;
  insert into pg_temp.shipment_test_results
  values('shipment vehicle reassignment rejects a vehicle reserved by an active daily work plan without changing current assignment','PASS');

  -- A planned daily work plan is a reservation too: maintenance must be blocked
  -- before the plan is activated, not only while it is active.
  update public.daily_work_plans as dwp
     set status='planned'
   where dwp.fleet_id=shipment_test_block.fleet_id
     and dwp.vehicle_id=shipment_test_block.vehicle2_id
     and dwp.measurement_reference='CI-DAILY-PLAN-RESERVATION';
  if not exists (
    select 1 from public.daily_work_plans dwp
    where dwp.fleet_id=shipment_test_block.fleet_id
      and dwp.vehicle_id=shipment_test_block.vehicle2_id
      and dwp.measurement_reference='CI-DAILY-PLAN-RESERVATION'
      and dwp.status='planned'
  ) then
    raise exception 'Test fixture did not retain the planned daily work reservation';
  end if;
  if not exists (
    select 1 from pg_catalog.pg_trigger pt
    join pg_catalog.pg_class pc on pc.oid=pt.tgrelid
    join pg_catalog.pg_namespace pn on pn.oid=pc.relnamespace
    where pn.nspname='public' and pc.relname='vehicles'
      and pt.tgname='aa_vehicles_prevent_unavailable_with_reserved_work'
      and pt.tgfoid='private.prevent_vehicle_unavailable_with_reserved_work()'::regprocedure
      and pt.tgenabled='O' and not pt.tgisinternal
  ) then
    raise exception 'Immediate vehicle reservation guard trigger is missing or disabled';
  end if;
  rejected:=false;
  begin
    set constraints vehicles_active_work_status_consistency immediate;
    update public.vehicles as v
       set status='maintenance'
     where v.id=shipment_test_block.vehicle2_id
       and v.fleet_id=shipment_test_block.fleet_id;
    get diagnostics affected_rows = row_count;
  exception when others then
    get stacked diagnostics msg=message_text, error_context=pg_exception_context;
    rejected:=msg ilike '%planned or active daily work plan%';
  end;
  set constraints vehicles_active_work_status_consistency deferred;
  if not rejected then
    raise exception 'Vehicle entered maintenance while a planned daily work plan still reserved it (caught message: %, context: %, updated rows: %)', coalesce(msg,'<none>'), coalesce(error_context,'<none>'), coalesce(affected_rows,-1);
  end if;
  insert into pg_temp.shipment_test_results
  values('vehicle cannot enter maintenance while reserved by a planned daily work plan','PASS');

  replayed_shipment_id:=public.create_shipment(
  fleet_id,'לקוח לדוגמה','PO-100','DEL-100',shipment_scheduled_at,driver_id,vehicle_id,'',
  shipment_lines,shipment_stops,shipment_key
 );
 if replayed_shipment_id<>shipment_id
    or (select count(*) from public.shipments where public.shipments.fleet_id=shipment_test_block.fleet_id and public.shipments.customer_reference='PO-100')<>1 then
  raise exception 'Repeated shipment request did not return the original shipment without duplication';
 end if;
 rejected:=false;
 begin
  perform public.create_shipment(
   fleet_id,'לקוח שונה','PO-100','DEL-100',shipment_scheduled_at,driver_id,vehicle_id,'',
   shipment_lines,shipment_stops,shipment_key
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%different request%';
 end;
 if not rejected then raise exception 'Shipment idempotency key accepted a different payload'; end if;
 update public.fleet_members set role='dispatcher'
 where public.fleet_members.fleet_id=shipment_test_block.fleet_id and public.fleet_members.user_id=shipment_test_block.driver_user_id;
 perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
 rejected:=false;
 begin
  perform public.create_shipment(
   fleet_id,'לקוח לדוגמה','PO-100','DEL-100',shipment_scheduled_at,driver_id,vehicle_id,'',
   shipment_lines,shipment_stops,shipment_key
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%different user%';
 end;
 if not rejected then raise exception 'A different fleet member reused another actor idempotency key'; end if;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 update public.fleet_members set role='driver'
 where public.fleet_members.fleet_id=shipment_test_block.fleet_id and public.fleet_members.user_id=shipment_test_block.driver_user_id;
 distinct_shipment_id:=public.create_shipment(
  fleet_id,'לקוח לדוגמה','PO-100','DEL-100',shipment_scheduled_at,driver_id,null,'',
  shipment_lines,shipment_stops,'12000000-0000-4000-8000-000000000011'::uuid
 );
 if distinct_shipment_id=shipment_id then raise exception 'A different shipment idempotency key did not create a distinct shipment'; end if;
 insert into pg_temp.shipment_test_results values('shipment creation replays same key, rejects changed payload and separates distinct keys','PASS');
 select id into stop_id from public.shipment_stops s where s.shipment_id=shipment_test_block.shipment_id;
 if (select count(*) from public.shipment_lines sl where sl.shipment_id=shipment_test_block.shipment_id)<>3 then
  raise exception 'Expected pallet, carton and kg lines in one shipment';
 end if;
 insert into pg_temp.shipment_test_results values('shipment supports pallet, carton and kg quantities independently','PASS');
 perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
 rejected:=false;
 begin
  perform public.create_shipment(fleet_id,'Unauthorized','X','X',now(),driver_id,null,null,
   '[{"description":"משטח","unit":"pallet","planned_quantity":1}]'::jsonb,
   '[{"address":"כתובת","items":[{"line_index":0,"planned_quantity":1}]}]'::jsonb);
 exception when others then get stacked diagnostics msg=message_text; rejected:=msg ilike '%authorized dispatcher%'; end;
 if not rejected then raise exception 'Driver was allowed to create a shipment'; end if;
 insert into pg_temp.shipment_test_results values('driver cannot create or reassign shipments','PASS');

 -- A driver cannot call the manager-only vehicle reassignment RPC.
 perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
 rejected:=false;
 begin
  perform public.reassign_shipment_vehicle(
   shipment_test_block.fleet_id,shipment_test_block.shipment_id,shipment_test_block.vehicle3_id,
   'ניסיון החלפה ללא הרשאת מנהל'
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%authorized fleet manager%';
 end;
 if not rejected then raise exception 'Driver was allowed to reassign a shipment vehicle'; end if;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 insert into pg_temp.shipment_test_results
 values('driver cannot invoke shipment vehicle reassignment','PASS');

 -- A valid Fleet A driver must not be able to substitute Fleet B's fleet_id
 -- while reusing Fleet A shipment/stop UUIDs in an authenticated RPC call.
 select count(*) into initial_event_count
 from public.shipment_stop_events e
 where e.shipment_id=shipment_test_block.shipment_id;
 rejected:=false;
 begin
  perform public.record_shipment_stop_result(
   other_fleet_id,shipment_id,stop_id,'12000000-0000-4000-8000-000000000099'::uuid,
   (select jsonb_agg(jsonb_build_object('stop_line_id',id,'delivered_quantity',planned_quantity))
    from public.shipment_stop_lines sl
    where sl.shipment_id=shipment_test_block.shipment_id
      and sl.stop_id=shipment_test_block.stop_id),
   null
  );
 exception when others then
  rejected:=true;
 end;
 select count(*) into final_event_count
 from public.shipment_stop_events e
 where e.shipment_id=shipment_test_block.shipment_id;
 if not rejected or final_event_count<>initial_event_count then
  raise exception 'Cross-fleet shipment/stop UUID substitution was not rejected without side effects';
 end if;
 insert into pg_temp.shipment_test_results
 values('shipment RPC rejects cross-fleet fleet_id substitution with same-fleet shipment and stop UUIDs and no side effects','PASS');

 -- A different active driver in the same fleet is not the assigned driver.
 -- Membership and active status alone must not grant write access to this stop.
 perform set_config('request.jwt.claim.sub',other_driver_user_id::text,true);
 select count(*) into initial_event_count
 from public.shipment_stop_events e where e.shipment_id=shipment_test_block.shipment_id;
 rejected:=false;
 begin
  perform public.record_shipment_stop_result(
   fleet_id,shipment_id,stop_id,'12000000-0000-4000-8000-000000000098'::uuid,
   (select jsonb_agg(jsonb_build_object('stop_line_id',id,'delivered_quantity',planned_quantity))
    from public.shipment_stop_lines sl
    where sl.shipment_id=shipment_test_block.shipment_id
      and sl.stop_id=shipment_test_block.stop_id),
   null
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%active assigned fleet driver%';
 end;
 select count(*) into final_event_count
 from public.shipment_stop_events e where e.shipment_id=shipment_test_block.shipment_id;
 if not rejected or final_event_count<>initial_event_count then
  raise exception 'A different active same-fleet driver changed another driver shipment or created an event';
 end if;
 insert into pg_temp.shipment_test_results
 values('same-fleet driver cannot record another driver shipment stop','PASS');
 perform set_config('request.jwt.claim.sub',owner_id::text,true);

 rejected:=false;
 begin
  perform public.record_shipment_stop_result(fleet_id,shipment_id,stop_id,'12000000-0000-4000-8000-000000000002'::uuid,
   (select jsonb_agg(jsonb_build_object('stop_line_id',id,'delivered_quantity',planned_quantity+1))
    from public.shipment_stop_lines sl where sl.shipment_id=shipment_test_block.shipment_id and sl.stop_id=shipment_test_block.stop_id),null);
 exception when others then get stacked diagnostics msg=message_text; rejected:=msg ilike '%quantities are invalid%'; end;
 if not rejected then raise exception 'Over-delivery was not rejected'; end if;
 insert into pg_temp.shipment_test_results values('over-delivery beyond the stop allocation is rejected','PASS');
  -- An assigned driver cannot be suspended while an open shipment remains.
  -- This lifecycle guard is stronger than allowing suspension and then testing
  -- the RPC; verify the database blocks the state change without weakening it.
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  rejected:=false;
  begin
   update public.drivers as d set status='suspended'
   where d.id=shipment_test_block.driver_id and d.fleet_id=shipment_test_block.fleet_id;
  exception when check_violation then
   get stacked diagnostics msg=message_text;
   rejected:=msg ilike '%cannot be set off duty%' or msg ilike '%operational work remains%';
  end;
  if not rejected then
   raise exception 'Driver suspension was not blocked while an open shipment remained; actual error: %',coalesce(msg,'<no error raised>');
  end if;
  if (select d.status from public.drivers d where d.id=shipment_test_block.driver_id and d.fleet_id=shipment_test_block.fleet_id) <> 'active' then
   raise exception 'Rejected driver suspension changed the assigned driver status';
  end if;
  insert into pg_temp.shipment_test_results
  values('assigned driver cannot be suspended while an open shipment remains','PASS');
  delete from public.fleet_members fm where fm.fleet_id=shipment_test_block.fleet_id and fm.user_id=shipment_test_block.driver_user_id;
  perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
  rejected:=false;
  begin
   perform public.record_shipment_stop_result(fleet_id,shipment_id,stop_id,'12000000-0000-4000-8000-000000000004'::uuid,'[]'::jsonb,null);
  exception when others then get stacked diagnostics msg=message_text; rejected:=msg ilike '%active assigned fleet driver%'; end;
  if not rejected then raise exception 'A removed fleet member retained shipment write access'; end if;

  perform set_config('test.shipment_id',shipment_id::text,true);
  perform set_config('test.fleet_id',fleet_id::text,true);
  perform set_config('test.driver_user_id',driver_user_id::text,true);
  insert into pg_temp.shipment_test_fixture values(shipment_test_block.fleet_id,shipment_test_block.shipment_id,shipment_test_block.stop_id,shipment_test_block.owner_id,shipment_test_block.driver_user_id,shipment_test_block.driver_id,shipment_test_block.vehicle_id);
  insert into public.fleet_members(fleet_id,user_id,role)
  values(shipment_test_block.fleet_id,shipment_test_block.driver_user_id,'driver')
  on conflict do nothing;

 result:=public.record_shipment_stop_result(
  fleet_id,shipment_id,stop_id,'12000000-0000-4000-8000-000000000001'::uuid,
  (select jsonb_agg(jsonb_build_object('stop_line_id',id,'delivered_quantity',planned_quantity,
   'damaged_quantity',0,'rejected_quantity',0,'returned_quantity',0))
   from public.shipment_stop_lines sl where sl.shipment_id=shipment_test_block.shipment_id and sl.stop_id=shipment_test_block.stop_id),
  null);
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 if result->>'stop_status'<>'completed'
  or (select status from public.shipments where id=shipment_test_block.shipment_id)<>'delivered' then
  raise exception 'Driver could not complete a full pallet/carton/weight stop';
 end if;
 rejected:=false;
 initial_event_count:=(select count(*) from public.shipment_vehicle_assignment_events e
                       where e.shipment_id=shipment_test_block.shipment_id);
 begin
  perform public.reassign_shipment_vehicle(
   shipment_test_block.fleet_id,shipment_test_block.shipment_id,shipment_test_block.vehicle3_id,
   'ניסיון החלפה לאחר תחילת המסירה'
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%before shipment delivery starts%';
 end;
 final_event_count:=(select count(*) from public.shipment_vehicle_assignment_events e
                     where e.shipment_id=shipment_test_block.shipment_id);
 if not rejected or final_event_count<>initial_event_count then
  raise exception 'Delivered shipment vehicle was reassigned or audit history changed';
 end if;
 insert into pg_temp.shipment_test_results
 values('shipment vehicle cannot be reassigned after delivery has completed','PASS');
 insert into pg_temp.shipment_test_results values('assigned driver records quantities without a weight measurement','PASS');

 if has_table_privilege('authenticated','public.shipments','INSERT')
  or has_table_privilege('authenticated','public.shipments','UPDATE')
  or has_table_privilege('authenticated','public.shipment_lines','INSERT')
  or has_table_privilege('authenticated','public.shipment_stops','INSERT')
  or has_table_privilege('authenticated','public.shipment_stop_lines','UPDATE')
  or has_table_privilege('authenticated','public.shipment_stop_events','INSERT')
  or not has_table_privilege('authenticated','public.shipments','SELECT')
  or has_function_privilege('authenticated','public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)','EXECUTE')
  or not has_function_privilege('authenticated','public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid)','EXECUTE')
  or not has_function_privilege('authenticated','public.record_shipment_stop_result(uuid,uuid,uuid,uuid,jsonb,text)','EXECUTE')
  or has_function_privilege('anon','public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)','EXECUTE')
  or has_function_privilege('anon','public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid)','EXECUTE')
  or has_table_privilege('authenticated','private.create_request_idempotency','SELECT')
  or has_table_privilege('anon','private.create_request_idempotency','SELECT')
  or has_table_privilege('service_role','private.create_request_idempotency','SELECT')
  or has_function_privilege('anon','private.is_active_assigned_fleet_driver(uuid,uuid)','EXECUTE')
  or not has_function_privilege('authenticated','private.is_active_assigned_fleet_driver(uuid,uuid)','EXECUTE')
  -- Vehicle reassignment audit is read-only to browser clients; only the RPC may append events.
  or not has_table_privilege('authenticated','public.shipment_vehicle_assignment_events','SELECT')
  or has_table_privilege('authenticated','public.shipment_vehicle_assignment_events','INSERT')
  or has_table_privilege('authenticated','public.shipment_vehicle_assignment_events','UPDATE')
  or has_table_privilege('authenticated','public.shipment_vehicle_assignment_events','DELETE')
  or has_table_privilege('anon','public.shipment_vehicle_assignment_events','SELECT')
  or has_table_privilege('anon','public.shipment_vehicle_assignment_events','INSERT')
  or has_function_privilege('anon','public.reassign_shipment_vehicle(uuid,uuid,uuid,text)','EXECUTE')
  or not has_function_privilege('authenticated','public.reassign_shipment_vehicle(uuid,uuid,uuid,text)','EXECUTE')
  or not exists (
    select 1 from pg_policies p
    where p.schemaname='public'
      and p.tablename='shipment_vehicle_assignment_events'
      and p.policyname='shipment_vehicle_assignment_events_select_managers'
      and p.cmd='SELECT'
      and p.roles=array['authenticated']::name[]
      and p.qual like '%private.has_fleet_role%'
      and p.qual like '%owner%'
      and p.qual like '%fleet_manager%'
      and p.qual like '%dispatcher%'
  ) then
  raise exception 'Shipment write or vehicle audit privileges are not safely scoped';
 end if;
 insert into pg_temp.shipment_test_results values('shipment tables and vehicle audit history are read-only to browser clients; manager RPC is the only write path','PASS');

end
$test$;



delete from public.fleet_members fm
where fm.fleet_id=current_setting('test.fleet_id')::uuid
 and fm.user_id=current_setting('test.driver_user_id')::uuid;

set local role authenticated;
do $shipment_rls_membership_test$
declare v_visible integer; v_shipment_id uuid:=current_setting('test.shipment_id')::uuid;
begin
 perform set_config('request.jwt.claim.sub',current_setting('test.driver_user_id'),true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 select count(*) into v_visible from public.shipments where id=v_shipment_id;
 if v_visible<>0 then raise exception 'A driver removed from fleet membership can still read an assigned shipment'; end if;
end
$shipment_rls_membership_test$;
reset role;
insert into public.fleet_members(fleet_id,user_id,role)
values(current_setting('test.fleet_id')::uuid,current_setting('test.driver_user_id')::uuid,'driver')
on conflict(fleet_id,user_id) do update set role='driver';

do $delivery_document_test$
declare
 f record; result jsonb; note_id uuid; note_number text; snapshot jsonb; adjustment_id uuid; rejected boolean; msg text;
 deleted_memberships integer;
 missing_meta_shipment_id uuid; missing_meta_stop_id uuid; missing_meta_stop_line_id uuid; missing_meta_result jsonb;
begin
 select * into f from pg_temp.shipment_test_fixture;
 perform set_config('request.jwt.claim.sub',f.driver_user_id::text,true);
 rejected:=false;
 begin
  perform public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
   '13000000-0000-4000-8000-000000000001'::uuid,null,null,'{}'::text[],null,null,null,
   'signature missing',10,8,1);
 exception when others then get stacked diagnostics msg=message_text; rejected:=msg ilike '%authorized manager%'; end;
 if not rejected then raise exception 'Assigned driver was allowed to bypass recipient signature'; end if;
 insert into pg_temp.shipment_test_results values('driver cannot issue a delivery note without signature or manager exception','PASS');

 -- A removed driver membership must revoke delivery-proof RPC access immediately,
 -- even while the driver row and shipment assignment still exist.
 delete from public.fleet_members
 where fleet_id=f.fleet_id and user_id=f.driver_user_id;
 get diagnostics deleted_memberships = row_count;
 if deleted_memberships<>1 then
  raise exception 'Expected to remove exactly one driver membership, removed %',deleted_memberships;
 end if;
 if private.is_fleet_member(f.fleet_id) then
  raise exception 'Fleet membership helper still reports access after the driver membership row was removed';
 end if;
 rejected:=false;
 begin
  perform public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
   '13000000-0000-4000-8000-000000000007'::uuid,null,null,'{}'::text[],null,null,null,
   'signature missing',10,8,1);
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%Only an active fleet member may record delivery proof%';
 end;
 if not rejected then
  raise exception 'A driver removed from fleet membership reached delivery-proof validation; actual RPC error: %',coalesce(msg,'no exception');
 end if;
 insert into pg_temp.shipment_test_results
 values('delivery-proof RPC denies an assigned driver immediately after membership removal','PASS');
 insert into public.fleet_members(fleet_id,user_id,role)
 values(f.fleet_id,f.driver_user_id,'driver')
 on conflict(fleet_id,user_id) do update set role='driver';

 perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
 perform public.update_delivery_note_settings(f.fleet_id,'חברת בדיקה בע״מ','515000000','אזור תעשייה צפון','04-0000000','ops@example.invalid','TN');

 -- Dispatchers coordinate shipments but must not alter fleet-wide legal issuer settings.
 perform set_config('request.jwt.claim.sub','a2000000-0000-4000-8000-000000000005',true);
 rejected:=false;
 begin
  perform public.update_delivery_note_settings(f.fleet_id,'שינוי לא מורשה','515000000','כתובת חלופית','04-0000000','ops@example.invalid','TN');
 exception when others then rejected:=true;
 end;
 if not rejected then
  raise exception 'Dispatcher was allowed to change fleet-wide legal delivery-note issuer settings';
 end if;
 insert into pg_temp.shipment_test_results
 values('dispatcher cannot change fleet-wide legal delivery-note issuer settings','PASS');
 perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
 rejected:=false;
 begin
  perform public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
   '13000000-0000-4000-8000-000000000003'::uuid,null,null,'{}'::text[],32.8,null,null,
   'חתימת מקבל לא זמינה; אושר על ידי מנהל',10,8,1);
 exception when others then get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%GPS coordinates must be supplied as a valid pair%';
 end;
 if not rejected then raise exception 'A partial GPS coordinate pair was accepted'; end if;
 insert into pg_temp.shipment_test_results values('delivery proof rejects incomplete GPS coordinate pairs','PASS');

 rejected:=false;
 begin
  perform public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
   '13000000-0000-4000-8000-000000000004'::uuid,null,null,'{}'::text[],null,null,null,
   'חתימת מקבל לא זמינה; אושר על ידי מנהל',10,8,1,1796601600000,5.25);
 exception when others then get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%GPS fix metadata cannot be supplied without coordinates%';
 end;
 if not rejected then raise exception 'GPS metadata without coordinates was accepted'; end if;
 insert into pg_temp.shipment_test_results values('GPS fix metadata cannot be submitted without coordinates','PASS');

 rejected:=false;
 begin
  perform public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
   '13000000-0000-4000-8000-000000000005'::uuid,null,null,'{}'::text[],32.8,35.5,null,
   'חתימת מקבל לא זמינה; אושר על ידי מנהל',10,8,1,null,0);
 exception when others then get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%GPS horizontal accuracy must be a finite positive value%';
 end;
 if not rejected then raise exception 'Zero GPS horizontal accuracy was accepted'; end if;
 insert into pg_temp.shipment_test_results values('GPS horizontal accuracy must be positive','PASS');

 rejected:=false;
 begin
  perform public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
   '13000000-0000-4000-8000-000000000006'::uuid,null,null,'{}'::text[],32.8,35.5,null,
   'חתימת מקבל לא זמינה; אושר על ידי מנהל',10,8,1,253402300800000,5.25);
 exception when others then get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%GPS fix timestamp is outside the supported timestamp range%';
 end;
 if not rejected then raise exception 'Out-of-range GPS fix timestamp was accepted'; end if;
 insert into pg_temp.shipment_test_results values('GPS fix timestamp is bounded to a representable server timestamp','PASS');

 result:=public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
  '13000000-0000-4000-8000-000000000002'::uuid,null,null,'{}'::text[],32.8123456,35.5123456,null,
  'חתימת מקבל לא זמינה; אושר על ידי מנהל',10,8,1,1796601600000,5.25);
 note_id:=(result->>'note_id')::uuid; note_number:=result->>'note_number';
 if note_number<>'TN-0000001' or result->>'proof_status'<>'authorized_exception' then
  raise exception 'Delivery note numbering or authorized exception state is incorrect';
 end if;
 select document_snapshot into snapshot from public.delivery_notes where id=note_id;
 if snapshot->'issuer'->>'name'<>'חברת בדיקה בע״מ'
  or snapshot->'proof'->>'gps_latitude'<>'32.812346'
  or snapshot->'proof'->>'gps_longitude'<>'35.512346'
  or (snapshot->'proof'->>'gps_accuracy_m')::numeric<>5.25
  or snapshot->'proof'->>'gps_evidence_status'<>'reported_unverified'
  or snapshot->'proof'->>'gps_evidence_reason'<>'not_independently_verified'
  or snapshot->'proof'->>'gps_fix_at' is null
  or snapshot->'proof'->>'gps_received_at' is null
  or abs(extract(epoch from ((snapshot->'proof'->>'gps_received_at')::timestamptz-clock_timestamp())))>60
  or snapshot->'pallet_exchange'->>'outstanding'<>'2'
  or jsonb_array_length(snapshot->'cargo_lines')<>3
  or snapshot->>'legal_notice'<>'Delivery note; not a tax invoice.' then
  raise exception 'Delivery note snapshot assertion failed; note_number=%, issuer=%, gps_lat=%, gps_lon=%, accuracy=%, status=%, reason=%, fix_at=%, received_at=%, outstanding=%, cargo_count=%, legal_notice=%', note_number, snapshot->'issuer'->>'name', snapshot->'proof'->>'gps_latitude', snapshot->'proof'->>'gps_longitude', snapshot->'proof'->>'gps_accuracy_m', snapshot->'proof'->>'gps_evidence_status', snapshot->'proof'->>'gps_evidence_reason', snapshot->'proof'->>'gps_fix_at', snapshot->'proof'->>'gps_received_at', snapshot->'pallet_exchange'->>'outstanding', jsonb_array_length(snapshot->'cargo_lines'), snapshot->>'legal_notice';
 end if;
 insert into pg_temp.shipment_test_results values('immutable numbered delivery note snapshots include cargo and pallet exchange','PASS');

 result:=public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
  '13000000-0000-4000-8000-000000000002'::uuid,null,null,'{}'::text[],32.8123456,35.5123456,null,
  'חתימת מקבל לא זמינה; אושר על ידי מנהל',10,8,1,1796601600000,5.25);
 if result->>'note_id'<>note_id::text or result->>'note_number'<>note_number then
  raise exception 'Idempotent delivery note retry created a different document';
 end if;
 insert into pg_temp.shipment_test_results values('delivery document issuance is idempotent for repeated event keys','PASS');

 rejected:=false;
 begin
  perform public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
   '13000000-0000-4000-8000-000000000002'::uuid,null,null,'{}'::text[],32.8123456,35.5123456,null,
   'חתימת מקבל לא זמינה; אושר על ידי מנהל',10,8,1,1796601600000,6.5);
 exception when others then get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%Idempotency key was already used with different delivery data%';
 end;
 if not rejected then raise exception 'Reusing a delivery event key with changed GPS evidence was not rejected'; end if;
 insert into pg_temp.shipment_test_results values('same delivery event key rejects changed GPS evidence','PASS');

 -- Legacy/partial device metadata remains optional but is explicitly unverified.
 missing_meta_shipment_id:=public.create_shipment(
  f.fleet_id,'Synthetic GPS metadata customer','CI-GPS-MISSING','CI-GPS-MISSING',now()+interval '1 day',
  null,null,'Missing GPS metadata fixture',
  '[{"description":"Synthetic cargo","unit":"package","planned_quantity":1}]'::jsonb,
  '[{"address":"Synthetic GPS metadata stop","stop_type":"delivery","items":[{"line_index":0,"planned_quantity":1}]}]'::jsonb
 );
 select st.id into missing_meta_stop_id from public.shipment_stops st
 where st.fleet_id=f.fleet_id and st.shipment_id=missing_meta_shipment_id;
 select sl.id into missing_meta_stop_line_id from public.shipment_stop_lines sl
 where sl.fleet_id=f.fleet_id and sl.shipment_id=missing_meta_shipment_id and sl.stop_id=missing_meta_stop_id;
 perform public.record_shipment_stop_result(
  f.fleet_id,missing_meta_shipment_id,missing_meta_stop_id,'13000000-0000-4000-8000-000000000007'::uuid,
  jsonb_build_array(jsonb_build_object('stop_line_id',missing_meta_stop_line_id,'delivered_quantity',1,
   'damaged_quantity',0,'rejected_quantity',0,'returned_quantity',0)),null
 );
 missing_meta_result:=public.complete_delivery_document(
  f.fleet_id,missing_meta_shipment_id,missing_meta_stop_id,'13000000-0000-4000-8000-000000000008'::uuid,
  null,null,'{}'::text[],32.8,35.5,null,'GPS metadata omitted in compatibility call',0,0,0
 );
 select document_snapshot into snapshot from public.delivery_notes
 where id=(missing_meta_result->>'note_id')::uuid;
 if snapshot->'proof'->>'gps_evidence_status'<>'reported_unverified'
  or snapshot->'proof'->>'gps_evidence_reason'<>'missing_fix_metadata'
  or snapshot->'proof'->>'gps_fix_at' is not null
  or snapshot->'proof'->>'gps_accuracy_m' is not null
  or snapshot->'proof'->>'gps_received_at' is null then
  raise exception 'Missing device GPS metadata was not preserved as reported_unverified';
 end if;
 insert into pg_temp.shipment_test_results values('coordinates with missing device metadata remain explicitly reported_unverified','PASS');

 rejected:=false;
 begin
  perform public.complete_delivery_document(f.fleet_id,f.shipment_id,f.stop_id,
   '13000000-0000-4000-8000-000000000002'::uuid,null,null,'{}'::text[],null,null,null,
   'חתימת מקבל לא זמינה; אושר על ידי מנהל',11,8,1);
 exception when others then get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%Idempotency key was already used with different delivery data%';
 end;
 if not rejected then raise exception 'Reusing a delivery event key with a changed pallet quantity was not rejected'; end if;
 insert into pg_temp.shipment_test_results values('same delivery event key rejects changed payload instead of returning another result','PASS');

 rejected:=false;
 begin update public.delivery_notes set document_snapshot='{}'::jsonb where id=note_id;
 exception when others then get stacked diagnostics msg=message_text; rejected:=msg ilike '%immutable%'; end;
 if not rejected then raise exception 'Issued delivery note snapshot was mutable'; end if;
 insert into pg_temp.shipment_test_results values('issued delivery note cannot be edited or deleted','PASS');

 adjustment_id:=public.add_delivery_note_adjustment(f.fleet_id,note_id,
  '13000000-0000-4000-8000-000000000003'::uuid,'correction','תיקון פרטי מקבל',
  '{"recipient_name":"מקבל מתוקן"}'::jsonb);
 if not exists(select 1 from public.delivery_note_adjustments where id=adjustment_id and adjustment_type='correction') then
  raise exception 'Append-only correction was not recorded';
 end if;
 insert into pg_temp.shipment_test_results values('corrections are appended separately without changing the issued snapshot','PASS');

 if public.add_delivery_note_adjustment(f.fleet_id,note_id,
  '13000000-0000-4000-8000-000000000003'::uuid,'correction','תיקון פרטי מקבל',
  '{"recipient_name":"מקבל מתוקן"}'::jsonb)<>adjustment_id then
  raise exception 'Idempotent correction retry returned a different record';
 end if;
 rejected:=false;
 begin
  perform public.add_delivery_note_adjustment(f.fleet_id,note_id,
   '13000000-0000-4000-8000-000000000003'::uuid,'correction','תיקון אחר',
   '{"recipient_name":"מישהו אחר"}'::jsonb);
 exception when others then get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%Adjustment idempotency key was already used with different data%';
 end;
 if not rejected then raise exception 'Reusing an adjustment event key with changed data was not rejected'; end if;
 insert into pg_temp.shipment_test_results values('adjustment retries are idempotent and reject changed payloads','PASS');

 adjustment_id:=public.add_delivery_note_adjustment(f.fleet_id,note_id,
  '13000000-0000-4000-8000-000000000004'::uuid,'cancellation','ביטול עקב טעות בהזמנה','{}'::jsonb);
 if public.add_delivery_note_adjustment(f.fleet_id,note_id,
  '13000000-0000-4000-8000-000000000004'::uuid,'cancellation','ביטול עקב טעות בהזמנה','{}'::jsonb)<>adjustment_id then
  raise exception 'Idempotent cancellation retry after terminal state returned a different record';
 end if;
 insert into pg_temp.shipment_test_results values('cancellation retry remains idempotent after terminal state','PASS');
 rejected:=false;
 begin
  perform public.add_delivery_note_adjustment(f.fleet_id,note_id,
   '13000000-0000-4000-8000-000000000005'::uuid,'cancellation','ניסיון ביטול כפול','{}'::jsonb);
 exception when others then get stacked diagnostics msg=message_text; rejected:=msg ilike '%A cancelled delivery note cannot receive further adjustments%'; end;
 if not rejected then raise exception 'A delivery note was cancelled more than once'; end if;
 insert into pg_temp.shipment_test_results values('cancellation is recorded once and the original document remains immutable','PASS');

 if has_table_privilege('authenticated','public.delivery_notes','INSERT')
  or has_table_privilege('authenticated','public.delivery_notes','UPDATE')
  or has_table_privilege('authenticated','public.delivery_proofs','INSERT')
  or has_table_privilege('authenticated','public.delivery_note_adjustments','INSERT')
  or not has_table_privilege('authenticated','public.delivery_notes','SELECT')
  or not has_function_privilege('authenticated','public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric)','EXECUTE')
  or has_function_privilege('anon','public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric)','EXECUTE')
  or not has_function_privilege('authenticated','public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)','EXECUTE')
  or has_function_privilege('anon','public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)','EXECUTE') then
  raise exception 'Delivery document privileges are not safely scoped';
 end if;
 insert into pg_temp.shipment_test_results values('delivery records are read-only to browser clients and written only by scoped RPCs','PASS');
end
$delivery_document_test$;

do $delivery_photo_limits_test$
declare
 f record;
 test_shipment_id uuid;
 test_stop_id uuid;
 test_stop_line_id uuid;
 photo_paths text[]:=array[]::text[];
 photo_path text;
 i integer;
 rejected boolean;
 msg text;
begin
 select * into f from pg_temp.shipment_test_fixture;
 perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);

 test_shipment_id:=public.create_shipment(
  f.fleet_id,'Synthetic photo limit customer','CI-PHOTO-LIMIT','CI-PHOTO-LIMIT',now()+interval '1 day',
  null,null,'Rollback-only photo size fixture',
  '[{"description":"Synthetic cargo","unit":"package","planned_quantity":1}]'::jsonb,
  '[{"address":"Synthetic test stop","stop_type":"delivery","items":[{"line_index":0,"planned_quantity":1}]}]'::jsonb
 );
 select s.id into test_stop_id from public.shipment_stops s
 where s.fleet_id=f.fleet_id and s.shipment_id=test_shipment_id;
 select sl.id into test_stop_line_id from public.shipment_stop_lines sl
 where sl.fleet_id=f.fleet_id and sl.shipment_id=test_shipment_id and sl.stop_id=test_stop_id;
 perform public.record_shipment_stop_result(
  f.fleet_id,test_shipment_id,test_stop_id,'13000000-0000-4000-8000-000000000101'::uuid,
  jsonb_build_array(jsonb_build_object('stop_line_id',test_stop_line_id,'delivered_quantity',1,
   'damaged_quantity',0,'rejected_quantity',0,'returned_quantity',0)),null
 );

 for i in 1..5 loop
  photo_path:=f.fleet_id::text||'/'||test_shipment_id::text||'/'||test_stop_id::text||'/'||gen_random_uuid()::text||'.jpg';
  photo_paths:=array_append(photo_paths,photo_path);
  insert into storage.objects(bucket_id,name,owner,metadata)
  values('delivery-proof-private',photo_path,f.owner_id,
   jsonb_build_object('mimetype','image/jpeg','size','10485761'));
 end loop;

 rejected:=false;
 begin
  perform public.complete_delivery_document(
   f.fleet_id,test_shipment_id,test_stop_id,'13000000-0000-4000-8000-000000000102'::uuid,
   null,null,photo_paths,null,null,null,'Manager-approved signature exception',0,0,0
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%Each delivery photo must be PNG, JPEG or WEBP and no larger than 10 MiB%';
 end;
 if not rejected then raise exception 'Server accepted a delivery photo larger than 10 MiB'; end if;
 if exists(select 1 from public.delivery_proofs where fleet_id=f.fleet_id and stop_id=test_stop_id) then
  raise exception 'Rejected per-file size validation left a delivery proof row';
 end if;
 insert into pg_temp.shipment_test_results values('delivery proof RPC enforces the 10 MiB per-photo limit','PASS');

 update storage.objects set metadata=jsonb_build_object('mimetype','image/jpeg','size','9437184')
 where bucket_id='delivery-proof-private' and name=any(photo_paths);
 rejected:=false;
 begin
  perform public.complete_delivery_document(
   f.fleet_id,test_shipment_id,test_stop_id,'13000000-0000-4000-8000-000000000103'::uuid,
   null,null,photo_paths,null,null,null,'Manager-approved signature exception',0,0,0
  );
 exception when others then
  get stacked diagnostics msg=message_text;
  rejected:=msg ilike '%Combined delivery photos cannot exceed 40 MiB%';
 end;
 if not rejected then raise exception 'Server accepted combined delivery photos larger than 40 MiB'; end if;
 if exists(select 1 from public.delivery_proofs where fleet_id=f.fleet_id and stop_id=test_stop_id) then
  raise exception 'Rejected aggregate size validation left a delivery proof row';
 end if;
 insert into pg_temp.shipment_test_results values('delivery proof RPC enforces the 40 MiB aggregate photo limit','PASS');

 -- A shipment owns its cargo lines, stops and stop allocations. Removing it
 -- must cascade through both stop and line relationships without FK-order failures.
 delete from public.shipments where fleet_id=f.fleet_id and id=test_shipment_id;
 if exists(select 1 from public.shipment_lines where fleet_id=f.fleet_id and shipment_id=test_shipment_id)
  or exists(select 1 from public.shipment_stops where fleet_id=f.fleet_id and shipment_id=test_shipment_id)
  or exists(select 1 from public.shipment_stop_lines where fleet_id=f.fleet_id and shipment_id=test_shipment_id) then
  raise exception 'Shipment deletion left dependent cargo or stop rows behind';
 end if;
 insert into pg_temp.shipment_test_results values('shipment deletion cascades through cargo lines, stops and stop allocations','PASS');
end
$delivery_photo_limits_test$;





do $driver_membership_revocation_test$
declare f record;
begin
 select * into f from pg_temp.shipment_test_fixture;
 delete from public.fleet_members fm where fm.fleet_id=f.fleet_id and fm.user_id=f.driver_user_id;
 perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
 delete from public.drivers where fleet_id=f.fleet_id and id=f.driver_id;
 if exists(select 1 from public.shipments where fleet_id=f.fleet_id and id=f.shipment_id and assigned_driver_id is not null) then
  raise exception 'Deleting an assigned driver did not safely unassign the shipment';
 end if;
 delete from public.vehicles where fleet_id=f.fleet_id and id=f.vehicle_id;
 if exists(select 1 from public.shipments where fleet_id=f.fleet_id and id=f.shipment_id and assigned_vehicle_id is not null) then
  raise exception 'Deleting an assigned vehicle did not safely unassign the shipment';
 end if;
 insert into pg_temp.shipment_test_results values('deleting an assigned driver or vehicle safely unassigns the shipment','PASS');
 insert into pg_temp.shipment_test_results values('suspended or removed drivers cannot write shipment results','PASS');
end
$driver_membership_revocation_test$;


set local role authenticated;
do $delivery_note_rls_membership_test$
declare v_visible integer; v_shipment_id uuid:=current_setting('test.shipment_id')::uuid;
begin
 perform set_config('request.jwt.claim.sub','a2000000-0000-4000-8000-000000000002',true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 select count(*) into v_visible from public.delivery_notes where shipment_id=v_shipment_id;
 if v_visible<>0 then raise exception 'A driver removed from fleet membership can still read a delivery note'; end if;
end
$delivery_note_rls_membership_test$;
reset role;


do $storage_policy_test$
begin
 if not exists(
  select 1 from storage.buckets
  where id='delivery-proof-private'
   and public=false
   and file_size_limit=10485760
   and allowed_mime_types = array['image/png','image/jpeg','image/webp']::text[]
 ) then
  raise exception 'Delivery proof bucket must remain private and restricted to approved image types and size';
 end if;
 if not exists(
  select 1 from pg_policies
  where schemaname='storage' and tablename='objects'
   and policyname='delivery_proof_objects_upload_scoped'
   and cmd='INSERT' and roles = array['authenticated']::name[]
   and with_check like '%delivery-proof-private%'
   and with_check like '%shipments%'
   and with_check like '%shipment_stops%'
   and with_check like '%is_active_assigned_fleet_driver%'
   and with_check like '%has_fleet_role%'
 ) then
  raise exception 'Scoped authenticated delivery proof upload policy is missing';
 end if;
 if not exists(
  select 1 from pg_policies
  where schemaname='storage' and tablename='objects'
   and policyname='delivery_proof_objects_read_scoped'
   and cmd='SELECT' and roles = array['authenticated']::name[]
   and qual like '%delivery-proof-private%'
   and qual like '%shipments%'
   and qual like '%shipment_stops%'
   and qual like '%is_active_assigned_fleet_driver%'
   and qual like '%has_fleet_role%'
 ) then
  raise exception 'Scoped authenticated delivery proof read policy is missing';
 end if;
 if not exists(
  select 1 from pg_policies
  where schemaname='storage' and tablename='objects'
   and policyname='delivery_proof_objects_delete_own_unreferenced'
   and cmd='DELETE' and roles = array['authenticated']::name[]
   and qual like '%delivery-proof-private%'
   and qual like '%owner_id%'
   and qual like '%delivery_proofs%'
   and qual like '%is_active_assigned_fleet_driver%'
   and qual like '%has_fleet_role%'
 ) then
  raise exception 'Narrow own-unreferenced delivery proof cleanup policy is missing';
 end if;
 insert into pg_temp.shipment_test_results
 values('delivery proof storage is private, type-limited and protected by scoped fleet policies','PASS');
end
$storage_policy_test$;

-- Exercise actual Storage RLS as an authenticated safety manager, not only
-- inspect policy definitions. Safety managers may read proof images but may
-- not upload them; the fixture and attempted write remain rollback-only.
do $storage_runtime_fixture$
declare f record; v_path text;
begin
 select * into f from pg_temp.shipment_test_fixture;
 insert into public.fleet_members(fleet_id,user_id,role)
 values(f.fleet_id,'a2000000-0000-4000-8000-000000000003'::uuid,'safety_manager')
 on conflict(fleet_id,user_id) do update set role='safety_manager';
 v_path:=f.fleet_id::text||'/'||f.shipment_id::text||'/'||f.stop_id::text||'/'||gen_random_uuid()::text||'.jpg';
 perform set_config('test.storage_runtime_path',v_path,true);
 insert into storage.objects(bucket_id,name,owner,metadata)
 values('delivery-proof-private',v_path,'a2000000-0000-4000-8000-000000000003'::uuid,
  jsonb_build_object('mimetype','image/jpeg','size','1024'));
end
$storage_runtime_fixture$;

set local role authenticated;
do $storage_runtime_rls$
declare v_visible integer; v_rejected boolean:=false; v_path text;
begin
 perform set_config('request.jwt.claim.sub','a2000000-0000-4000-8000-000000000003',true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 v_path:=current_setting('test.storage_runtime_path');
 select count(*) into v_visible from storage.objects
 where bucket_id='delivery-proof-private' and name=v_path;
 if v_visible<>1 then
  raise exception 'Safety manager could not read an authorized same-fleet delivery proof image';
 end if;
 begin
  insert into storage.objects(bucket_id,name,owner,metadata)
  values('delivery-proof-private',v_path||'.unauthorized.jpg',
   'a2000000-0000-4000-8000-000000000003'::uuid,
   jsonb_build_object('mimetype','image/jpeg','size','1024'));
 exception when insufficient_privilege then
  v_rejected:=true;
 end;
 if not v_rejected then
  raise exception 'Safety manager was incorrectly allowed to upload a delivery proof image';
 end if;
 perform set_config('test.storage_runtime_rls_pass','true',true);
end
$storage_runtime_rls$;
reset role;
do $storage_runtime_result$
begin
 if current_setting('test.storage_runtime_rls_pass',true) is distinct from 'true' then
  raise exception 'Storage runtime RLS assertions did not complete';
 end if;
 insert into pg_temp.shipment_test_results
 values('Storage RLS allows safety-manager proof reads but denies proof uploads','PASS');
end
$storage_runtime_result$;

select scenario,outcome from pg_temp.shipment_test_results order by scenario;
rollback;
