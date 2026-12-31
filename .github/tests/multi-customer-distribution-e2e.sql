-- @auth-fixture owner_id multi-run-owner@example.invalid
-- @auth-fixture driver_user_id multi-run-driver@example.invalid
-- @storage-fixture fleet-compliance-documents b1700000-0000-4000-8000-000000000001/driver/c1700000-0000-4000-8000-000000000001/f1700000-0000-4000-8000-000000000001/trucksafe-ci-fixture-driver-license.pdf
-- @storage-fixture fleet-compliance-documents b1700000-0000-4000-8000-000000000001/vehicle/d1700000-0000-4000-8000-000000000001/f1700000-0000-4000-8000-000000000002/trucksafe-ci-fixture-vehicle-test.pdf
-- @storage-fixture fleet-compliance-documents b1700000-0000-4000-8000-000000000001/vehicle/d1700000-0000-4000-8000-000000000001/f1700000-0000-4000-8000-000000000003/trucksafe-ci-fixture-vehicle-insurance.pdf
-- @storage-fixture vehicle-registrations b1700000-0000-4000-8000-000000000001/d1700000-0000-4000-8000-000000000001/trucksafe-ci-fixture-registration-f1700000-0000-4000-8000-000000000004.pdf
-- Rollback-only multi-customer distribution run, authorization and delivery progression test.
begin;
-- The dedicated Test project already has the customer/distribution migrations applied.

create temporary table multi_customer_run_fixture(
  owner_id uuid,driver_user_id uuid,fleet_id uuid,driver_id uuid,vehicle_id uuid,plan_id uuid,
  customer_1 uuid,customer_2 uuid,customer_3 uuid,customer_4 uuid,customer_5 uuid,
  shipment_1 uuid,shipment_2 uuid,shipment_3 uuid,shipment_4 uuid,shipment_5 uuid,
  shipment_stop_1 uuid,shipment_stop_2 uuid,shipment_stop_3 uuid,shipment_stop_4 uuid,shipment_stop_5 uuid,
  daily_stop_1 uuid,daily_stop_2 uuid,daily_stop_3 uuid
) on commit drop;
grant select on multi_customer_run_fixture to authenticated;

do $test$
<<test_block>>
declare
  owner_id uuid := 'aa720000-0000-4000-8000-000000000001';
  driver_user_id uuid := 'aa720000-0000-4000-8000-000000000002';
  fleet_id uuid := 'b1700000-0000-4000-8000-000000000001';
  driver_id uuid := 'c1700000-0000-4000-8000-000000000001';
  vehicle_id uuid := 'd1700000-0000-4000-8000-000000000001';
  driver_license_doc_id uuid := 'f1700000-0000-4000-8000-000000000001';
  vehicle_test_doc_id uuid := 'f1700000-0000-4000-8000-000000000002';
  vehicle_insurance_doc_id uuid := 'f1700000-0000-4000-8000-000000000003';
  registration_fixture_id uuid := 'f1700000-0000-4000-8000-000000000004';
  plan_id uuid := gen_random_uuid();
  daily_stop_1 uuid := gen_random_uuid();
  daily_stop_2 uuid := gen_random_uuid();
  daily_stop_3 uuid := gen_random_uuid();
  customer_ids uuid[] := array[]::uuid[];
  shipment_ids uuid[] := array[]::uuid[];
  shipment_stop_ids uuid[] := array[]::uuid[];
  shipment_stop_id uuid;
  shipment_id uuid;
  customer_id uuid;
  address text;
  i integer;
  assignments jsonb;
  rejected boolean;
  message text;
  attached_count integer;
  assignment_id uuid;
  registration_path text;
