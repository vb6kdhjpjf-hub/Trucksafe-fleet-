-- TruckSafe commercial customer master.
-- Additive, tenant-scoped foundation. Apply only through the reviewed migration pipeline.
begin;

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  customer_code text,
  display_name text not null check (length(btrim(display_name)) between 1 and 200),
  legal_name text check (legal_name is null or length(btrim(legal_name)) <= 240),
  contact_name text check (contact_name is null or length(btrim(contact_name)) <= 160),
  phone text check (phone is null or length(btrim(phone)) <= 40),
  email text check (email is null or (length(btrim(email)) <= 254 and position('@' in email) > 1)),
  notes text check (notes is null or length(notes) <= 2000),
  status text not null default 'active' check (status in ('active','archived')),
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customers_fleet_id_id_key unique (fleet_id,id)
);

create index customers_fleet_status_name_idx
  on public.customers(fleet_id,status,display_name);
create unique index customers_fleet_code_ci_key
  on public.customers(fleet_id,lower(customer_code)) where customer_code is not null;

create table public.customer_sites (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  customer_id uuid not null,
  site_name text not null check (length(btrim(site_name)) between 1 and 160),
  address text not null check (length(btrim(address)) between 1 and 300),
  city text check (city is null or length(btrim(city)) <= 120),
  postal_code text check (postal_code is null or length(btrim(postal_code)) <= 20),
  contact_name text check (contact_name is null or length(btrim(contact_name)) <= 160),
  contact_phone text check (contact_phone is null or length(btrim(contact_phone)) <= 40),
  delivery_instructions text check (delivery_instructions is null or length(delivery_instructions) <= 1000),
  is_active boolean not null default true,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_sites_fleet_id_id_key unique (fleet_id,id),
  constraint customer_sites_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict
);

create index customer_sites_customer_active_idx
  on public.customer_sites(fleet_id,customer_id,is_active,site_name);

create table public.customer_external_refs (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  customer_id uuid not null,
  source_system text not null check (length(btrim(source_system)) between 1 and 80),
  external_customer_id text not null check (length(btrim(external_customer_id)) between 1 and 200),
  created_at timestamptz not null default now(),
  constraint customer_external_refs_fleet_id_id_key unique (fleet_id,id),
  constraint customer_external_refs_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict,
  constraint customer_external_refs_source_key unique (fleet_id,source_system,external_customer_id)
);

create index customer_external_refs_customer_idx
  on public.customer_external_refs(fleet_id,customer_id);

create table public.customer_audit_events (
  id bigint generated always as identity primary key,
  fleet_id uuid not null,
  customer_id uuid not null,
  shipment_id uuid,
  event_type text not null check (event_type in ('customer_created','site_created','shipment_customer_linked')),
  actor_id uuid not null references auth.users(id) on delete restrict,
  reason text check (reason is null or length(btrim(reason)) between 8 and 500),
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now(),
  constraint customer_audit_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict,
  constraint customer_audit_shipment_same_fleet_fkey
    foreign key (fleet_id,shipment_id) references public.shipments(fleet_id,id) on delete restrict
);

create index customer_audit_customer_created_idx
  on public.customer_audit_events(fleet_id,customer_id,created_at desc);
create index customer_audit_shipment_created_idx
  on public.customer_audit_events(fleet_id,shipment_id,created_at desc)
  where shipment_id is not null;

create or replace function private.reject_customer_audit_mutation()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  raise exception 'Customer audit events are immutable';
end;
$function$;

revoke all on function private.reject_customer_audit_mutation() from public,anon,authenticated;
create trigger customer_audit_events_immutable
  before update or delete on public.customer_audit_events
  for each row execute function private.reject_customer_audit_mutation();

alter table public.shipments
  add column customer_id uuid,
  add constraint shipments_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict;

create index shipments_fleet_customer_scheduled_idx
  on public.shipments(fleet_id,customer_id,scheduled_at desc)
  where customer_id is not null;

alter table public.customers enable row level security;
alter table public.customers force row level security;
alter table public.customer_sites enable row level security;
alter table public.customer_sites force row level security;
alter table public.customer_external_refs enable row level security;
alter table public.customer_external_refs force row level security;
alter table public.customer_audit_events enable row level security;
alter table public.customer_audit_events force row level security;

create policy customers_select_commercial_roles on public.customers
  for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));

create policy customer_sites_select_commercial_roles on public.customer_sites
  for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));

create policy customer_external_refs_select_commercial_roles on public.customer_external_refs
  for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));

create policy customer_audit_select_commercial_roles on public.customer_audit_events
  for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));

revoke all on public.customers,public.customer_sites,public.customer_external_refs,public.customer_audit_events from public,anon,authenticated;
grant select on public.customers,public.customer_sites to authenticated;
grant select on public.customer_external_refs,public.customer_audit_events to authenticated;

