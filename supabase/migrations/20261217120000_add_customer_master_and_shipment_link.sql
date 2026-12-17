begin;

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  display_name text not null check (length(btrim(display_name)) between 1 and 160),
  legal_name text check (legal_name is null or length(btrim(legal_name)) <= 200),
  business_number text check (business_number is null or length(btrim(business_number)) between 1 and 40),
  phone text check (phone is null or length(btrim(phone)) <= 40),
  email text check (email is null or length(btrim(email)) <= 254),
  status text not null default 'active' check (status in ('active','archived')),
  created_by uuid not null references auth.users(id) on delete restrict,
  updated_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customers_fleet_id_id_key unique (fleet_id,id)
);

create unique index customers_fleet_business_number_uidx
  on public.customers(fleet_id,business_number)
  where business_number is not null;
create index customers_fleet_status_name_idx
  on public.customers(fleet_id,status,display_name);

create table public.customer_sites (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  customer_id uuid not null,
  site_name text not null check (length(btrim(site_name)) between 1 and 160),
  address text not null check (length(btrim(address)) between 1 and 300),
  city text check (city is null or length(btrim(city)) <= 100),
  postal_code text check (postal_code is null or length(btrim(postal_code)) <= 20),
  contact_name text check (contact_name is null or length(btrim(contact_name)) <= 160),
  contact_phone text check (contact_phone is null or length(btrim(contact_phone)) <= 40),
  delivery_instructions text check (delivery_instructions is null or length(delivery_instructions) <= 1000),
  status text not null default 'active' check (status in ('active','archived')),
  created_by uuid not null references auth.users(id) on delete restrict,
  updated_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_sites_fleet_id_id_key unique (fleet_id,id),
  constraint customer_sites_fleet_customer_id_id_key unique (fleet_id,customer_id,id),
  constraint customer_sites_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict
);
create index customer_sites_fleet_customer_status_idx
  on public.customer_sites(fleet_id,customer_id,status,site_name);

create table public.customer_events (
  id bigint generated always as identity primary key,
  fleet_id uuid not null,
  customer_id uuid not null,
  site_id uuid,
  event_type text not null check (event_type in (
    'customer_created','customer_updated','customer_archived',
    'site_created','site_updated','site_archived'
  )),
  changed_fields text[] not null default '{}',
  actor_id uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint customer_events_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict,
  constraint customer_events_site_same_customer_fkey
    foreign key (fleet_id,customer_id,site_id)
    references public.customer_sites(fleet_id,customer_id,id) on delete restrict,
  constraint customer_events_target_check check (
    (event_type like 'customer_%' and site_id is null)
    or (event_type like 'site_%' and site_id is not null)
  )
);
create index customer_events_fleet_customer_created_idx
  on public.customer_events(fleet_id,customer_id,created_at desc);

alter table public.shipments
  add column customer_id uuid;
alter table public.shipments
  add constraint shipments_customer_same_fleet_fkey
  foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict;
create index shipments_fleet_customer_created_idx
  on public.shipments(fleet_id,customer_id,created_at desc)
  where customer_id is not null;

-- Binds the commercial customer identity to the existing shipment idempotency key.
-- This prevents a retry from silently changing the customer while preserving the
-- existing create_shipment payload hash and its durable idempotency contract.
create table public.shipment_customer_request_bindings (
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  idempotency_key uuid not null,
  customer_id uuid not null,
  customer_name_snapshot text not null check (length(btrim(customer_name_snapshot)) between 1 and 160),
  shipment_id uuid,
  actor_id uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  primary key (fleet_id,idempotency_key),
  constraint shipment_customer_binding_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict,
  constraint shipment_customer_binding_shipment_same_fleet_fkey
    foreign key (fleet_id,shipment_id) references public.shipments(fleet_id,id) on delete restrict
);

alter table public.customers enable row level security;
alter table public.customers force row level security;
alter table public.customer_sites enable row level security;
alter table public.customer_sites force row level security;
alter table public.customer_events enable row level security;
alter table public.customer_events force row level security;
alter table public.shipment_customer_request_bindings enable row level security;
alter table public.shipment_customer_request_bindings force row level security;

create policy customers_select_commercial_staff
  on public.customers for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));
create policy customer_sites_select_commercial_staff
  on public.customer_sites for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));
create policy customer_events_select_managers
  on public.customer_events for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));

revoke all on public.customers,public.customer_sites,public.customer_events,
  public.shipment_customer_request_bindings from public,anon,authenticated;
grant select on public.customers,public.customer_sites,public.customer_events to authenticated;

