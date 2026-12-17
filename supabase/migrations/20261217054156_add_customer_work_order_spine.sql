-- Customer-scoped work-order spine. This phase records commitments and explicit shipment-line allocations only.
-- It deliberately does not calculate revenue, tax, cost, invoicing or profit.
begin;

create table public.work_orders (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  customer_id uuid not null,
  order_reference text,
  external_source text,
  external_order_id text,
  status text not null default 'draft' check (status in ('draft','confirmed','cancelled')),
  requested_window_start timestamptz,
  requested_window_end timestamptz,
  notes text,
  created_by uuid not null references auth.users(id) on delete restrict,
  confirmed_by uuid references auth.users(id) on delete restrict,
  confirmed_at timestamptz,
  cancelled_by uuid references auth.users(id) on delete restrict,
  cancelled_at timestamptz,
  cancellation_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint work_orders_fleet_id_id_key unique (fleet_id,id),
  constraint work_orders_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict,
  constraint work_orders_external_identity_pair_check
    check ((external_source is null) = (external_order_id is null)),
  constraint work_orders_requested_window_check
    check (requested_window_end is null or requested_window_start is null or requested_window_end >= requested_window_start),
  constraint work_orders_cancel_metadata_check
    check ((status = 'cancelled') = (cancelled_at is not null and cancelled_by is not null and cancellation_reason is not null)),
  constraint work_orders_confirm_metadata_check
    check (
      (status='draft' and confirmed_at is null and confirmed_by is null)
      or (status='confirmed' and confirmed_at is not null and confirmed_by is not null)
      or (status='cancelled' and ((confirmed_at is null and confirmed_by is null)
        or (confirmed_at is not null and confirmed_by is not null)))
    )
);

create unique index work_orders_customer_reference_ci_key
  on public.work_orders(fleet_id,customer_id,lower(order_reference))
  where order_reference is not null;
create unique index work_orders_external_identity_key
  on public.work_orders(fleet_id,external_source,external_order_id)
  where external_source is not null;
create index work_orders_fleet_customer_status_created_idx
  on public.work_orders(fleet_id,customer_id,status,created_at desc);

create table public.work_order_lines (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  work_order_id uuid not null,
  line_no integer not null check (line_no > 0),
  item_code text,
  description text not null check (length(btrim(description)) between 1 and 300),
  unit text not null check (unit in ('pallet','carton','package','piece','roll','bundle','container','kg','tonne')),
  ordered_quantity numeric(14,3) not null check (ordered_quantity > 0),
  created_at timestamptz not null default now(),
  constraint work_order_lines_fleet_id_id_key unique (fleet_id,id),
  constraint work_order_lines_fleet_order_id_key unique (fleet_id,work_order_id,id),
  constraint work_order_lines_order_line_no_key unique (work_order_id,line_no),
  constraint work_order_lines_order_same_fleet_fkey
    foreign key (fleet_id,work_order_id) references public.work_orders(fleet_id,id) on delete restrict,
  constraint work_order_lines_item_code_check
    check (item_code is null or length(btrim(item_code)) between 1 and 120)
);
create index work_order_lines_order_idx on public.work_order_lines(fleet_id,work_order_id,line_no);

create table public.work_order_line_allocations (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  work_order_id uuid not null,
  work_order_line_id uuid not null,
  shipment_id uuid not null,
  shipment_line_id uuid not null,
  allocated_quantity numeric(14,3) not null check (allocated_quantity > 0),
  status text not null default 'active' check (status in ('active','released')),
  review_reason text,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  released_by uuid references auth.users(id) on delete restrict,
  released_at timestamptz,
  release_reason text,
  constraint work_order_allocations_fleet_id_id_key unique (fleet_id,id),
  constraint work_order_allocations_line_same_fleet_fkey
    foreign key (fleet_id,work_order_id,work_order_line_id)
    references public.work_order_lines(fleet_id,work_order_id,id) on delete restrict,
  constraint work_order_allocations_shipment_line_same_fleet_fkey
    foreign key (fleet_id,shipment_id,shipment_line_id)
    references public.shipment_lines(fleet_id,shipment_id,id) on delete restrict,
  constraint work_order_allocations_release_metadata_check
    check ((status = 'released') = (released_at is not null and released_by is not null and release_reason is not null)),
  constraint work_order_allocations_review_reason_check
    check (review_reason is null or length(btrim(review_reason)) between 8 and 500)
);
create unique index work_order_allocations_active_pair_key
  on public.work_order_line_allocations(fleet_id,work_order_line_id,shipment_line_id)
  where status='active';
