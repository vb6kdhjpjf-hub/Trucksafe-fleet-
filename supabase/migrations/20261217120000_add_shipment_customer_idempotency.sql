-- Extend the existing commercial customer master without duplicating its tables.
-- The 20261217100000 migration owns customers, customer_sites, customer_external_refs,
-- customer_audit_events and shipments.customer_id.
begin;

alter table public.customer_audit_events
  drop constraint if exists customer_audit_events_event_type_check;
alter table public.customer_audit_events
  add constraint customer_audit_events_event_type_check
  check (event_type in (
    'customer_created','customer_updated','customer_archived',
    'site_created','site_updated','site_archived','shipment_customer_linked'
  ));

create table public.shipment_customer_request_bindings (
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  idempotency_key uuid not null,
  customer_id uuid not null,
  customer_name_snapshot text not null check (length(btrim(customer_name_snapshot)) between 1 and 200),
  shipment_id uuid,
  actor_id uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  primary key (fleet_id,idempotency_key),
  constraint shipment_customer_binding_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict,
  constraint shipment_customer_binding_shipment_same_fleet_fkey
    foreign key (fleet_id,shipment_id) references public.shipments(fleet_id,id) on delete restrict
);

alter table public.shipment_customer_request_bindings enable row level security;
alter table public.shipment_customer_request_bindings force row level security;
revoke all on public.shipment_customer_request_bindings from public,anon,authenticated;