create or replace function public.create_customer(
  p_fleet_id uuid,
  p_display_name text,
  p_legal_name text default null,
  p_business_number text default null,
  p_phone text default null,
  p_email text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may create a customer';
  end if;
  if p_display_name is null or length(btrim(p_display_name)) not between 1 and 160 then
    raise exception 'Customer display name must contain 1 to 160 characters';
  end if;
  if length(coalesce(p_legal_name,'')) > 200 or length(coalesce(p_business_number,'')) > 40
     or length(coalesce(p_phone,'')) > 40 or length(coalesce(p_email,'')) > 254 then
    raise exception 'A customer field exceeds its permitted length';
  end if;

  insert into public.customers(
    fleet_id,display_name,legal_name,business_number,phone,email,created_by,updated_by
  ) values (
    p_fleet_id,btrim(p_display_name),nullif(btrim(coalesce(p_legal_name,'')),''),
    nullif(btrim(coalesce(p_business_number,'')),''),
    nullif(btrim(coalesce(p_phone,'')),''),
    nullif(btrim(coalesce(p_email,'')),''),
    v_actor,v_actor
  ) returning id into v_id;

  insert into public.customer_events(fleet_id,customer_id,event_type,changed_fields,actor_id)
  values(p_fleet_id,v_id,'customer_created',
    array['display_name','legal_name','business_number','phone','email'],v_actor);
  return v_id;
end;
$function$;

create or replace function public.update_customer(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_display_name text,
  p_legal_name text default null,
  p_business_number text default null,
  p_phone text default null,
  p_email text default null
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
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may update a customer';
  end if;
  if p_display_name is null or length(btrim(p_display_name)) not between 1 and 160 then
    raise exception 'Customer display name must contain 1 to 160 characters';
  end if;
  if length(coalesce(p_legal_name,'')) > 200 or length(coalesce(p_business_number,'')) > 40
     or length(coalesce(p_phone,'')) > 40 or length(coalesce(p_email,'')) > 254 then
    raise exception 'A customer field exceeds its permitted length';
  end if;

  update public.customers set
    display_name=btrim(p_display_name),
    legal_name=nullif(btrim(coalesce(p_legal_name,'')),''),
    business_number=nullif(btrim(coalesce(p_business_number,'')),''),
    phone=nullif(btrim(coalesce(p_phone,'')),''),
    email=nullif(btrim(coalesce(p_email,'')),''),
    updated_by=v_actor,updated_at=now()
  where fleet_id=p_fleet_id and id=p_customer_id and status='active';
  if not found then raise exception 'Active customer was not found in this fleet'; end if;

  insert into public.customer_events(fleet_id,customer_id,event_type,changed_fields,actor_id)
  values(p_fleet_id,p_customer_id,'customer_updated',
    array['display_name','legal_name','business_number','phone','email'],v_actor);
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
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may archive a customer';
  end if;
  if exists(select 1 from public.customer_sites s
    where s.fleet_id=p_fleet_id and s.customer_id=p_customer_id and s.status='active') then
    raise exception 'Archive active customer sites before archiving this customer';
  end if;
  update public.customers set status='archived',updated_by=v_actor,updated_at=now()
  where fleet_id=p_fleet_id and id=p_customer_id and status='active';
  if not found then raise exception 'Active customer was not found in this fleet'; end if;
  insert into public.customer_events(fleet_id,customer_id,event_type,changed_fields,actor_id)
  values(p_fleet_id,p_customer_id,'customer_archived',array['status'],v_actor);
end;
$function$;

create or replace function public.create_customer_site(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_site_name text,
  p_address text,
  p_city text default null,
  p_postal_code text default null,
  p_contact_name text default null,
  p_contact_phone text default null,
  p_delivery_instructions text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may create a customer site';
  end if;
  if p_site_name is null or length(btrim(p_site_name)) not between 1 and 160
     or p_address is null or length(btrim(p_address)) not between 1 and 300 then
    raise exception 'A site name and delivery address are required';
  end if;
  if length(coalesce(p_city,''))>100 or length(coalesce(p_postal_code,''))>20
     or length(coalesce(p_contact_name,''))>160 or length(coalesce(p_contact_phone,''))>40
     or length(coalesce(p_delivery_instructions,''))>1000 then
    raise exception 'A customer site field exceeds its permitted length';
  end if;
  if not exists(select 1 from public.customers c
    where c.fleet_id=p_fleet_id and c.id=p_customer_id and c.status='active') then
    raise exception 'Active customer was not found in this fleet';
  end if;

  insert into public.customer_sites(
    fleet_id,customer_id,site_name,address,city,postal_code,contact_name,contact_phone,
    delivery_instructions,created_by,updated_by
  ) values (
    p_fleet_id,p_customer_id,btrim(p_site_name),btrim(p_address),
    nullif(btrim(coalesce(p_city,'')),''),
    nullif(btrim(coalesce(p_postal_code,'')),''),
    nullif(btrim(coalesce(p_contact_name,'')),''),
    nullif(btrim(coalesce(p_contact_phone,'')),''),
    nullif(btrim(coalesce(p_delivery_instructions,'')),''),
    v_actor,v_actor
  ) returning id into v_id;

  insert into public.customer_events(fleet_id,customer_id,site_id,event_type,changed_fields,actor_id)
  values(p_fleet_id,p_customer_id,v_id,'site_created',
    array['site_name','address','city','postal_code','contact_name','contact_phone','delivery_instructions'],v_actor);
  return v_id;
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
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may update a customer site';
  end if;
  if p_site_name is null or length(btrim(p_site_name)) not between 1 and 160
     or p_address is null or length(btrim(p_address)) not between 1 and 300 then
    raise exception 'A site name and delivery address are required';
  end if;
  if length(coalesce(p_city,''))>100 or length(coalesce(p_postal_code,''))>20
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
    updated_by=v_actor,updated_at=now()
  where fleet_id=p_fleet_id and customer_id=p_customer_id and id=p_site_id and status='active';
  if not found then raise exception 'Active customer site was not found in this fleet'; end if;

  insert into public.customer_events(fleet_id,customer_id,site_id,event_type,changed_fields,actor_id)
  values(p_fleet_id,p_customer_id,p_site_id,'site_updated',
    array['site_name','address','city','postal_code','contact_name','contact_phone','delivery_instructions'],v_actor);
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
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may archive a customer site';
  end if;
  update public.customer_sites set status='archived',updated_by=v_actor,updated_at=now()
  where fleet_id=p_fleet_id and customer_id=p_customer_id and id=p_site_id and status='active';
  if not found then raise exception 'Active customer site was not found in this fleet'; end if;
  insert into public.customer_events(fleet_id,customer_id,site_id,event_type,changed_fields,actor_id)
  values(p_fleet_id,p_customer_id,p_site_id,'site_archived',array['status'],v_actor);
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
  v_shipment_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may create shipments';
  end if;
  if p_customer_id is null or p_idempotency_key is null then
    raise exception 'A customer and idempotency key are required';
  end if;

  insert into public.shipment_customer_request_bindings(
    fleet_id,idempotency_key,customer_id,customer_name_snapshot,actor_id
  )
  select p_fleet_id,p_idempotency_key,p_customer_id,c.display_name,v_actor
  from public.customers c
  where c.fleet_id=p_fleet_id and c.id=p_customer_id and c.status='active'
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

  update public.shipments set customer_id=p_customer_id
  where fleet_id=p_fleet_id and id=v_shipment_id
    and (customer_id is null or customer_id=p_customer_id);
  if not found then
    raise exception 'The idempotent shipment is already linked to a different customer';
  end if;

  update public.shipment_customer_request_bindings set shipment_id=v_shipment_id
  where fleet_id=p_fleet_id and idempotency_key=p_idempotency_key
    and actor_id=v_actor and customer_id=p_customer_id;

  return v_shipment_id;
end;
$function$;

revoke all on function public.create_customer(uuid,text,text,text,text,text) from public,anon;
revoke all on function public.update_customer(uuid,uuid,text,text,text,text,text) from public,anon;
revoke all on function public.archive_customer(uuid,uuid) from public,anon;
revoke all on function public.create_customer_site(uuid,uuid,text,text,text,text,text,text,text) from public,anon;
revoke all on function public.update_customer_site(uuid,uuid,uuid,text,text,text,text,text,text,text) from public,anon;
revoke all on function public.archive_customer_site(uuid,uuid,uuid) from public,anon;
revoke all on function public.create_shipment_for_customer(uuid,uuid,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid) from public,anon;

grant execute on function public.create_customer(uuid,text,text,text,text,text) to authenticated;
grant execute on function public.update_customer(uuid,uuid,text,text,text,text,text) to authenticated;
grant execute on function public.archive_customer(uuid,uuid) to authenticated;
grant execute on function public.create_customer_site(uuid,uuid,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.update_customer_site(uuid,uuid,uuid,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.archive_customer_site(uuid,uuid,uuid) to authenticated;
grant execute on function public.create_shipment_for_customer(uuid,uuid,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid) to authenticated;

comment on table public.customers is 'Tenant-scoped commercial customer master. Writes are controlled through audited RPCs.';
comment on table public.customer_sites is 'Tenant-scoped customer delivery sites. Shipment stop addresses remain immutable execution snapshots.';
comment on table public.customer_events is 'Append-only customer/site change events; payloads contain field names, not copied contact values.';
comment on table public.shipment_customer_request_bindings is 'Binds a customer identity to the existing shipment idempotency key and stable customer-name snapshot.';
comment on column public.shipments.customer_id is 'Optional normalized customer link. Existing customer_name remains the immutable operational display snapshot.';

commit;