begin
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  insert into public.fleets(id,name,owner_user_id)
  values(fleet_id,'Multi Customer Distribution Test Fleet',owner_id);
  insert into public.fleet_members(fleet_id,user_id,role)
  values(fleet_id,driver_user_id,'driver');

  insert into public.drivers(id,fleet_id,user_id,full_name,license_class,license_expires_at,status)
  values(driver_id,fleet_id,driver_user_id,'Multi Run Test Driver','C',
    (now() at time zone 'Asia/Jerusalem')::date+365,'active');

  insert into public.vehicles(
    id,fleet_id,registration_number,vehicle_type,status,empty_weight_kg,gross_weight_kg,weight_per_axle_kg
  ) values(vehicle_id,fleet_id,'MULTI-RUN-001','truck','available',9000,26000,10000);

  registration_path:=fleet_id::text||'/'||vehicle_id::text||
    '/trucksafe-ci-fixture-registration-'||registration_fixture_id::text||'.pdf';
  update public.vehicles set
    registration_document_path=registration_path,
    registration_document_uploaded_at=now(),
    test_due_at=current_date+365,
    insurance_due_at=current_date+365,
    registration_due_at=current_date+365
  where public.vehicles.id=test_block.vehicle_id;
  perform public.review_vehicle_registration(
    vehicle_id,'verified','CI fixture registration reviewed by fleet owner'
  );

  insert into public.fleet_compliance_documents(
    id,fleet_id,entity_type,vehicle_id,driver_id,document_type,title,file_path,
    original_filename,mime_type,file_size_bytes,issued_at,expires_at,uploaded_by
  ) values (
    driver_license_doc_id,fleet_id,'driver',null,driver_id,'driver_license','CI driver licence',
    fleet_id::text||'/driver/'||driver_id::text||'/'||driver_license_doc_id::text||'/trucksafe-ci-fixture-driver-license.pdf',
    'trucksafe-ci-fixture-driver-license.pdf','application/pdf',
    octet_length(convert_to(E'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n','UTF8')),current_date-30,current_date+365,owner_id
  ),(
    vehicle_test_doc_id,fleet_id,'vehicle',vehicle_id,null,'vehicle_test','CI vehicle inspection',
    fleet_id::text||'/vehicle/'||vehicle_id::text||'/'||vehicle_test_doc_id::text||'/trucksafe-ci-fixture-vehicle-test.pdf',
    'trucksafe-ci-fixture-vehicle-test.pdf','application/pdf',
    octet_length(convert_to(E'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n','UTF8')),current_date-30,current_date+365,owner_id
  ),(
    vehicle_insurance_doc_id,fleet_id,'vehicle',vehicle_id,null,'vehicle_insurance','CI vehicle insurance',
    fleet_id::text||'/vehicle/'||vehicle_id::text||'/'||vehicle_insurance_doc_id::text||'/trucksafe-ci-fixture-vehicle-insurance.pdf',
    'trucksafe-ci-fixture-vehicle-insurance.pdf','application/pdf',
    octet_length(convert_to(E'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n','UTF8')),current_date-30,current_date+365,owner_id
  );

  update public.fleet_compliance_documents
  set verification_status='verified',verified_at=now(),verified_by=owner_id,
      verification_note='CI compliance document reviewed by fleet owner'
  where fleet_compliance_documents.fleet_id=test_block.fleet_id
    and id in (driver_license_doc_id,vehicle_test_doc_id,vehicle_insurance_doc_id);

  for i in 1..5 loop
    customer_ids := array_append(customer_ids,public.create_customer(
      fleet_id,'לקוח חלוקה '||i,'MULTI-'||i
    ));
  end loop;

  plan_id := public.create_daily_work_plan(
    fleet_id,current_date+1,driver_id,vehicle_id,9000,26000,10000,21000,8500,now(),
    'weighbridge_ticket','WB-MULTI-RUN',
    jsonb_build_array(
      jsonb_build_object('operation_kind','unload','address','מרכז הפצה צפון, ישראל','planned_quantity_kg',3000),
      jsonb_build_object('operation_kind','unload','address','מחסן דרום, ישראל','planned_quantity_kg',2000),
      jsonb_build_object('operation_kind','unload','address','מרכז חלוקה מזרח, ישראל','planned_quantity_kg',1000)
    ),
    gen_random_uuid()
  );
  select dws.id into daily_stop_1 from public.daily_work_stops dws
    where dws.plan_id=test_block.plan_id and dws.fleet_id=test_block.fleet_id and dws.sequence_no=1;
  select dws.id into daily_stop_2 from public.daily_work_stops dws
    where dws.plan_id=test_block.plan_id and dws.fleet_id=test_block.fleet_id and dws.sequence_no=2;
  select dws.id into daily_stop_3 from public.daily_work_stops dws
    where dws.plan_id=test_block.plan_id and dws.fleet_id=test_block.fleet_id and dws.sequence_no=3;

  for i in 1..5 loop
    customer_id := customer_ids[i];
    address := case when i<=3 then 'מרכז הפצה צפון, ישראל' else 'מחסן דרום, ישראל' end;
    shipment_id := public.create_shipment_for_customer(
      fleet_id,customer_id,'PO-MULTI-'||i,'DEL-MULTI-'||i,((current_date+1)::timestamp at time zone 'Asia/Jerusalem'),
      driver_id,vehicle_id,'',
      '[{"description":"ארגזי מזון","unit":"carton","planned_quantity":1}]'::jsonb,
      jsonb_build_array(jsonb_build_object('address',address,'items',jsonb_build_array(
        jsonb_build_object('line_index',0,'planned_quantity',1)
      ))),
      gen_random_uuid()
    );
    shipment_ids := array_append(shipment_ids,shipment_id);
    select st.id into shipment_stop_id
    from public.shipment_stops st
    where st.fleet_id=test_block.fleet_id and st.shipment_id=test_block.shipment_id
    limit 1;
    shipment_stop_ids := array_append(shipment_stop_ids,shipment_stop_id);
  end loop;

  update public.shipments s set scheduled_at=((current_date+2)::timestamp at time zone 'Asia/Jerusalem')
  where s.id=test_block.shipment_ids[5] and s.fleet_id=test_block.fleet_id;
  rejected := false;
  begin
    perform public.attach_daily_work_stop_shipment_stops(fleet_id,plan_id,
      jsonb_build_array(jsonb_build_object('daily_work_stop_id',daily_stop_2,'shipment_stop_id',shipment_stop_ids[5])));
  exception when others then
    get stacked diagnostics message=message_text;
    rejected := message ilike '%scheduled date must match%';
  end;
  if not rejected then raise exception 'A shipment scheduled for another day was attached to this run'; end if;
  update public.shipments s set scheduled_at=((current_date+1)::timestamp at time zone 'Asia/Jerusalem')
  where s.id=test_block.shipment_ids[5] and s.fleet_id=test_block.fleet_id;

  assignments := jsonb_build_array(
    jsonb_build_object('daily_work_stop_id',daily_stop_1,'shipment_stop_id',shipment_stop_ids[1]),
    jsonb_build_object('daily_work_stop_id',daily_stop_1,'shipment_stop_id',shipment_stop_ids[2]),
    jsonb_build_object('daily_work_stop_id',daily_stop_1,'shipment_stop_id',shipment_stop_ids[3]),
    jsonb_build_object('daily_work_stop_id',daily_stop_2,'shipment_stop_id',shipment_stop_ids[4])
  );
  attached_count := public.attach_daily_work_stop_shipment_stops(fleet_id,plan_id,assignments);
  if attached_count<>4
     or (select count(*) from public.daily_work_stop_shipment_stops a
         where a.fleet_id=test_block.fleet_id and a.daily_work_stop_id=test_block.daily_stop_1)<>3 then
    raise exception 'One physical stop did not accept several customer shipments';
  end if;

  select a.id into assignment_id from public.daily_work_stop_shipment_stops a
  where a.fleet_id=test_block.fleet_id and a.shipment_stop_id=shipment_stop_ids[4];
  perform public.detach_daily_work_stop_shipment_stop(
    fleet_id,plan_id,assignment_id,'Correction before dispatch'
  );
  if exists(select 1 from public.daily_work_stop_shipment_stops a where a.id=assignment_id) then
    raise exception 'A planned customer shipment stop was not detached';
  end if;
  perform public.attach_daily_work_stop_shipment_stops(fleet_id,plan_id,
    jsonb_build_array(jsonb_build_object('daily_work_stop_id',daily_stop_2,'shipment_stop_id',shipment_stop_ids[4])));

  rejected := false;
  begin
    perform public.attach_daily_work_stop_shipment_stops(fleet_id,plan_id,
      jsonb_build_array(jsonb_build_object('daily_work_stop_id',daily_stop_2,'shipment_stop_id',shipment_stop_ids[1])));
  exception when others then
    get stacked diagnostics message=message_text;
    rejected := message ilike '%address must match%';
  end;
  if not rejected then raise exception 'A shipment stop with a different physical address was attached'; end if;

  rejected := false;
  begin
    perform public.attach_daily_work_stop_shipment_stops(fleet_id,plan_id,
      jsonb_build_array(jsonb_build_object('daily_work_stop_id',daily_stop_1,'shipment_stop_id',shipment_stop_ids[1])));
  exception when unique_violation then rejected := true;
  end;
  if not rejected then raise exception 'A shipment stop was assigned to more than one run stop'; end if;

  perform set_config('request.jwt.claim.sub',driver_user_id::text,true);
  rejected := false;
  begin
    perform public.attach_daily_work_stop_shipment_stops(fleet_id,plan_id,
      jsonb_build_array(jsonb_build_object('daily_work_stop_id',daily_stop_2,'shipment_stop_id',shipment_stop_ids[5])));
  exception when others then
    get stacked diagnostics message=message_text;
    rejected := message ilike '%authorized dispatcher%';
  end;
  if not rejected then raise exception 'A driver was allowed to change run shipment assignments'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);

  rejected := false;
  begin
    perform public.activate_daily_work_plan(fleet_id,plan_id);
  exception when others then
    get stacked diagnostics message=message_text;
    rejected := message ilike '%not attached to this run%';
  end;
  if not rejected then raise exception 'A run activated while an open shipment remained unassigned'; end if;

  perform public.attach_daily_work_stop_shipment_stops(fleet_id,plan_id,
    jsonb_build_array(jsonb_build_object('daily_work_stop_id',daily_stop_2,'shipment_stop_id',shipment_stop_ids[5])));

  if (select count(distinct s.customer_id)
      from public.daily_work_stop_shipment_stops a
      join public.shipments s on s.id=a.shipment_id and s.fleet_id=a.fleet_id
      where a.fleet_id=test_block.fleet_id and a.daily_work_stop_id in (test_block.daily_stop_1,test_block.daily_stop_2))<>5 then
    raise exception 'A single run did not preserve five distinct customer identities';
  end if;

  perform public.activate_daily_work_plan(fleet_id,plan_id);
  if (select p.status from public.daily_work_plans p where p.id=test_block.plan_id and p.fleet_id=test_block.fleet_id)<>'active' then
    raise exception 'The fully assigned multi-customer run did not activate';
  end if;

  insert into pg_temp.multi_customer_run_fixture(
    owner_id,driver_user_id,fleet_id,driver_id,vehicle_id,plan_id,
    customer_1,customer_2,customer_3,customer_4,customer_5,
    shipment_1,shipment_2,shipment_3,shipment_4,shipment_5,
    shipment_stop_1,shipment_stop_2,shipment_stop_3,shipment_stop_4,shipment_stop_5,
    daily_stop_1,daily_stop_2,daily_stop_3
  ) values (
    owner_id,driver_user_id,fleet_id,driver_id,vehicle_id,plan_id,
    customer_ids[1],customer_ids[2],customer_ids[3],customer_ids[4],customer_ids[5],
    shipment_ids[1],shipment_ids[2],shipment_ids[3],shipment_ids[4],shipment_ids[5],
    shipment_stop_ids[1],shipment_stop_ids[2],shipment_stop_ids[3],shipment_stop_ids[4],shipment_stop_ids[5],
    daily_stop_1,daily_stop_2,daily_stop_3
  );
