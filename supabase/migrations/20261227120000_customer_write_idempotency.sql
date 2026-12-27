-- Durable idempotency for customer and customer-site creation.
-- A client retry after a lost response must return the original resource, not create another row.
begin;

create table if not exists private.customer_write_idempotency (
  fleet_id uuid not null references public.fleets(id) on delete cascade,
  request_type text not null check (request_type in ('customer','customer_site')),
  request_id uuid not null,
  actor_id uuid not null references auth.users(id) on delete restrict,
  payload_hash text not null,
  resource_id uuid,
  created_at timestamptz not null default now(),
  primary key (fleet_id,request_type,request_id)
);

revoke all on table private.customer_write_idempotency from public,anon,authenticated;

create or replace function public.create_customer_idempotent(
  p_fleet_id uuid,
  p_request_id uuid,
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
as $$
declare
  v_actor uuid := (select auth.uid());
  v_payload jsonb;
  v_hash text;
  v_existing private.customer_write_idempotency%rowtype;
  v_customer_id uuid;
begin
  if v_actor is null or p_request_id is null then
    raise exception 'Authentication and an idempotency key are required';
  end if;

  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to create customers in this fleet';
  end if;
  v_payload := jsonb_build_object(
    'display_name',btrim(coalesce(p_display_name,'')),
    'customer_code',nullif(btrim(coalesce(p_customer_code,'')),''),
    'legal_name',nullif(btrim(coalesce(p_legal_name,'')),''),
    'contact_name',nullif(btrim(coalesce(p_contact_name,'')),''),
    'phone',nullif(btrim(coalesce(p_phone,'')),''),
    'email',nullif(lower(btrim(coalesce(p_email,''))),''),
    'notes',nullif(btrim(coalesce(p_notes,'')),'')
  );
  v_hash := md5(v_payload::text);

  insert into private.customer_write_idempotency(fleet_id,request_type,request_id,actor_id,payload_hash)
  values(p_fleet_id,'customer',p_request_id,v_actor,v_hash)
  on conflict(fleet_id,request_type,request_id) do nothing;

  select * into v_existing
  from private.customer_write_idempotency
  where fleet_id=p_fleet_id and request_type='customer' and request_id=p_request_id
  for update;

  if v_existing.actor_id is distinct from v_actor or v_existing.payload_hash is distinct from v_hash then
    raise exception 'Idempotency key was reused with a different actor or payload';
  end if;
  if v_existing.resource_id is not null then
    return v_existing.resource_id;
  end if;

  v_customer_id := public.create_customer(
    p_fleet_id,p_display_name,p_customer_code,p_legal_name,p_contact_name,p_phone,p_email,p_notes
  );
  update private.customer_write_idempotency
  set resource_id=v_customer_id
  where fleet_id=p_fleet_id and request_type='customer' and request_id=p_request_id;
  return v_customer_id;
end;
$$;

create or replace function public.create_customer_site_idempotent(
  p_fleet_id uuid,
  p_request_id uuid,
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
as $$
declare
  v_actor uuid := (select auth.uid());
  v_payload jsonb;
  v_hash text;
  v_existing private.customer_write_idempotency%rowtype;
  v_site_id uuid;
begin
  if v_actor is null or p_request_id is null then
    raise exception 'Authentication and an idempotency key are required';
  end if;

  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to create customer sites in this fleet';
  end if;
  v_payload := jsonb_build_object(
    'customer_id',p_customer_id,
    'site_name',btrim(coalesce(p_site_name,'')),
    'address',btrim(coalesce(p_address,'')),
    'city',nullif(btrim(coalesce(p_city,'')),''),
    'postal_code',nullif(btrim(coalesce(p_postal_code,'')),''),
    'contact_name',nullif(btrim(coalesce(p_contact_name,'')),''),
    'contact_phone',nullif(btrim(coalesce(p_contact_phone,'')),''),
    'delivery_instructions',nullif(btrim(coalesce(p_delivery_instructions,'')),'')
  );
  v_hash := md5(v_payload::text);

  insert into private.customer_write_idempotency(fleet_id,request_type,request_id,actor_id,payload_hash)
  values(p_fleet_id,'customer_site',p_request_id,v_actor,v_hash)
  on conflict(fleet_id,request_type,request_id) do nothing;

  select * into v_existing
  from private.customer_write_idempotency
  where fleet_id=p_fleet_id and request_type='customer_site' and request_id=p_request_id
  for update;

  if v_existing.actor_id is distinct from v_actor or v_existing.payload_hash is distinct from v_hash then
    raise exception 'Idempotency key was reused with a different actor or payload';
  end if;
  if v_existing.resource_id is not null then
    return v_existing.resource_id;
  end if;

  v_site_id := public.create_customer_site(
    p_fleet_id,p_customer_id,p_site_name,p_address,p_city,p_postal_code,p_contact_name,p_contact_phone,p_delivery_instructions
  );
  update private.customer_write_idempotency
  set resource_id=v_site_id
  where fleet_id=p_fleet_id and request_type='customer_site' and request_id=p_request_id;
  return v_site_id;
end;
$$;

revoke all on function public.create_customer_idempotent(uuid,uuid,text,text,text,text,text,text,text) from public,anon;
revoke all on function public.create_customer_site_idempotent(uuid,uuid,uuid,text,text,text,text,text,text,text) from public,anon;
grant execute on function public.create_customer_idempotent(uuid,uuid,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.create_customer_site_idempotent(uuid,uuid,uuid,text,text,text,text,text,text,text) to authenticated;

-- Prevent direct callers from bypassing the durable request bindings.
-- The idempotent SECURITY DEFINER wrappers above call these as their owner.
revoke all on function public.create_customer(uuid,text,text,text,text,text,text,text) from public,anon,authenticated;
revoke all on function public.create_customer_site(uuid,uuid,text,text,text,text,text,text,text) from public,anon,authenticated;

commit;
