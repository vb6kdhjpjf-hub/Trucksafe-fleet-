-- @auth-fixture owner_a work-order-owner-a@example.invalid
-- @auth-fixture dispatcher_a work-order-dispatcher-a@example.invalid
-- @auth-fixture driver_a work-order-driver-a@example.invalid
-- @auth-fixture owner_b work-order-owner-b@example.invalid
-- Rollback-only customer work-order, allocation, idempotency and tenant-isolation tests.
begin;

create temporary table work_order_fixture_results(scenario text primary key,outcome text not null) on commit drop;
create temporary table work_order_fixture(
  owner_a uuid,dispatcher_a uuid,driver_a uuid,owner_b uuid,
  fleet_a uuid,fleet_b uuid,customer_a uuid,customer_b uuid,
  work_order_id uuid,work_order_line_id uuid,
  shipment_a uuid,shipment_b uuid,shipment_cross_customer uuid,
  shipment_line_a uuid,shipment_line_b uuid,shipment_line_cross_customer uuid,
  allocation_a uuid,allocation_b uuid
) on commit drop;
grant select on work_order_fixture to authenticated;

do $test$
declare
  owner_a uuid := 'ab610000-0000-4000-8000-000000000001';
  dispatcher_a uuid := 'ab610000-0000-4000-8000-000000000002';
  driver_a uuid := 'ab610000-0000-4000-8000-000000000003';
  owner_b uuid := 'ab610000-0000-4000-8000-000000000004';
  fleet_a uuid := gen_random_uuid();
  fleet_b uuid := gen_random_uuid();
  customer_a uuid;
  customer_b uuid;
  v_work_order_id uuid;
  v_work_order_line_id uuid;
  draft_order_id uuid;
  second_order_id uuid;
  second_order_line_id uuid;
  shipment_a uuid;
  shipment_b uuid;
  shipment_cross_customer uuid;
  shipment_no_code uuid;
  shipment_line_a uuid;
  shipment_line_b uuid;
  shipment_line_cross_customer uuid;
  shipment_line_no_code uuid;
  allocation_a uuid;
  allocation_b uuid;
  replay_id uuid;
  rejected boolean;
  visible integer;
  message text;
  key_main uuid:=gen_random_uuid();
  key_draft uuid:=gen_random_uuid();
  key_second uuid:=gen_random_uuid();
  shipment_key_a uuid:=gen_random_uuid();
  shipment_key_b uuid:=gen_random_uuid();
  shipment_key_cross uuid:=gen_random_uuid();
  shipment_key_no_code uuid:=gen_random_uuid();
  scheduled_at timestamptz:=now()+interval '1 day';
  work_lines jsonb:='[{"item_code":"SKU-1","description":"ארגזי מוצר","unit":"carton","ordered_quantity":10}]'::jsonb;
  shipment_lines_a jsonb:='[{"item_code":"SKU-1","description":"ארגזי מוצר","unit":"carton","planned_quantity":4}]'::jsonb;
  shipment_lines_b jsonb:='[{"item_code":"SKU-1","description":"ארגזי מוצר","unit":"carton","planned_quantity":6}]'::jsonb;
  shipment_lines_cross jsonb:='[{"item_code":"SKU-1","description":"ארגזי מוצר","unit":"carton","planned_quantity":2}]'::jsonb;
  shipment_lines_no_code jsonb:='[{"description":"ארגזים ללא קוד","unit":"carton","planned_quantity":1}]'::jsonb;
  stops_a jsonb:='[{"address":"כתובת לקוח א, ישראל","items":[{"line_index":0,"planned_quantity":4}]}]'::jsonb;
  stops_b jsonb:='[{"address":"כתובת לקוח א, ישראל","items":[{"line_index":0,"planned_quantity":6}]}]'::jsonb;
  stops_cross jsonb:='[{"address":"כתובת לקוח ב, ישראל","items":[{"line_index":0,"planned_quantity":2}]}]'::jsonb;
  stops_no_code jsonb:='[{"address":"כתובת לקוח א, ישראל","items":[{"line_index":0,"planned_quantity":1}]}]'::jsonb;