end
$test$;

select set_config('request.jwt.claim.sub',(select driver_user_id::text from pg_temp.multi_customer_run_fixture),true);
select set_config('request.jwt.claim.role','authenticated',true);
set local role authenticated;

do $driver_delivery$
declare
  f record;
  visible_links integer;
  visible_customers integer;
  line_id uuid;
  v_shipment_id uuid;
  v_stop_id uuid;
  i integer;
  result jsonb;
  new_trip_id uuid;
  rejected boolean := false;
  message text;
begin
  select * into f from pg_temp.multi_customer_run_fixture;
  new_trip_id:=public.start_daily_work_plan_trip(
    f.fleet_id,f.plan_id,
    jsonb_build_object(
      'צמיגים ולחץ אוויר תקינים',true,
      'בלמים ובלם חניה תקינים',true,
      'אורות, איתותים וצופר תקינים',true,
      'מראות, שמשות ומגבים תקינים',true,
      'אין נזילות או נזק גלוי',true,
      'המטען מאובטח והמשקל מתאים',true,
      'מסמכי רכב ורישיון נהיגה בתוקף',true
    )
  );
  if new_trip_id is null or not exists(
    select 1 from public.trips tr
    where tr.id=new_trip_id and tr.daily_work_plan_id=f.plan_id and tr.status='active'
  ) then raise exception 'A passing pre-trip inspection did not open a GPS trip for the daily run'; end if;
  insert into public.trip_locations(trip_id,driver_id,latitude,longitude,speed_kmh,heading_degrees)
  values(new_trip_id,f.driver_id,32.8,35.5,0,180);
  if not exists(select 1 from public.trip_locations l where l.trip_id=new_trip_id and l.driver_id=f.driver_id) then
    raise exception 'The assigned driver could not save a GPS point for the multi-customer run';
  end if;

  select count(*) into visible_links from public.daily_work_stop_shipment_stops
    where fleet_id=f.fleet_id;
  if visible_links<>5 then raise exception 'Assigned driver cannot see the five stops in their multi-customer run'; end if;
  select count(*) into visible_customers from public.customers where fleet_id=f.fleet_id;
  if visible_customers<>0 then raise exception 'Assigned driver can read the commercial customer master'; end if;

  -- Record a completed result for every customer shipment attached to the
  -- two physical stops, then issue a manager-documented exception note for
  -- each missing recipient signature through the real delivery-document RPC.
  for i in 1..5 loop
    case i
      when 1 then v_shipment_id:=f.shipment_1; v_stop_id:=f.shipment_stop_1;
      when 2 then v_shipment_id:=f.shipment_2; v_stop_id:=f.shipment_stop_2;
      when 3 then v_shipment_id:=f.shipment_3; v_stop_id:=f.shipment_stop_3;
      when 4 then v_shipment_id:=f.shipment_4; v_stop_id:=f.shipment_stop_4;
      else v_shipment_id:=f.shipment_5; v_stop_id:=f.shipment_stop_5;
    end case;
    select sl.id into line_id from public.shipment_stop_lines sl
    where sl.fleet_id=f.fleet_id and sl.shipment_id=v_shipment_id and sl.stop_id=v_stop_id
    limit 1;
    result := public.record_shipment_stop_result(
      f.fleet_id,v_shipment_id,v_stop_id,gen_random_uuid(),
      jsonb_build_array(jsonb_build_object(
        'stop_line_id',line_id,'delivered_quantity',1,
        'damaged_quantity',0,'rejected_quantity',0,'returned_quantity',0
      )),null
    );
    if result->>'stop_status'<>'completed' then
      raise exception 'Assigned driver could not complete customer shipment stop % during the active multi-customer run',i;
    end if;
  end loop;

  perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
  for i in 1..5 loop
    case i
      when 1 then v_shipment_id:=f.shipment_1; v_stop_id:=f.shipment_stop_1;
      when 2 then v_shipment_id:=f.shipment_2; v_stop_id:=f.shipment_stop_2;
      when 3 then v_shipment_id:=f.shipment_3; v_stop_id:=f.shipment_stop_3;
      when 4 then v_shipment_id:=f.shipment_4; v_stop_id:=f.shipment_stop_4;
      else v_shipment_id:=f.shipment_5; v_stop_id:=f.shipment_stop_5;
    end case;
    perform public.complete_delivery_document(
      f.fleet_id,v_shipment_id,v_stop_id,gen_random_uuid(),
      null,null,'{}'::text[],null,null,null,
      'Recipient signature unavailable; manager-approved exception',
      0,0,0,null,null
    );
  end loop;
  perform set_config('request.jwt.claim.sub',f.driver_user_id::text,true);

  rejected:=false;
  begin
    perform public.finish_trip(f.fleet_id,new_trip_id);
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%every physical run stop%'
      or message ilike '%נותרו תחנות קו ללא שקילה והשלמה%';
  end;
  if not rejected then raise exception 'GPS trip closed while a physical stop was still pending'; end if;

  rejected:=false;
  begin
    perform public.skip_daily_work_stop(f.fleet_id,f.plan_id,f.daily_stop_3,'short');
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%between 8 and 500 characters%';
  end;
  if not rejected then raise exception 'A physical stop was skipped without a valid reason'; end if;

  perform public.record_daily_load_operation(
    f.fleet_id,f.plan_id,f.daily_stop_1,gen_random_uuid(),'unload',
    3000,18000,8000,now(),'weighbridge_ticket','WB-MULTI-STOP-1',0
  );
  perform public.record_daily_load_operation(
    f.fleet_id,f.plan_id,f.daily_stop_2,gen_random_uuid(),'unload',
    2000,16000,7000,now(),'weighbridge_ticket','WB-MULTI-STOP-2',1
  );
  perform public.skip_daily_work_stop(
    f.fleet_id,f.plan_id,f.daily_stop_3,'התחנה הפיזית לא נדרשה לאחר שינוי מסלול'
  );
  if (select count(*) from public.daily_work_stop_status_events e where e.fleet_id=f.fleet_id and e.plan_id=f.plan_id)<>1 then
    raise exception 'Skipped physical stop did not create an immutable audit event';
  end if;
  perform public.finish_trip(f.fleet_id,new_trip_id);
  if (select p.status from public.daily_work_plans p where p.id=f.plan_id and p.fleet_id=f.fleet_id)<>'completed' then
    raise exception 'Finishing the GPS trip did not close the daily distribution run';
  end if;

  begin
    insert into public.daily_work_stop_shipment_stops(
      fleet_id,daily_work_stop_id,shipment_id,shipment_stop_id,created_by
    ) values(f.fleet_id,f.daily_stop_1,f.shipment_1,f.shipment_stop_1,f.driver_user_id);
  exception when insufficient_privilege then rejected:=true;
  end;
  if not rejected then raise exception 'Driver was able to write directly to the run assignment table'; end if;