create index work_order_allocations_order_line_status_idx
  on public.work_order_line_allocations(fleet_id,work_order_line_id,status);
create index work_order_allocations_shipment_line_status_idx
  on public.work_order_line_allocations(fleet_id,shipment_line_id,status);

create table public.work_order_audit_events (
  id bigint generated always as identity primary key,
  fleet_id uuid not null,
  work_order_id uuid not null,
  event_type text not null check (event_type in (
    'work_order_created','work_order_confirmed','work_order_cancelled',
    'shipment_line_allocated','shipment_line_allocation_released'
  )),
  actor_id uuid not null references auth.users(id) on delete restrict,
  reason text check (reason is null or length(btrim(reason)) between 8 and 500),
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details)='object'),
  created_at timestamptz not null default now(),
  constraint work_order_audit_order_same_fleet_fkey
    foreign key (fleet_id,work_order_id) references public.work_orders(fleet_id,id) on delete restrict
);
create index work_order_audit_order_created_idx
  on public.work_order_audit_events(fleet_id,work_order_id,created_at desc);

create table public.work_order_request_bindings (
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  idempotency_key uuid not null,
  customer_id uuid not null,
  actor_id uuid not null references auth.users(id) on delete restrict,
  request_payload jsonb not null check (jsonb_typeof(request_payload)='object'),
  work_order_id uuid,
  created_at timestamptz not null default now(),
  primary key (fleet_id,idempotency_key),
  constraint work_order_request_customer_same_fleet_fkey
    foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict,
  constraint work_order_request_order_same_fleet_fkey
    foreign key (fleet_id,work_order_id) references public.work_orders(fleet_id,id) on delete restrict
);

create or replace function private.reject_work_order_audit_mutation()
returns trigger language plpgsql set search_path=''
as $function$
begin
  raise exception 'Work-order audit events are immutable';
end;
$function$;
revoke all on function private.reject_work_order_audit_mutation() from public,anon,authenticated;
create trigger work_order_audit_events_immutable
  before update or delete on public.work_order_audit_events
  for each row execute function private.reject_work_order_audit_mutation();

alter table public.work_orders enable row level security;
alter table public.work_orders force row level security;
alter table public.work_order_lines enable row level security;
alter table public.work_order_lines force row level security;
alter table public.work_order_line_allocations enable row level security;
alter table public.work_order_line_allocations force row level security;
alter table public.work_order_audit_events enable row level security;
alter table public.work_order_audit_events force row level security;
alter table public.work_order_request_bindings enable row level security;
alter table public.work_order_request_bindings force row level security;

create policy work_orders_select_commercial_roles on public.work_orders
  for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));
create policy work_order_lines_select_commercial_roles on public.work_order_lines
  for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));
create policy work_order_allocations_select_commercial_roles on public.work_order_line_allocations
  for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));
create policy work_order_audit_select_managers on public.work_order_audit_events
  for select to authenticated
  using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));

revoke all on public.work_orders,public.work_order_lines,public.work_order_line_allocations,
  public.work_order_audit_events,public.work_order_request_bindings from public,anon,authenticated;
grant select on public.work_orders,public.work_order_lines,public.work_order_line_allocations to authenticated;
grant select on public.work_order_audit_events to authenticated;