create or replace function public.create_customer(
  p_fleet_id uuid,
  p_display_name text,
  p_customer_code text default null,
  p_legal_name text default null,
  p_contact_name text default null,
  p_phone text default null,
  p_email text default null,
  p_notes text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_customer_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to create customers in this fleet';
  end if;
  if p_display_name is null or length(btrim(p_display_name)) not between 1 and 200 then
    raise exception 'Customer display name is required and must be at most 200 characters';
  end if;
  if p_customer_code is not null and length(btrim(p_customer_code)) not between 1 and 80 then
    raise exception 'Customer code must be between 1 and 80 characters';
  end if;
  if p_email is not null and (length(btrim(p_email)) > 254 or position('@' in p_email) <= 1) then
    raise exception 'Customer email is invalid';
  end if;
  insert into public.customers(
    fleet_id,customer_code,display_name,legal_name,contact_name,phone,email,notes,created_by
  ) values (
    p_fleet_id,nullif(btrim(coalesce(p_customer_code,'')),''),
    btrim(p_display_name),nullif(btrim(coalesce(p_legal_name,'')),''),
    nullif(btrim(coalesce(p_contact_name,'')),''),
    nullif(btrim(coalesce(p_phone,'')),''),
    nullif(btrim(coalesce(p_email,'')),''),
    nullif(btrim(coalesce(p_notes,'')),''),v_actor
  ) returning id into v_customer_id;

  insert into public.customer_audit_events(fleet_id,customer_id,event_type,actor_id)
  values(p_fleet_id,v_customer_id,'customer_created',v_actor);
  return v_customer_id;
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
  v_site_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to create customer sites in this fleet';
  end if;
  if p_site_name is null or length(btrim(p_site_name)) not between 1 and 160
     or p_address is null or length(btrim(p_address)) not between 1 and 300 then
    raise exception 'A valid site name and delivery address are required';
  end if;
  if not exists(select 1 from public.customers c where c.id=p_customer_id and c.fleet_id=p_fleet_id and c.status='active') then
    raise exception 'Customer is not active in this fleet';
  end if;
  insert into public.customer_sites(
    fleet_id,customer_id,site_name,address,city,postal_code,contact_name,contact_phone,delivery_instructions,created_by
  ) values (
    p_fleet_id,p_customer_id,btrim(p_site_name),btrim(p_address),
    nullif(btrim(coalesce(p_city,'')),''),
    nullif(btrim(coalesce(p_postal_code,'')),''),
    nullif(btrim(coalesce(p_contact_name,'')),''),
    nullif(btrim(coalesce(p_contact_phone,'')),''),
    nullif(btrim(coalesce(p_delivery_instructions,'')),''),v_actor
  ) returning id into v_site_id;

  insert into public.customer_audit_events(fleet_id,customer_id,event_type,actor_id,details)
  values(p_fleet_id,p_customer_id,'site_created',v_actor,jsonb_build_object('site_id',v_site_id));
  return v_site_id;
end;
$function$;

create or replace function public.link_shipment_customer(
  p_fleet_id uuid,
  p_shipment_id uuid,
  p_customer_id uuid,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_previous_customer_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to link a customer to shipments in this fleet';
  end if;
  if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then
    raise exception 'A reason between 8 and 500 characters is required';
  end if;
  perform 1 from public.shipments s
    where s.id=p_shipment_id and s.fleet_id=p_fleet_id
    for update;
  if not found then raise exception 'Shipment was not found in this fleet'; end if;
  if not exists(select 1 from public.customers c where c.id=p_customer_id and c.fleet_id=p_fleet_id and c.status='active') then
    raise exception 'Customer is not active in this fleet';
  end if;
  select s.customer_id into v_previous_customer_id
    from public.shipments s where s.id=p_shipment_id and s.fleet_id=p_fleet_id;
  if v_previous_customer_id is not distinct from p_customer_id then
    raise exception 'Shipment is already linked to this customer';
  end if;
  update public.shipments set customer_id=p_customer_id,updated_at=now()
    where id=p_shipment_id and fleet_id=p_fleet_id;
  insert into public.customer_audit_events(
    fleet_id,customer_id,shipment_id,event_type,actor_id,reason,details
  ) values (
    p_fleet_id,p_customer_id,p_shipment_id,'shipment_customer_linked',v_actor,p_reason,
    jsonb_build_object('previous_customer_id',v_previous_customer_id,'customer_id',p_customer_id)
  );
  return p_shipment_id;
end;
$function$;

revoke all on function public.create_customer(uuid,text,text,text,text,text,text,text) from public,anon;
revoke all on function public.create_customer_site(uuid,uuid,text,text,text,text,text,text,text) from public,anon;
revoke all on function public.link_shipment_customer(uuid,uuid,uuid,text) from public,anon;
grant execute on function public.create_customer(uuid,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.create_customer_site(uuid,uuid,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.link_shipment_customer(uuid,uuid,uuid,text) to authenticated;

comment on table public.customers is
  'Fleet-scoped customer master. Writes are available only through audited security-definer RPCs.';
comment on table public.customer_sites is
  'Fleet-scoped delivery sites. Address remains snapshotted on shipment stops for historical proof.';
comment on table public.customer_external_refs is
  'Fleet-scoped ERP/TMS customer identifiers. No browser write grant; managed by reviewed integration paths.';
comment on table public.customer_audit_events is
  'Append-only customer and shipment-customer-link audit ledger. No direct client write grant.';

commit;
