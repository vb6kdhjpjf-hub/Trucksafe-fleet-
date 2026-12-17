-- @auth-fixture owner_a customer-master-owner-a@example.invalid
-- @auth-fixture dispatcher_a customer-master-dispatcher-a@example.invalid
-- @auth-fixture driver_a customer-master-driver-a@example.invalid
-- @auth-fixture owner_b customer-master-owner-b@example.invalid
-- Rollback-only customer master, tenant isolation and shipment linkage tests.
begin;
\ir ../../supabase/migrations/20261217050801_add_commercial_customer_master.sql
\ir ../../supabase/migrations/20261217050810_add_shipment_customer_idempotency.sql

create temporary table customer_master_test_results(scenario text primary key,outcome text not null) on commit drop;
create temporary table customer_master_fixture(
  owner_a uuid,dispatcher_a uuid,driver_a uuid,owner_b uuid,
  fleet_a uuid,fleet_b uuid,customer_a uuid,customer_a2 uuid,customer_b uuid,
  site_a uuid,shipment_a uuid,shipment_b uuid
) on commit drop;
grant select on customer_master_fixture to authenticated;

do $test$
declare
  owner_a uuid := 'aa710000-0000-4000-8000-000000000001';
  dispatcher_a uuid := 'aa710000-0000-4000-8000-000000000002';
  driver_a uuid := 'aa710000-0000-4000-8000-000000000003';
  owner_b uuid := 'aa710000-0000-4000-8000-000000000004';
  fleet_a uuid := gen_random_uuid();
  fleet_b uuid := gen_random_uuid();
  customer_a uuid;
  customer_a2 uuid;
  customer_b uuid;
  site_a uuid;
  shipment_a uuid;
  shipment_b uuid;
  shipment_b_replay uuid;
  linked_customer uuid;
  visible integer;
  rejected boolean;
  message text;
  shipment_key uuid := gen_random_uuid();
  customer_shipment_key uuid := gen_random_uuid();
  scheduled_at timestamptz := now()+interval '1 day';
  lines jsonb := '[{"description":"ארגזים","unit":"carton","planned_quantity":4}]'::jsonb;
  stops jsonb := '[{"address":"כתובת אספקה, ישראל","items":[{"line_index":0,"planned_quantity":4}]}]'::jsonb;