create or replace function public.create_work_order(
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
returns uuid
language plpgsql security definer set search_path=''
as $function$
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
  if not exists(select 1 from public.customers c
    where c.fleet_id=p_fleet_id and c.id=p_customer_id and c.status='active') then
    raise exception 'Active customer was not found in this fleet';
  end if;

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

create or replace function public.confirm_work_order(p_fleet_id uuid,p_work_order_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_order public.work_orders%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to confirm work orders in this fleet';
  end if;
  select * into v_order from public.work_orders
  where fleet_id=p_fleet_id and id=p_work_order_id for update;
  if not found or v_order.status<>'draft' then raise exception 'Draft work order was not found'; end if;
  if not exists(select 1 from public.work_order_lines l
    where l.fleet_id=p_fleet_id and l.work_order_id=p_work_order_id) then
    raise exception 'A work order must contain at least one line before confirmation';
  end if;
  update public.work_orders set status='confirmed',confirmed_by=v_actor,confirmed_at=now(),updated_at=now()
  where fleet_id=p_fleet_id and id=p_work_order_id;
  insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id)
  values(p_fleet_id,p_work_order_id,'work_order_confirmed',v_actor);
end;
$function$;

create or replace function public.cancel_work_order(
  p_fleet_id uuid,p_work_order_id uuid,p_reason text
)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_order public.work_orders%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
    raise exception 'Only an owner or fleet manager may cancel a work order';
  end if;
  if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then
    raise exception 'A cancellation reason between 8 and 500 characters is required';
  end if;
  select * into v_order from public.work_orders
  where fleet_id=p_fleet_id and id=p_work_order_id for update;
  if not found or v_order.status not in ('draft','confirmed') then
    raise exception 'Work order cannot be cancelled in its current state';
  end if;
  if exists(select 1 from public.work_order_line_allocations a
    where a.fleet_id=p_fleet_id and a.work_order_id=p_work_order_id and a.status='active') then
    raise exception 'Release active shipment allocations before cancelling the work order';
  end if;
  update public.work_orders set status='cancelled',cancelled_by=v_actor,cancelled_at=now(),
    cancellation_reason=btrim(p_reason),updated_at=now()
  where fleet_id=p_fleet_id and id=p_work_order_id;
  insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,reason)
  values(p_fleet_id,p_work_order_id,'work_order_cancelled',v_actor,btrim(p_reason));
end;
$function$;

