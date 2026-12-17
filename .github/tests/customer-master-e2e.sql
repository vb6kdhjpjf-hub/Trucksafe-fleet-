-- @auth-fixture owner_id customer-owner@example.invalid
-- @auth-fixture dispatcher_id customer-dispatcher@example.invalid
-- @auth-fixture driver_user_id customer-driver@example.invalid
-- @auth-fixture other_owner_id customer-other-owner@example.invalid
-- Rollback-only customer master, tenant isolation and shipment linkage tests. Test project only.
begin;
\ir ../../supabase/migrations/20261217120000_add_customer_master_and_shipment_link.sql

create temporary table customer_master_test_results (
  scenario text primary key,
  outcome text not null
) on commit drop;

do $test$
declare
  owner_id uuid := 'a3000000-0000-4000-8000-000000000001';
  dispatcher_id uuid := 'a3000000-0000-4000-8000-000000000002';
  driver_user_id uuid := 'a3000000-0000-4000-8000-000000000003';
  other_owner_id uuid := 'a3000000-0000-4000-8000-000000000004';
  v_fleet_id uuid := gen_random_uuid();
  v_other_fleet_id uuid := gen_random_uuid();
  v_customer_id uuid;
  v_second_customer_id uuid;
  v_other_customer_id uuid;
  v_site_id uuid;
  v_shipment_id uuid;
  v_replayed_shipment_id uuid;
  v_event_count integer;
  v_rejected boolean;
  v_error_message text;
  v_request_key uuid := gen_random_uuid();
  v_scheduled_at timestamptz := now()+interval '1 day';
  v_line_payload jsonb := '[{"description":"משטחי שתייה","unit":"pallet","planned_quantity":2}]'::jsonb;
  v_stop_payload jsonb := '[{"address":"מרכז הפצה צפון","stop_type":"delivery","items":[{"line_index":0,"planned_quantity":2}]}]'::jsonb;