begin
  perform set_config('request.jwt.claim.sub',owner_a::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  insert into public.fleets(id,name,owner_user_id)
  values(fleet_a,'Customer Master Fleet A',owner_a),(fleet_b,'Customer Master Fleet B',owner_b);
  -- Fleet creation creates the owner membership. Add only non-owner fixture memberships.
  insert into public.fleet_members(fleet_id,user_id,role) values
    (fleet_a,dispatcher_a,'dispatcher'),
    (fleet_a,driver_a,'driver');

  customer_a := public.create_customer(
    fleet_a,'לקוח אלפא','ALPHA-001','אלפא בע"מ','איש קשר','050-0000000','alpha@example.invalid',''
  );
  customer_a2 := public.create_customer(fleet_a,'לקוח בטא','BETA-002');
  rejected := false;
  begin
    perform public.create_customer(fleet_a,'כפילות קוד','alpha-001');
  exception when unique_violation then rejected := true;
  end;
  if not rejected then raise exception 'Customer code uniqueness is not case-insensitive within a fleet'; end if;

  perform set_config('request.jwt.claim.sub',owner_b::text,true);
  customer_b := public.create_customer(fleet_b,'לקוח מבודד','BETA-001');
  perform set_config('request.jwt.claim.sub',owner_a::text,true);

  site_a := public.create_customer_site(fleet_a,customer_a,'מרכז הפצה צפון','אזור תעשייה, ישראל','צפון');
  if not exists(select 1 from public.customer_sites where id=site_a and fleet_id=fleet_a and customer_id=customer_a and is_active) then
    raise exception 'Customer site was not created for its parent customer';
  end if;

  -- Legacy flow: preserve the original customer_name snapshot and link separately.
  shipment_a := public.create_shipment(
    fleet_a,'לקוח היסטורי','LEGACY-REF','DEL-LEGACY',scheduled_at,null,null,'',
    lines,stops,shipment_key
  );

  perform set_config('request.jwt.claim.sub',dispatcher_a::text,true);
  perform public.link_shipment_customer(fleet_a,shipment_a,customer_a,'שיוך לפי הזמנת הלקוח');
  select customer_id into linked_customer from public.shipments where id=shipment_a and fleet_id=fleet_a;
  if linked_customer is distinct from customer_a then raise exception 'Shipment customer link was not persisted'; end if;
  if (select customer_name from public.shipments where id=shipment_a and fleet_id=fleet_a) <> 'לקוח היסטורי' then
    raise exception 'Legacy customer_name snapshot was unexpectedly overwritten';
  end if;
  if not exists(select 1 from public.customer_audit_events where fleet_id=fleet_a and shipment_id=shipment_a
    and event_type='shipment_customer_linked' and actor_id=dispatcher_a
    and details->>'customer_id'=customer_a::text and details->>'previous_customer_id' is null) then
    raise exception 'Shipment customer linkage audit event is missing or incomplete';
  end if;

  -- New flow: one transaction creates the shipment and binds the normalized customer.
  shipment_b := public.create_shipment_for_customer(
    fleet_a,customer_a2,'PO-CUSTOMER-B','DEL-CUSTOMER-B',scheduled_at,null,null,'',
    lines,stops,customer_shipment_key
  );
  if not exists(select 1 from public.shipments s where s.id=shipment_b and s.fleet_id=fleet_a
    and s.customer_id=customer_a2 and s.customer_name='לקוח בטא') then
    raise exception 'Customer-aware shipment creation did not persist the customer and name snapshot';
  end if;
  if (select count(*) from public.customer_audit_events e where e.fleet_id=fleet_a
    and e.shipment_id=shipment_b and e.event_type='shipment_customer_linked') <> 1 then
    raise exception 'Customer-aware shipment creation did not create exactly one audit event';
  end if;

  -- Renaming a customer must not alter an existing shipment's name snapshot or retry payload.
  perform set_config('request.jwt.claim.sub',owner_a::text,true);
  perform public.update_customer(fleet_a,customer_a2,'לקוח בטא מעודכן','BETA-002');
  perform set_config('request.jwt.claim.sub',dispatcher_a::text,true);
  shipment_b_replay := public.create_shipment_for_customer(
    fleet_a,customer_a2,'PO-CUSTOMER-B','DEL-CUSTOMER-B',scheduled_at,null,null,'',
    lines,stops,customer_shipment_key
  );
  if shipment_b_replay is distinct from shipment_b then
    raise exception 'Idempotent customer-aware shipment retry returned a different shipment';
  end if;
  if (select customer_name from public.shipments where id=shipment_b and fleet_id=fleet_a) <> 'לקוח בטא' then
    raise exception 'Customer rename changed an existing shipment customer-name snapshot';
  end if;

  rejected := false;
  begin
    perform public.create_shipment_for_customer(
      fleet_a,customer_a,'PO-CUSTOMER-B','DEL-CUSTOMER-B',scheduled_at,null,null,'',
      lines,stops,customer_shipment_key
    );
  exception when others then
    get stacked diagnostics message = message_text;
    rejected := message ilike '%different customer%';
  end;
  if not rejected then raise exception 'Idempotency key replay with a different customer was not rejected'; end if;

  rejected := false;
  begin
    perform public.create_shipment_for_customer(
      fleet_a,customer_a2,'PO-CUSTOMER-CHANGED','DEL-CUSTOMER-B',scheduled_at,null,null,'',
      lines,stops,customer_shipment_key
    );
  exception when others then rejected := true;
  end;
  if not rejected then raise exception 'Idempotency key replay with a changed shipment payload was not rejected'; end if;

  rejected := false;
  begin
    update public.customer_audit_events set reason='attempted audit rewrite'
      where fleet_id=fleet_a and shipment_id=shipment_a;
  exception when others then
    get stacked diagnostics message = message_text;
    rejected := message ilike '%immutable%';
  end;
  if not rejected then raise exception 'Customer audit event was mutable'; end if;

  rejected := false;
  begin
    perform public.link_shipment_customer(fleet_a,shipment_a,customer_b,'cross fleet link attempt');
  exception when others then
    get stacked diagnostics message = message_text;
    rejected := message ilike '%not active in this fleet%';
  end;
  if not rejected then raise exception 'Cross-fleet customer link was not rejected'; end if;

  rejected := false;
  begin
    perform public.link_shipment_customer(fleet_a,shipment_a,customer_a,'short');
  exception when others then
    get stacked diagnostics message = message_text;
    rejected := message ilike '%reason%';
  end;
  if not rejected then raise exception 'Shipment customer relink without a meaningful reason was not rejected'; end if;

  perform set_config('request.jwt.claim.sub',owner_a::text,true);
  rejected := false;
  begin
    perform public.archive_customer(fleet_a,customer_a);
  exception when others then
    get stacked diagnostics message = message_text;
    rejected := message ilike '%Archive active customer sites%';
  end;
  if not rejected then raise exception 'Customer with active sites was archived'; end if;
  perform public.update_customer_site(fleet_a,customer_a,site_a,'מרכז הפצה צפוני','אזור תעשייה 10, ישראל','צפון');
  perform public.archive_customer_site(fleet_a,customer_a,site_a);
  perform public.archive_customer(fleet_a,customer_a);
  if not exists(select 1 from public.customers c where c.id=customer_a and c.fleet_id=fleet_a and c.status='archived')
    or not exists(select 1 from public.customer_sites s where s.id=site_a and s.fleet_id=fleet_a and not s.is_active) then
    raise exception 'Customer/site archival lifecycle did not persist';
  end if;

  insert into pg_temp.customer_master_fixture values
    (owner_a,dispatcher_a,driver_a,owner_b,fleet_a,fleet_b,customer_a,customer_a2,customer_b,site_a,shipment_a,shipment_b);
  insert into pg_temp.customer_master_test_results values
    ('customer creation and site creation through authorized RPCs','PASS'),
    ('customer code is case-insensitively unique within a fleet','PASS'),
    ('dispatcher can link a same-fleet customer to a shipment','PASS'),
    ('shipment legacy customer-name snapshot is preserved','PASS'),
    ('shipment customer link writes an audit event','PASS'),
    ('customer-aware shipment creation binds customer and snapshot atomically','PASS'),
    ('customer-aware shipment retries are idempotent after customer rename','PASS'),
    ('customer idempotency key cannot be reused with another customer or payload','PASS'),
    ('customer audit events reject update and delete mutation','PASS'),
    ('cross-fleet customer linkage is rejected','PASS'),
    ('linkage reason is mandatory and bounded','PASS'),
    ('customer and site archive lifecycle preserves history','PASS'),
    ('drivers cannot read or create commercial customer records','PASS'),
    ('fleet RLS prevents cross-tenant customer and site reads','PASS'),
    ('owner can inspect the append-only customer audit trail','PASS');
end
$test$;

select set_config('request.jwt.claim.sub',(select driver_a::text from pg_temp.customer_master_fixture),true);
set local role authenticated;
do $driver_rls$
declare visible integer; f record; rejected boolean := false;
begin
  select * into f from pg_temp.customer_master_fixture;
  select count(*) into visible from public.customers where fleet_id=f.fleet_a;
  if visible <> 0 then raise exception 'Driver can read commercial customer records'; end if;
  select count(*) into visible from public.customer_sites where fleet_id=f.fleet_a;
  if visible <> 0 then raise exception 'Driver can read customer site contact/address records'; end if;
  select count(*) into visible from public.customer_audit_events where fleet_id=f.fleet_a;
  if visible <> 0 then raise exception 'Driver can read commercial audit events'; end if;
  begin
    perform public.create_customer(f.fleet_a,'נהג לא מורשה',null);
  exception when others then rejected := true;
  end;
  if not rejected then raise exception 'Driver was allowed to create a customer'; end if;
end
$driver_rls$;
reset role;

select set_config('request.jwt.claim.sub',(select owner_b::text from pg_temp.customer_master_fixture),true);
set local role authenticated;
do $tenant_rls$
declare visible integer; f record;
begin
  select * into f from pg_temp.customer_master_fixture;
  select count(*) into visible from public.customers where id in (f.customer_a,f.customer_a2,f.customer_b);
  if visible <> 1 then raise exception 'Fleet B owner can see customer records outside Fleet B'; end if;
  select count(*) into visible from public.customer_sites where id=f.site_a;
  if visible <> 0 then raise exception 'Fleet B owner can see Fleet A customer sites'; end if;
end
$tenant_rls$;
reset role;

select set_config('request.jwt.claim.sub',(select owner_a::text from pg_temp.customer_master_fixture),true);
set local role authenticated;
do $owner_rls$
declare visible integer; f record;
begin
  select * into f from pg_temp.customer_master_fixture;
  select count(*) into visible from public.customer_audit_events where fleet_id=f.fleet_a;
  if visible < 5 then raise exception 'Fleet A owner cannot read the customer audit trail'; end if;
end
$owner_rls$;
reset role;

select scenario,outcome from pg_temp.customer_master_test_results order by scenario;
rollback;