end
$driver_delivery$;

reset role;
select set_config('request.jwt.claim.sub',(select owner_id::text from pg_temp.multi_customer_run_fixture),true);

do $audit$
declare
  f record;
  rejected boolean := false;
  message text;
  assignment_id uuid;
  reschedule_shipment_id uuid;
  reschedule_stop_id uuid;
begin
  select * into f from pg_temp.multi_customer_run_fixture;
  -- Create a new, still-pending shipment after the main run has completed.
  -- Seed its assignment to the completed run so the release RPC can prove that
  -- undelivered work may be detached for rescheduling without rewriting history.
  reschedule_shipment_id:=public.create_shipment_for_customer(
    f.fleet_id,f.customer_5,'PO-RESCHEDULE','DEL-RESCHEDULE',
    ((current_date+2)::timestamp at time zone 'Asia/Jerusalem'),
    f.driver_id,f.vehicle_id,'',
    '[{"description":"ארגזי מזון","unit":"carton","planned_quantity":1}]'::jsonb,
    jsonb_build_array(jsonb_build_object('address','מחסן דרום, ישראל','items',jsonb_build_array(
      jsonb_build_object('line_index',0,'planned_quantity',1)
    ))),
    gen_random_uuid()
  );
  select st.id into reschedule_stop_id
  from public.shipment_stops st
  where st.fleet_id=f.fleet_id and st.shipment_id=reschedule_shipment_id
  limit 1;
  insert into public.daily_work_stop_shipment_stops(
    fleet_id,daily_work_stop_id,shipment_id,shipment_stop_id,created_by
  ) values(f.fleet_id,f.daily_stop_2,reschedule_shipment_id,reschedule_stop_id,f.owner_id);
  select a.id into assignment_id from public.daily_work_stop_shipment_stops a
  where a.fleet_id=f.fleet_id and a.shipment_stop_id=reschedule_stop_id;
  perform public.detach_daily_work_stop_shipment_stop(
    f.fleet_id,f.plan_id,assignment_id,'Reschedule undelivered delivery'
  );
  if exists(select 1 from public.daily_work_stop_shipment_stops a where a.id=assignment_id) then
    raise exception 'An undelivered stop could not be released from a completed run';
  end if;
  begin
    update public.daily_work_stop_shipment_events
    set reason='attempted rewrite'
    where fleet_id=f.fleet_id;
  exception when others then
    get stacked diagnostics message=message_text;
    rejected := message ilike '%immutable%';
  end;
  if not rejected then raise exception 'Run shipment assignment audit events were mutable'; end if;
  rejected := false;
  begin
    update public.daily_work_stop_status_events
    set reason='attempted rewrite'
    where fleet_id=f.fleet_id;
  exception when others then
    get stacked diagnostics message=message_text;
    rejected := message ilike '%immutable%';
  end;
  if not rejected then raise exception 'Skipped-stop audit events were mutable'; end if;
end
$audit$;

select
  'one physical truck stop serves multiple customer shipments' as scenario,
  'PASS' as outcome
union all
select 'run activation waits until all assigned customer shipments and pending delivery stops are attached','PASS'
union all
select 'schedule-date mismatch, address mismatch, duplicate stop assignment and unauthorized driver writes are rejected','PASS'
union all
select 'assigned driver sees run assignments but not the commercial customer master','PASS'
union all
select 'assigned driver can complete a customer-specific shipment stop during the active GPS trip','PASS'
union all
select 'pre-trip inspection opens a GPS trip and finishing it closes the distribution run','PASS'
union all
select 'assigned driver can save a GPS location on the multi-customer trip','PASS'
union all
select 'GPS trip cannot close with pending physical stops and skip requires a valid reason','PASS'
union all
select 'physical run stops must be completed or skipped with a reason before GPS trip closure','PASS'
union all
select 'both shipment-link and skipped-stop audit histories are immutable','PASS'
union all
select 'undelivered customer stops can be released from a completed run for rescheduling','PASS';

rollback;