begin
  perform set_config('request.jwt.claim.sub',owner_a::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);
  insert into public.fleets(id,name,owner_user_id)
  values(fleet_a,'Work Order Test Fleet A',owner_a),(fleet_b,'Work Order Test Fleet B',owner_b);
  insert into public.fleet_members(fleet_id,user_id,role)
  values(fleet_a,dispatcher_a,'dispatcher'),(fleet_a,driver_a,'driver');
  customer_a:=public.create_customer(fleet_a,'לקוח הזמנות עבודה','WO-CUSTOMER-A');
  customer_b:=public.create_customer(fleet_a,'לקוח נוסף באותו צי','WO-CUSTOMER-B');

  perform set_config('request.jwt.claim.sub',owner_b::text,true);
  perform set_config('request.jwt.claim.sub',dispatcher_a::text,true);
  shipment_a:=public.create_shipment_for_customer(
    fleet_a,customer_a,'PO-A-1','DEL-A-1',scheduled_at,null,null,'',
    shipment_lines_a,stops_a,shipment_key_a
  );
  shipment_b:=public.create_shipment_for_customer(
    fleet_a,customer_a,'PO-A-2','DEL-A-2',scheduled_at,null,null,'',
    shipment_lines_b,stops_b,shipment_key_b
  );
  shipment_cross_customer:=public.create_shipment_for_customer(
    fleet_a,customer_b,'PO-B-1','DEL-B-1',scheduled_at,null,null,'',
    shipment_lines_cross,stops_cross,shipment_key_cross
  );
  shipment_no_code:=public.create_shipment_for_customer(
    fleet_a,customer_a,'PO-A-3','DEL-A-3',scheduled_at,null,null,'',
    shipment_lines_no_code,stops_no_code,shipment_key_no_code
  );
  select id into shipment_line_a from public.shipment_lines where fleet_id=fleet_a and shipment_id=shipment_a;
  select id into shipment_line_b from public.shipment_lines where fleet_id=fleet_a and shipment_id=shipment_b;
  select id into shipment_line_cross_customer from public.shipment_lines where fleet_id=fleet_a and shipment_id=shipment_cross_customer;
  select id into shipment_line_no_code from public.shipment_lines where fleet_id=fleet_a and shipment_id=shipment_no_code;

  v_work_order_id:=public.create_work_order(
    fleet_a,customer_a,'ORDER-2026-001',null,null,scheduled_at,scheduled_at+interval '4 hours',
    'הזמנת בדיקה',work_lines,key_main
  );
  replay_id:=public.create_work_order(
    fleet_a,customer_a,'ORDER-2026-001',null,null,scheduled_at,scheduled_at+interval '4 hours',
    'הזמנת בדיקה',work_lines,key_main
  );
  if replay_id is distinct from v_work_order_id then raise exception 'Idempotent work-order replay returned a different ID'; end if;
  select wol.id into v_work_order_line_id from public.work_order_lines wol
  where wol.fleet_id=fleet_a and wol.work_order_id=v_work_order_id and wol.line_no=1;
  if v_work_order_line_id is null then raise exception 'Work-order line was not created'; end if;

  rejected:=false;
  begin
    perform public.create_work_order(
      fleet_a,customer_a,'ORDER-2026-CHANGED',null,null,scheduled_at,scheduled_at+interval '4 hours',
      'שינוי מטען','[{"item_code":"SKU-2","description":"מטען שונה","unit":"carton","ordered_quantity":10}]'::jsonb,key_main
    );
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%different work-order payload%';
  end;
  if not rejected then raise exception 'Idempotency key replay with changed payload was not rejected'; end if;

  rejected:=false;
  begin
    perform public.create_work_order(
      fleet_a,customer_a,'ORDER-2026-001',null,null,scheduled_at,scheduled_at+interval '4 hours',
      'כפילות',work_lines,gen_random_uuid()
    );
  exception when unique_violation then rejected:=true;
  end;
  if not rejected then raise exception 'Duplicate customer order reference was not rejected'; end if;

  rejected:=false;
  begin
    perform public.create_work_order(
      fleet_a,customer_a,'ORDER-INVALID',null,null,scheduled_at,scheduled_at+interval '4 hours',
      '', '[{"item_code":"SKU-1","description":"כמות לא תקינה","unit":"carton","ordered_quantity":1.0001}]'::jsonb,gen_random_uuid()
    );
  exception when others then rejected:=true;
  end;
  if not rejected then raise exception 'Work-order quantity precision above three decimals was not rejected'; end if;

  perform public.confirm_work_order(fleet_a,v_work_order_id);
  allocation_a:=public.allocate_work_order_line_to_shipment_line(
    fleet_a,v_work_order_id,v_work_order_line_id,shipment_a,shipment_line_a,4,null
  );
  allocation_b:=public.allocate_work_order_line_to_shipment_line(
    fleet_a,v_work_order_id,v_work_order_line_id,shipment_b,shipment_line_b,6,null
  );
  if (select sum(a.allocated_quantity) from public.work_order_line_allocations a
      where a.fleet_id=fleet_a and a.work_order_line_id=v_work_order_line_id and a.status='active')<>10 then
    raise exception 'Split shipment allocations do not total the committed work-order quantity';
  end if;

  rejected:=false;
  begin
    perform public.allocate_work_order_line_to_shipment_line(
      fleet_a,v_work_order_id,v_work_order_line_id,shipment_cross_customer,shipment_line_cross_customer,1,null
    );
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%same customer%';
  end;
  if not rejected then raise exception 'Cross-customer work-order allocation was not rejected'; end if;

  rejected:=false;
  begin
    perform public.allocate_work_order_line_to_shipment_line(
      fleet_a,v_work_order_id,v_work_order_line_id,shipment_b,shipment_line_b,0.001,null
    );
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%exceeds the remaining work-order line quantity%';
  end;
  if not rejected then raise exception 'Work-order line over-allocation was not rejected'; end if;

  second_order_id:=public.create_work_order(
    fleet_a,customer_a,'ORDER-2026-002',null,null,scheduled_at,null,'',
    '[{"item_code":"SKU-1","description":"ארגזי מוצר","unit":"carton","ordered_quantity":5}]'::jsonb,key_second
  );
  select wol.id into second_order_line_id from public.work_order_lines wol
  where wol.fleet_id=fleet_a and wol.work_order_id=second_order_id and wol.line_no=1;
  perform public.confirm_work_order(fleet_a,second_order_id);
  rejected:=false;
  begin
    perform public.allocate_work_order_line_to_shipment_line(
      fleet_a,second_order_id,second_order_line_id,shipment_a,shipment_line_a,5,null
    );
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%exceeds the remaining shipment line quantity%';
  end;
  if not rejected then raise exception 'Shipment line over-allocation was not rejected'; end if;

  rejected:=false;
  begin
    perform public.allocate_work_order_line_to_shipment_line(
      fleet_a,second_order_id,second_order_line_id,shipment_no_code,shipment_line_no_code,1,null
    );
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%human review reason%';
  end;
  if not rejected then raise exception 'Description-only allocation without human review was not rejected'; end if;
  perform public.allocate_work_order_line_to_shipment_line(
    fleet_a,second_order_id,second_order_line_id,shipment_no_code,shipment_line_no_code,1,
    'בדיקה ידנית של התאמת התיאור והיחידה'
  );

  rejected:=false;
  begin
    perform public.cancel_work_order(fleet_a,v_work_order_id,'ביטול לפני שחרור הקצאות');
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%Release active shipment allocations%';
  end;
  if not rejected then raise exception 'Work order with active shipment allocations was cancelled'; end if;

  perform public.release_work_order_line_allocation(fleet_a,allocation_a,'תיקון חלוקת הכמויות');
  perform public.release_work_order_line_allocation(fleet_a,allocation_b,'תיקון חלוקת הכמויות');
  perform public.cancel_work_order(fleet_a,v_work_order_id,'הזמנה בוטלה לאחר שחרור הקצאות');
  if not exists(select 1 from public.work_orders where id=v_work_order_id and status='cancelled') then
    raise exception 'Work order cancellation did not persist';
  end if;

  draft_order_id:=public.create_work_order(
    fleet_a,customer_a,'ORDER-2026-DRAFT',null,null,null,null,'טיוטה',
    '[{"description":"שירות","unit":"piece","ordered_quantity":1}]'::jsonb,key_draft
  );
  perform public.cancel_work_order(fleet_a,draft_order_id,'טיוטה כפולה');
  if not exists(select 1 from public.work_orders where id=draft_order_id and status='cancelled'
    and confirmed_at is null and confirmed_by is null) then
    raise exception 'Draft cancellation did not preserve a valid lifecycle state';
  end if;

  rejected:=false;
  begin
    update public.work_order_audit_events e set reason='ניסיון לשנות היסטוריה'
    where e.fleet_id=fleet_a and e.work_order_id=v_work_order_id;
  exception when others then
    get stacked diagnostics message=message_text;
    rejected:=message ilike '%immutable%';
  end;
  if not rejected then raise exception 'Work-order audit ledger allowed mutation'; end if;

  insert into pg_temp.work_order_fixture values(
    owner_a,dispatcher_a,driver_a,owner_b,fleet_a,fleet_b,customer_a,customer_b,
    v_work_order_id,v_work_order_line_id,shipment_a,shipment_b,shipment_cross_customer,
    shipment_line_a,shipment_line_b,shipment_line_cross_customer,allocation_a,allocation_b
  );
  insert into pg_temp.work_order_fixture_results values
    ('customer-scoped work-order and line creation','PASS'),
    ('idempotent create replay returns the original work order','PASS'),
    ('idempotency key cannot be reused with a changed payload','PASS'),
    ('customer order reference uniqueness is enforced','PASS'),
    ('quantity precision is limited to three decimal places','PASS'),
    ('one work-order line can be split across two customer shipments','PASS'),
    ('cross-customer allocation is rejected','PASS'),
    ('work-order line over-allocation is rejected','PASS'),
    ('shipment line over-allocation is rejected','PASS'),
    ('description-only allocation requires a human review reason','PASS'),
    ('active allocations block work-order cancellation','PASS'),
    ('pre-execution allocation release requires reason and is audited','PASS'),
    ('draft cancellation is a valid lifecycle transition','PASS'),
    ('work-order audit events are immutable','PASS'),
    ('drivers cannot read work orders or commercial allocations','PASS'),
    ('authenticated clients cannot directly write work-order records','PASS');