create or replace function public.allocate_work_order_line_to_shipment_line(
  p_fleet_id uuid,
  p_work_order_id uuid,
  p_work_order_line_id uuid,
  p_shipment_id uuid,
  p_shipment_line_id uuid,
  p_allocated_quantity numeric,
  p_review_reason text default null
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare
  v_actor uuid:=auth.uid();
  v_order public.work_orders%rowtype;
  v_order_line public.work_order_lines%rowtype;
  v_shipment public.shipments%rowtype;
  v_shipment_line public.shipment_lines%rowtype;
  v_order_allocated numeric(14,3);
  v_shipment_allocated numeric(14,3);
  v_allocation_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to allocate work orders in this fleet';
  end if;
  if p_allocated_quantity is null or p_allocated_quantity<=0 or p_allocated_quantity<>round(p_allocated_quantity,3) then
    raise exception 'Allocation quantity must be positive with at most three decimal places';
  end if;
  if p_review_reason is not null and length(btrim(p_review_reason)) not between 8 and 500 then
    raise exception 'Review reason must be between 8 and 500 characters';
  end if;

  -- Lock the commercial commitment first, then the shipment and line. This serializes
  -- competing allocations on either side and prevents over-allocation under concurrency.
  select * into v_order from public.work_orders
  where fleet_id=p_fleet_id and id=p_work_order_id for update;
  if not found or v_order.status<>'confirmed' then raise exception 'Only a confirmed work order can be allocated'; end if;
  select * into v_order_line from public.work_order_lines
  where fleet_id=p_fleet_id and work_order_id=p_work_order_id and id=p_work_order_line_id for update;
  if not found then raise exception 'Work-order line was not found in this order'; end if;
  select s.* into v_shipment from public.shipments s
  where s.fleet_id=p_fleet_id and s.id=p_shipment_id for update;
  if not found or v_shipment.customer_id is null or v_shipment.customer_id is distinct from v_order.customer_id then
    raise exception 'Shipment must belong to the same customer and fleet as the work order';
  end if;
  if v_shipment.status not in ('planned','assigned') then
    raise exception 'Shipment must be planned or assigned before work-order allocation';
  end if;
  if exists(select 1 from public.daily_work_stop_shipment_stops a
    join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id
    where a.fleet_id=p_fleet_id and ss.shipment_id=p_shipment_id) then
    raise exception 'Shipment already belongs to a distribution run; allocate before route assignment';
  end if;
  select sl.* into v_shipment_line from public.shipment_lines sl
  where sl.fleet_id=p_fleet_id and sl.shipment_id=p_shipment_id and sl.id=p_shipment_line_id for update;
  if not found then raise exception 'Shipment line was not found in this shipment'; end if;
  if v_order_line.unit is distinct from v_shipment_line.unit then
    raise exception 'Work-order and shipment line units must match exactly';
  end if;
  if v_order_line.item_code is not null and v_shipment_line.item_code is not null
     and upper(btrim(v_order_line.item_code)) is distinct from upper(btrim(v_shipment_line.item_code)) then
    raise exception 'Work-order and shipment item codes do not match';
  end if;
  if (v_order_line.item_code is null or v_shipment_line.item_code is null)
     and length(btrim(coalesce(p_review_reason,'')))<8 then
    raise exception 'Description-only matching requires a human review reason';
  end if;

  select coalesce(sum(a.allocated_quantity),0) into v_order_allocated
  from public.work_order_line_allocations a
  where a.fleet_id=p_fleet_id and a.work_order_line_id=p_work_order_line_id and a.status='active';
  select coalesce(sum(a.allocated_quantity),0) into v_shipment_allocated
  from public.work_order_line_allocations a
  where a.fleet_id=p_fleet_id and a.shipment_line_id=p_shipment_line_id and a.status='active';
  if v_order_allocated+p_allocated_quantity>v_order_line.ordered_quantity then
    raise exception 'Allocation exceeds the remaining work-order line quantity';
  end if;
  if v_shipment_allocated+p_allocated_quantity>v_shipment_line.planned_quantity then
    raise exception 'Allocation exceeds the remaining shipment line quantity';
  end if;

  insert into public.work_order_line_allocations(
    fleet_id,work_order_id,work_order_line_id,shipment_id,shipment_line_id,
    allocated_quantity,review_reason,created_by
  ) values (
    p_fleet_id,p_work_order_id,p_work_order_line_id,p_shipment_id,p_shipment_line_id,
    p_allocated_quantity,nullif(btrim(coalesce(p_review_reason,'')),''),v_actor
  ) returning id into v_allocation_id;
  insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,details)
  values(p_fleet_id,p_work_order_id,'shipment_line_allocated',v_actor,
    jsonb_build_object('allocation_id',v_allocation_id,'work_order_line_id',p_work_order_line_id,
      'shipment_id',p_shipment_id,'shipment_line_id',p_shipment_line_id,
      'quantity',p_allocated_quantity,'review_reason',nullif(btrim(coalesce(p_review_reason,'')),'')));
  return v_allocation_id;
end;
$function$;