begin
  perform set_config('trucksafe_test.fleet_id',v_fleet_id::text,true);
  perform set_config('trucksafe_test.other_fleet_id',v_other_fleet_id::text,true);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  insert into public.fleets(id,name,owner_user_id) values
    (v_fleet_id,'Customer Master Test Fleet',owner_id),
    (v_other_fleet_id,'Other Customer Test Fleet',other_owner_id);
  -- Fleet creation trigger creates the owner memberships.
  insert into public.fleet_members(fleet_id,user_id,role) values
    (v_fleet_id,dispatcher_id,'dispatcher'),
    (v_fleet_id,driver_user_id,'driver');

  v_customer_id := public.create_customer(
    v_fleet_id,'לקוח בדיקה','חברת בדיקה בע״מ','515151515','0501234567','ops@example.invalid'
  );
  v_second_customer_id := public.create_customer(v_fleet_id,'לקוח שני',null,null,null,null);
  v_site_id := public.create_customer_site(
    v_fleet_id,v_customer_id,'מרכז הפצה צפון','אזור תעשייה צפון 10','עכו','24000',
    'איש קשר בדיקה','0507654321','לתאם פריקה מראש'
  );

  select count(*) into v_event_count
  from public.customer_events e
  where e.fleet_id=v_fleet_id and e.customer_id=v_customer_id
    and e.event_type in ('customer_created','site_created');
  if v_event_count <> 2 then raise exception 'Customer and site creation audit events were not recorded'; end if;
  insert into customer_master_test_results values
    ('customer and delivery site creation records append-only audit events','PASS');

  perform public.update_customer_site(
    v_fleet_id,v_customer_id,v_site_id,'מרכז הפצה צפוני','אזור תעשייה צפון 12','עכו','24000',
    'איש קשר חדש','0507654322','יש לתאם פריקה מראש'
  );
  perform public.update_customer(
    v_fleet_id,v_customer_id,'לקוח בדיקה מעודכן','חברת בדיקה בע״מ','515151515','0501234567','ops@example.invalid'
  );
  if not exists(select 1 from public.customer_events e
    where e.fleet_id=v_fleet_id and e.customer_id=v_customer_id
      and e.site_id=v_site_id and e.event_type='site_updated')
    or not exists(select 1 from public.customer_events e
    where e.fleet_id=v_fleet_id and e.customer_id=v_customer_id
      and e.site_id is null and e.event_type='customer_updated') then
    raise exception 'Customer/site update audit events are missing';
  end if;
  insert into customer_master_test_results values
    ('customer and site updates are recorded with field-name-only audit events','PASS');

  perform set_config('request.jwt.claim.sub',other_owner_id::text,true);
  v_other_customer_id := public.create_customer(v_other_fleet_id,'לקוח בצי אחר',null,null,null,null);

  perform set_config('request.jwt.claim.sub',dispatcher_id::text,true);
  v_shipment_id := public.create_shipment_for_customer(
    v_fleet_id,v_customer_id,'PO-CUSTOMER-1','DEL-CUSTOMER-1',v_scheduled_at,
    null,null,'',v_line_payload,v_stop_payload,v_request_key
  );
  if not exists(select 1 from public.shipments s
    where s.id=v_shipment_id and s.fleet_id=v_fleet_id
      and s.customer_id=v_customer_id and s.customer_name='לקוח בדיקה מעודכן') then
    raise exception 'Shipment was not linked to the selected customer with a name snapshot';
  end if;

  -- A retry after the customer is renamed must preserve the original snapshot.
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.update_customer(
    v_fleet_id,v_customer_id,'שם לקוח חדש לאחר יצירת משלוח','חברת בדיקה בע״מ',
    '515151515','0501234567','ops@example.invalid'
  );
  perform set_config('request.jwt.claim.sub',dispatcher_id::text,true);
  v_replayed_shipment_id := public.create_shipment_for_customer(
    v_fleet_id,v_customer_id,'PO-CUSTOMER-1','DEL-CUSTOMER-1',v_scheduled_at,
    null,null,'',v_line_payload,v_stop_payload,v_request_key
  );
  if v_replayed_shipment_id is distinct from v_shipment_id then
    raise exception 'Idempotent shipment retry returned a different shipment';
  end if;
  if (select s.customer_name from public.shipments s where s.id=v_shipment_id)
      is distinct from 'לקוח בדיקה מעודכן' then
    raise exception 'Shipment customer-name snapshot changed after customer master rename';
  end if;
  insert into customer_master_test_results values
    ('shipment links to normalized customer and retries preserve the original name snapshot','PASS');

  v_rejected := false;
  begin
    perform public.create_shipment_for_customer(
      v_fleet_id,v_second_customer_id,'PO-CUSTOMER-1','DEL-CUSTOMER-1',v_scheduled_at,
      null,null,'',v_line_payload,v_stop_payload,v_request_key
    );
  exception when others then
    get stacked diagnostics v_error_message=message_text;
    v_rejected := v_error_message ilike '%different customer%';
  end;
  if not v_rejected then raise exception 'Idempotency key replay with a different customer was not rejected'; end if;
  insert into customer_master_test_results values
    ('shipment idempotency key cannot be replayed with another customer','PASS');

  v_rejected := false;
  begin
    perform public.create_shipment_for_customer(
      v_fleet_id,v_customer_id,'PO-CHANGED','DEL-CUSTOMER-1',v_scheduled_at,
      null,null,'',v_line_payload,v_stop_payload,v_request_key
    );
  exception when others then
    get stacked diagnostics v_error_message=message_text;
    v_rejected := v_error_message ilike '%different request%';
  end;
  if not v_rejected then raise exception 'Idempotency key replay with a changed shipment payload was not rejected'; end if;
  insert into customer_master_test_results values
    ('shipment idempotency rejects changed payload on retry','PASS');

  v_rejected := false;
  begin
    update public.shipments set customer_id=v_other_customer_id
    where id=v_shipment_id and fleet_id=v_fleet_id;
  exception when foreign_key_violation then v_rejected := true;
  end;
  if not v_rejected then raise exception 'Cross-fleet customer reference was accepted on shipment'; end if;
  insert into customer_master_test_results values
    ('composite foreign key prevents cross-fleet shipment-to-customer linkage','PASS');

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  v_rejected := false;
  begin
    perform public.create_customer_site(
      v_fleet_id,v_other_customer_id,'אתר זר','כתובת לא שייכת',null,null,null,null,null
    );
  exception when others then
    get stacked diagnostics v_error_message=message_text;
    v_rejected := v_error_message ilike '%not found in this fleet%';
  end;
  if not v_rejected then raise exception 'Customer site was created for a customer in another fleet'; end if;
  insert into customer_master_test_results values
    ('customer site RPC rejects a customer belonging to another fleet','PASS');

  v_rejected := false;
  begin
    perform public.archive_customer(v_fleet_id,v_customer_id);
  exception when others then
    get stacked diagnostics v_error_message=message_text;
    v_rejected := v_error_message ilike '%Archive active customer sites%';
  end;
  if not v_rejected then raise exception 'Customer with active sites was archived'; end if;
  perform public.archive_customer_site(v_fleet_id,v_customer_id,v_site_id);
  perform public.archive_customer(v_fleet_id,v_customer_id);
  if not exists(select 1 from public.customers c
    where c.fleet_id=v_fleet_id and c.id=v_customer_id and c.status='archived')
    or not exists(select 1 from public.customer_sites s
    where s.fleet_id=v_fleet_id and s.id=v_site_id and s.status='archived') then
    raise exception 'Customer/site archive lifecycle did not persist';
  end if;
  insert into customer_master_test_results values
    ('customer archival requires active sites to be archived first and preserves history','PASS');