create or replace function public.update_customer(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_display_name text,
  p_customer_code text default null,
  p_legal_name text default null,
  p_contact_name text default null,
  p_phone text default null,
  p_email text default null,
  p_notes text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may update customers';
  end if;
  if p_display_name is null or length(btrim(p_display_name)) not between 1 and 200 then
    raise exception 'Customer display name is required and must be at most 200 characters';
  end if;
  if p_customer_code is not null and length(btrim(p_customer_code)) not between 1 and 80 then
    raise exception 'Customer code must be between 1 and 80 characters';
  end if;
  if length(coalesce(p_legal_name,''))>240 or length(coalesce(p_contact_name,''))>160
     or length(coalesce(p_phone,''))>40 or length(coalesce(p_email,''))>254
     or length(coalesce(p_notes,''))>2000 then
    raise exception 'A customer field exceeds its permitted length';
  end if;
  if p_email is not null and position('@' in p_email)<=1 then
    raise exception 'Customer email is invalid';
  end if;

  update public.customers set
    display_name=btrim(p_display_name),
    customer_code=nullif(btrim(coalesce(p_customer_code,'')),''),
    legal_name=nullif(btrim(coalesce(p_legal_name,'')),''),
    contact_name=nullif(btrim(coalesce(p_contact_name,'')),''),
    phone=nullif(btrim(coalesce(p_phone,'')),''),
    email=nullif(btrim(coalesce(p_email,'')),''),
    notes=nullif(btrim(coalesce(p_notes,'')),''),
    updated_at=now()
  where fleet_id=p_fleet_id and id=p_customer_id and status='active';
  if not found then raise exception 'Active customer was not found in this fleet'; end if;

  insert into public.customer_audit_events(fleet_id,customer_id,event_type,actor_id,details)
  values(p_fleet_id,p_customer_id,'customer_updated',v_actor,
    jsonb_build_object('changed_fields',jsonb_build_array(
      'display_name','customer_code','legal_name','contact_name','phone','email','notes'
    )));
end;
$function$;

create or replace function public.archive_customer(
  p_fleet_id uuid,
  p_customer_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may archive customers';
  end if;
  if exists(select 1 from public.customer_sites s
    where s.fleet_id=p_fleet_id and s.customer_id=p_customer_id and s.is_active) then
    raise exception 'Archive active customer sites before archiving this customer';
  end if;
  update public.customers set status='archived',updated_at=now()
  where fleet_id=p_fleet_id and id=p_customer_id and status='active';
  if not found then raise exception 'Active customer was not found in this fleet'; end if;
  insert into public.customer_audit_events(fleet_id,customer_id,event_type,actor_id,details)
  values(p_fleet_id,p_customer_id,'customer_archived',v_actor,jsonb_build_object('status','archived'));
end;
$function$;

create or replace function public.update_customer_site(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_site_id uuid,
  p_site_name text,
  p_address text,
  p_city text default null,
  p_postal_code text default null,
  p_contact_name text default null,
  p_contact_phone text default null,
  p_delivery_instructions text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may update customer sites';
  end if;
  if p_site_name is null or length(btrim(p_site_name)) not between 1 and 160
     or p_address is null or length(btrim(p_address)) not between 1 and 300 then
    raise exception 'A valid site name and delivery address are required';
  end if;
  if length(coalesce(p_city,''))>120 or length(coalesce(p_postal_code,''))>20
     or length(coalesce(p_contact_name,''))>160 or length(coalesce(p_contact_phone,''))>40
     or length(coalesce(p_delivery_instructions,''))>1000 then
    raise exception 'A customer site field exceeds its permitted length';
  end if;

  update public.customer_sites set
    site_name=btrim(p_site_name),address=btrim(p_address),
    city=nullif(btrim(coalesce(p_city,'')),''),
    postal_code=nullif(btrim(coalesce(p_postal_code,'')),''),
    contact_name=nullif(btrim(coalesce(p_contact_name,'')),''),
    contact_phone=nullif(btrim(coalesce(p_contact_phone,'')),''),
    delivery_instructions=nullif(btrim(coalesce(p_delivery_instructions,'')),''),
    updated_at=now()
  where fleet_id=p_fleet_id and customer_id=p_customer_id and id=p_site_id and is_active;
  if not found then raise exception 'Active customer site was not found in this fleet'; end if;

  insert into public.customer_audit_events(fleet_id,customer_id,event_type,actor_id,details)
  values(p_fleet_id,p_customer_id,'site_updated',v_actor,
    jsonb_build_object('site_id',p_site_id,'changed_fields',jsonb_build_array(
      'site_name','address','city','postal_code','contact_name','contact_phone','delivery_instructions'
    )));
end;
$function$;

create or replace function public.archive_customer_site(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_site_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may archive customer sites';
  end if;
  update public.customer_sites set is_active=false,updated_at=now()
  where fleet_id=p_fleet_id and customer_id=p_customer_id and id=p_site_id and is_active;
  if not found then raise exception 'Active customer site was not found in this fleet'; end if;
  insert into public.customer_audit_events(fleet_id,customer_id,event_type,actor_id,details)
  values(p_fleet_id,p_customer_id,'site_archived',v_actor,
    jsonb_build_object('site_id',p_site_id,'is_active',false));
end;
$function$;

create or replace function public.create_shipment_for_customer(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_customer_reference text,
  p_delivery_reference text,
  p_scheduled_at timestamptz,
  p_assigned_driver_id uuid,
  p_assigned_vehicle_id uuid,
  p_notes text,
  p_lines jsonb,
  p_stops jsonb,
  p_idempotency_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_customer_id uuid;
  v_customer_name text;
  v_existing_actor uuid;
  v_existing_shipment_id uuid;
  v_current_customer_id uuid;
  v_shipment_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may create shipments';
  end if;
  if p_customer_id is null or p_idempotency_key is null then
    raise exception 'A customer and idempotency key are required';
  end if;

  with eligible_customer as (
    select c.display_name
    from public.customers c
    where c.fleet_id=p_fleet_id and c.id=p_customer_id and c.status='active'
    for share
  )
  insert into public.shipment_customer_request_bindings(
    fleet_id,idempotency_key,customer_id,customer_name_snapshot,actor_id
  )
  select p_fleet_id,p_idempotency_key,p_customer_id,eligible_customer.display_name,v_actor
  from eligible_customer
  on conflict (fleet_id,idempotency_key) do nothing;

  select b.customer_id,b.customer_name_snapshot,b.actor_id,b.shipment_id
    into v_customer_id,v_customer_name,v_existing_actor,v_existing_shipment_id
  from public.shipment_customer_request_bindings b
  where b.fleet_id=p_fleet_id and b.idempotency_key=p_idempotency_key
  for update;

  if not found then raise exception 'Active customer was not found in this fleet'; end if;
  if v_existing_actor is distinct from v_actor then
    raise exception 'Idempotency key belongs to a different user';
  end if;
  if v_customer_id is distinct from p_customer_id then
    raise exception 'Idempotency key was already used with a different customer';
  end if;

  v_shipment_id := public.create_shipment(
    p_fleet_id,v_customer_name,p_customer_reference,p_delivery_reference,p_scheduled_at,
    p_assigned_driver_id,p_assigned_vehicle_id,p_notes,p_lines,p_stops,p_idempotency_key
  );

  if v_existing_shipment_id is not null and v_existing_shipment_id is distinct from v_shipment_id then
    raise exception 'Customer shipment idempotency binding does not match the original shipment';
  end if;

  select s.customer_id into v_current_customer_id
  from public.shipments s
  where s.fleet_id=p_fleet_id and s.id=v_shipment_id
  for update;
  if not found then raise exception 'Shipment was not found in this fleet'; end if;
  if v_current_customer_id is null then
    update public.shipments set customer_id=p_customer_id,updated_at=now()
    where fleet_id=p_fleet_id and id=v_shipment_id and customer_id is null;
    insert into public.customer_audit_events(
      fleet_id,customer_id,shipment_id,event_type,actor_id,reason,details
    ) values (
      p_fleet_id,p_customer_id,v_shipment_id,'shipment_customer_linked',v_actor,
      'Customer selected during shipment creation',
      jsonb_build_object('customer_id',p_customer_id,'customer_name_snapshot',v_customer_name,
        'source','create_shipment_for_customer')
    );
  elsif v_current_customer_id is distinct from p_customer_id then
    raise exception 'The idempotent shipment is already linked to a different customer';
  end if;

  update public.shipment_customer_request_bindings set shipment_id=v_shipment_id
  where fleet_id=p_fleet_id and idempotency_key=p_idempotency_key
    and actor_id=v_actor and customer_id=p_customer_id;

  return v_shipment_id;
end;
$function$;

revoke all on function public.update_customer(uuid,uuid,text,text,text,text,text,text,text) from public,anon;
revoke all on function public.archive_customer(uuid,uuid) from public,anon;
revoke all on function public.update_customer_site(uuid,uuid,uuid,text,text,text,text,text,text,text) from public,anon;
revoke all on function public.archive_customer_site(uuid,uuid,uuid) from public,anon;
revoke all on function public.create_shipment_for_customer(uuid,uuid,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid) from public,anon;

grant execute on function public.update_customer(uuid,uuid,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.archive_customer(uuid,uuid) to authenticated;
grant execute on function public.update_customer_site(uuid,uuid,uuid,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.archive_customer_site(uuid,uuid,uuid) to authenticated;
grant execute on function public.create_shipment_for_customer(uuid,uuid,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid) to authenticated;

comment on table public.shipment_customer_request_bindings is
  'Binds customer identity to the existing shipment idempotency key and stable customer-name snapshot. No browser table access.';

commit;