create or replace function public.release_work_order_line_allocation(
  p_fleet_id uuid,p_allocation_id uuid,p_reason text
)
returns void language plpgsql security definer set search_path=''
as $function$
declare
  v_actor uuid:=auth.uid();
  v_work_order_id uuid;
  v_allocation public.work_order_line_allocations%rowtype;
  v_order public.work_orders%rowtype;
  v_shipment public.shipments%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Not authorized to release work-order allocations in this fleet';
  end if;
  if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then
    raise exception 'A release reason between 8 and 500 characters is required';
  end if;

  -- Keep the same lock order as allocation: work order, then allocation/lines,
  -- then shipment. This avoids a release-vs-allocation deadlock on the same pair.
  select a.work_order_id into v_work_order_id
  from public.work_order_line_allocations a
  where a.fleet_id=p_fleet_id and a.id=p_allocation_id;
  if not found then raise exception 'Active allocation was not found'; end if;
  select * into v_order from public.work_orders
  where fleet_id=p_fleet_id and id=v_work_order_id for update;
  if not found or v_order.status='cancelled' then raise exception 'Work order is not available for allocation changes'; end if;
  select * into v_allocation from public.work_order_line_allocations
  where fleet_id=p_fleet_id and id=p_allocation_id for update;
  if not found or v_allocation.status<>'active' or v_allocation.work_order_id is distinct from v_work_order_id then
    raise exception 'Active allocation was not found';
  end if;
  select * into v_shipment from public.shipments
  where fleet_id=p_fleet_id and id=v_allocation.shipment_id for update;
  if not found or v_shipment.status not in ('planned','assigned') then
    raise exception 'Allocation can only be released before shipment execution starts';
  end if;
  if exists(select 1 from public.daily_work_stop_shipment_stops a
    join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id
    where a.fleet_id=p_fleet_id and ss.shipment_id=v_allocation.shipment_id) then
    raise exception 'Release the shipment from its distribution run before changing allocation';
  end if;
  update public.work_order_line_allocations set status='released',released_by=v_actor,
    released_at=now(),release_reason=btrim(p_reason)
  where fleet_id=p_fleet_id and id=p_allocation_id and status='active';
  insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,reason,details)
  values(p_fleet_id,v_allocation.work_order_id,'shipment_line_allocation_released',v_actor,btrim(p_reason),
    jsonb_build_object('allocation_id',p_allocation_id,'quantity',v_allocation.allocated_quantity,
      'shipment_id',v_allocation.shipment_id,'shipment_line_id',v_allocation.shipment_line_id));
end;
$function$;

revoke all on function public.create_work_order(uuid,uuid,text,text,text,timestamptz,timestamptz,text,jsonb,uuid) from public,anon;
revoke all on function public.confirm_work_order(uuid,uuid) from public,anon;
revoke all on function public.cancel_work_order(uuid,uuid,text) from public,anon;
revoke all on function public.allocate_work_order_line_to_shipment_line(uuid,uuid,uuid,uuid,uuid,numeric,text) from public,anon;
revoke all on function public.release_work_order_line_allocation(uuid,uuid,text) from public,anon;
grant execute on function public.create_work_order(uuid,uuid,text,text,text,timestamptz,timestamptz,text,jsonb,uuid) to authenticated;
grant execute on function public.confirm_work_order(uuid,uuid) to authenticated;
grant execute on function public.cancel_work_order(uuid,uuid,text) to authenticated;
grant execute on function public.allocate_work_order_line_to_shipment_line(uuid,uuid,uuid,uuid,uuid,numeric,text) to authenticated;
grant execute on function public.release_work_order_line_allocation(uuid,uuid,text) to authenticated;

comment on table public.work_orders is
  'Customer-specific accepted work commitments. No pricing, VAT, revenue or profit is inferred in this phase.';
comment on table public.work_order_lines is
  'Ordered service/cargo quantities with explicit units; quantity precision is numeric(14,3).';
comment on table public.work_order_line_allocations is
  'Explicit quantity allocations between a work-order line and a same-customer shipment line. Active allocations are bounded on both sides.';
comment on table public.work_order_audit_events is
  'Append-only work-order lifecycle and shipment-allocation audit ledger.';
comment on table public.work_order_request_bindings is
  'Private idempotency binding for work-order creation. No client read or write access.';

commit;