end;
$test$;

set local role authenticated;
do $rls_dispatcher$
declare
  v_fleet_id uuid := current_setting('trucksafe_test.fleet_id')::uuid;
  v_other_fleet_id uuid := current_setting('trucksafe_test.other_fleet_id')::uuid;
  v_dispatcher_id uuid := (select id from auth.users where email='customer-dispatcher@example.invalid');
  v_rejected boolean := false;
begin
  perform set_config('request.jwt.claim.sub',v_dispatcher_id::text,true);
  if (select count(*) from public.customers c where c.fleet_id=v_fleet_id) <> 2 then
    raise exception 'Dispatcher cannot read its own fleet customer master';
  end if;
  if (select count(*) from public.customers c where c.fleet_id=v_other_fleet_id) <> 0 then
    raise exception 'Dispatcher can read another fleet customer master';
  end if;
  if (select count(*) from public.customer_events e where e.fleet_id=v_fleet_id) <> 0 then
    raise exception 'Dispatcher can read manager-only customer audit events';
  end if;
  begin
    perform public.create_customer(v_fleet_id,'אסור למפעיל',null,null,null,null);
  exception when raise_exception then v_rejected := true;
  end;
  if not v_rejected then raise exception 'Dispatcher was allowed to create a customer'; end if;
  v_rejected := false;
  begin
    insert into public.customers(fleet_id,display_name,created_by,updated_by)
    values(v_fleet_id,'כתיבה ישירה אסורה',v_dispatcher_id,v_dispatcher_id);
  exception when insufficient_privilege then v_rejected := true;
  end;
  if not v_rejected then raise exception 'Authenticated browser role received direct customer table write access'; end if;
end;
$rls_dispatcher$;
reset role;
insert into customer_master_test_results values
  ('dispatcher has fleet-scoped read only access and no direct master writes','PASS');

set local role authenticated;
do $rls_driver$
declare
  v_fleet_id uuid := current_setting('trucksafe_test.fleet_id')::uuid;
  v_driver_id uuid := (select id from auth.users where email='customer-driver@example.invalid');
begin
  perform set_config('request.jwt.claim.sub',v_driver_id::text,true);
  if (select count(*) from public.customers c where c.fleet_id=v_fleet_id) <> 0
    or (select count(*) from public.customer_sites s where s.fleet_id=v_fleet_id) <> 0 then
    raise exception 'Driver can read commercial customer master data';
  end if;
end;
$rls_driver$;
reset role;
insert into customer_master_test_results values
  ('driver cannot read customer or customer-site master data','PASS');

set local role authenticated;
do $rls_other_owner$
declare
  v_fleet_id uuid := current_setting('trucksafe_test.fleet_id')::uuid;
  v_other_fleet_id uuid := current_setting('trucksafe_test.other_fleet_id')::uuid;
  v_owner_id uuid := (select id from auth.users where email='customer-other-owner@example.invalid');
begin
  perform set_config('request.jwt.claim.sub',v_owner_id::text,true);
  if (select count(*) from public.customers c where c.fleet_id=v_other_fleet_id) <> 1
    or (select count(*) from public.customers c where c.fleet_id=v_fleet_id) <> 0 then
    raise exception 'Fleet owner customer reads are not isolated to their own tenant';
  end if;
end;
$rls_other_owner$;
reset role;
insert into customer_master_test_results values
  ('owner reads only its own tenant customer records','PASS');

select scenario,outcome from customer_master_test_results order by scenario;
rollback;