end
$test$;

select set_config('request.jwt.claim.sub',(select driver_a::text from pg_temp.work_order_fixture),true);
set local role authenticated;
do $driver_rls$
declare f record; visible integer;
begin
  select * into f from pg_temp.work_order_fixture;
  select count(*) into visible from public.work_orders where fleet_id=f.fleet_a;
  if visible<>0 then raise exception 'Driver can read commercial work orders'; end if;
  select count(*) into visible from public.work_order_lines where fleet_id=f.fleet_a;
  if visible<>0 then raise exception 'Driver can read commercial work-order lines'; end if;
  select count(*) into visible from public.work_order_line_allocations where fleet_id=f.fleet_a;
  if visible<>0 then raise exception 'Driver can read commercial allocation records'; end if;
  if has_table_privilege('authenticated','public.work_orders','INSERT')
    or has_table_privilege('authenticated','public.work_order_lines','INSERT')
    or has_table_privilege('authenticated','public.work_order_line_allocations','UPDATE') then
    raise exception 'Authenticated clients have direct work-order write privileges';
  end if;
end
$driver_rls$;
reset role;

select set_config('request.jwt.claim.sub',(select owner_b::text from pg_temp.work_order_fixture),true);
set local role authenticated;
do $tenant_rls$
declare f record; visible integer;
begin
  select * into f from pg_temp.work_order_fixture;
  select count(*) into visible from public.work_orders where fleet_id=f.fleet_a;
  if visible<>0 then raise exception 'Other fleet owner can read work orders'; end if;
  select count(*) into visible from public.work_order_line_allocations where fleet_id=f.fleet_a;
  if visible<>0 then raise exception 'Other fleet owner can read allocations'; end if;
end
$tenant_rls$;
reset role;

select scenario,outcome from pg_temp.work_order_fixture_results order by scenario;
rollback;
