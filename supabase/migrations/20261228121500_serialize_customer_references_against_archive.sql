-- Serialize all active-customer references against customer archival.
-- Canonical lock order for customer-linked writes is customer first, then
-- shipment/idempotency resources. This matches create_shipment_for_customer.

CREATE OR REPLACE FUNCTION public.create_work_order(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_order_reference text,
  p_external_source text,
  p_external_order_id text,
  p_requested_window_start timestamptz,
  p_requested_window_end timestamptz,
  p_notes text,
  p_lines jsonb,
  p_idempotency_key uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_payload jsonb;
  v_existing record;
  v_order_id uuid;
  v_line jsonb;
  v_line_no integer:=0;
  v_quantity numeric;
  v_description text;
  v_unit text;
  v_item_code text;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to create work orders in this fleet';
  end if;
  if p_customer_id is null or p_idempotency_key is null then
    raise exception 'A customer and idempotency key are required';
  end if;
  if p_order_reference is not null and length(btrim(p_order_reference)) not between 1 and 120 then
    raise exception 'Order reference must be between 1 and 120 characters';
  end if;
  if (p_external_source is null) <> (p_external_order_id is null)
     or (p_external_source is not null and length(btrim(p_external_source)) not between 1 and 80)
     or (p_external_order_id is not null and length(btrim(p_external_order_id)) not between 1 and 200) then
    raise exception 'External source and external order ID must both be provided and valid';
  end if;
  if length(coalesce(p_notes,''))>2000 then raise exception 'Work-order notes exceed 2000 characters'; end if;
  if p_requested_window_start is not null and p_requested_window_end is not null
     and p_requested_window_end<p_requested_window_start then
    raise exception 'Requested delivery window end must not precede its start';
  end if;
  if p_lines is null or jsonb_typeof(p_lines)<>'array'
     or jsonb_array_length(p_lines)<1 or jsonb_array_length(p_lines)>200 then
    raise exception 'A work order must contain between 1 and 200 lines';
  end if;

  -- Hold the active customer row through the order transaction. If archival
  -- wins first, this SELECT rechecks status after waiting and rejects creation.
  perform 1 from public.customers c
  where c.fleet_id=p_fleet_id and c.id=p_customer_id and c.status='active'
  for share;
  if not found then raise exception 'Active customer was not found in this fleet'; end if;

  v_payload:=jsonb_build_object(
    'customer_id',p_customer_id,'order_reference',nullif(btrim(coalesce(p_order_reference,'')),''),
    'external_source',nullif(btrim(coalesce(p_external_source,'')),''),
    'external_order_id',nullif(btrim(coalesce(p_external_order_id,'')),''),
    'requested_window_start',p_requested_window_start,'requested_window_end',p_requested_window_end,
    'notes',nullif(btrim(coalesce(p_notes,'')),''),'lines',p_lines
  );
  insert into public.work_order_request_bindings(fleet_id,idempotency_key,customer_id,actor_id,request_payload)
  values(p_fleet_id,p_idempotency_key,p_customer_id,v_actor,v_payload)
  on conflict (fleet_id,idempotency_key) do nothing;

  select b.customer_id,b.actor_id,b.request_payload,b.work_order_id
    into v_existing
  from public.work_order_request_bindings b
  where b.fleet_id=p_fleet_id and b.idempotency_key=p_idempotency_key
  for update;
  if not found then raise exception 'Unable to reserve work-order idempotency key'; end if;
  if v_existing.actor_id is distinct from v_actor or v_existing.customer_id is distinct from p_customer_id then
    raise exception 'Idempotency key belongs to a different actor or customer';
  end if;
  if v_existing.request_payload is distinct from v_payload then
    raise exception 'Idempotency key was already used with a different work-order payload';
  end if;
  if v_existing.work_order_id is not null then return v_existing.work_order_id; end if;

  insert into public.work_orders(
    fleet_id,customer_id,order_reference,external_source,external_order_id,
    requested_window_start,requested_window_end,notes,created_by
  ) values (
    p_fleet_id,p_customer_id,nullif(btrim(coalesce(p_order_reference,'')),''),
    nullif(btrim(coalesce(p_external_source,'')),''),
    nullif(btrim(coalesce(p_external_order_id,'')),''),
    p_requested_window_start,p_requested_window_end,nullif(btrim(coalesce(p_notes,'')),''),v_actor
  ) returning id into v_order_id;

  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_line_no:=v_line_no+1;
    v_description:=btrim(coalesce(v_line->>'description',''));
    v_unit:=v_line->>'unit';
    v_item_code:=nullif(btrim(coalesce(v_line->>'item_code','')),'');
    begin v_quantity:=(v_line->>'ordered_quantity')::numeric;
    exception when others then raise exception 'Work-order line % has an invalid quantity',v_line_no; end;
    if length(v_description) not between 1 and 300
       or v_unit not in ('pallet','carton','package','piece','roll','bundle','container','kg','tonne')
       or v_quantity is null or v_quantity<=0 or v_quantity<>round(v_quantity,3)
       or (v_item_code is not null and length(v_item_code)>120) then
      raise exception 'Work-order line % has invalid description, unit, item code or quantity',v_line_no;
    end if;
    insert into public.work_order_lines(fleet_id,work_order_id,line_no,item_code,description,unit,ordered_quantity)
    values(p_fleet_id,v_order_id,v_line_no,v_item_code,v_description,v_unit,v_quantity);
  end loop;

  insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,details)
  values(p_fleet_id,v_order_id,'work_order_created',v_actor,
    jsonb_build_object('customer_id',p_customer_id,'line_count',v_line_no,'order_reference',p_order_reference));
  update public.work_order_request_bindings set work_order_id=v_order_id
  where fleet_id=p_fleet_id and idempotency_key=p_idempotency_key and actor_id=v_actor;
  return v_order_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_price_list(
  p_fleet_id uuid,
  p_name text,
  p_list_kind text,
  p_customer_id uuid DEFAULT NULL::uuid,
  p_currency text DEFAULT 'ILS'::text,
  p_is_default boolean DEFAULT false
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only fleet owners and fleet managers can manage price lists';
  end if;
  if p_name is null or length(btrim(p_name)) not between 1 and 160
     or p_list_kind not in ('base','customer')
     or p_currency !~ '^[A-Z]{3}$'
     or (p_list_kind='base' and p_customer_id is not null)
     or (p_list_kind='customer' and (p_customer_id is null or p_is_default)) then
    raise exception 'Price-list details are invalid';
  end if;
  if p_customer_id is not null then
    perform 1 from public.customers c
    where c.fleet_id=p_fleet_id and c.id=p_customer_id and c.status='active'
    for share;
    if not found then raise exception 'Customer is not active in this fleet'; end if;
  end if;
  insert into public.price_lists(fleet_id,name,list_kind,customer_id,currency,is_default,status,created_by)
  values(p_fleet_id,btrim(p_name),p_list_kind,p_customer_id,p_currency,p_is_default,'draft',v_actor)
  returning id into v_id;
  insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details)
  values(p_fleet_id,v_id,v_actor,'price_list_created',
    jsonb_build_object('name',btrim(p_name),'list_kind',p_list_kind,'customer_id',p_customer_id,'currency',p_currency));
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.link_shipment_customer(
  p_fleet_id uuid,
  p_shipment_id uuid,
  p_customer_id uuid,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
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

  -- Match create_shipment_for_customer's customer-before-shipment lock order.
  perform 1 from public.customers c
  where c.id=p_customer_id and c.fleet_id=p_fleet_id and c.status='active'
  for share;
  if not found then raise exception 'Customer is not active in this fleet'; end if;

  perform 1 from public.shipments s
  where s.id=p_shipment_id and s.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'Shipment was not found in this fleet'; end if;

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
