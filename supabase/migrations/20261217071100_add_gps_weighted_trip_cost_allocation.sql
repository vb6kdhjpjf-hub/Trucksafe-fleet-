-- Shipment weight snapshots and audited GPS-based trip expense allocation.
begin;

alter table public.shipment_lines
  add column if not exists unit_weight_kg numeric(14,3);
alter table public.shipment_lines
  add constraint shipment_lines_unit_weight_kg_check
  check (unit_weight_kg is null or (unit_weight_kg > 0 and unit_weight_kg <= 100000 and unit_weight_kg = round(unit_weight_kg,3)));
alter table public.shipment_stop_lines
  add column if not exists planned_weight_kg numeric(14,3);
alter table public.shipment_stop_lines
  add constraint shipment_stop_lines_planned_weight_kg_check
  check (planned_weight_kg is null or (planned_weight_kg > 0 and planned_weight_kg <= 100000000 and planned_weight_kg = round(planned_weight_kg,3)));

create table public.trip_cost_entries (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete cascade,
  trip_id uuid not null,
  vehicle_id uuid not null,
  category text not null check (category in ('fuel','toll','parking','maintenance','driver','other')),
  amount numeric(14,2) not null check (amount > 0 and amount <= 100000000),
  currency char(3) not null default 'ILS' check (currency = 'ILS'),
  description text not null check (length(btrim(description)) between 3 and 500),
  allocation_status text not null default 'unallocated' check (allocation_status in ('unallocated','allocated')),
  allocated_at timestamptz,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique (fleet_id,id),
  foreign key (fleet_id,trip_id) references public.trips(fleet_id,id) on delete restrict,
  foreign key (fleet_id,vehicle_id) references public.vehicles(fleet_id,id) on delete restrict,
  check ((allocation_status='unallocated' and allocated_at is null) or (allocation_status='allocated' and allocated_at is not null))
);

create table public.trip_cost_allocations (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  cost_entry_id uuid not null,
  trip_id uuid not null,
  customer_id uuid not null,
  amount numeric(14,2) not null check (amount > 0),
  allocated_distance_km numeric(14,3) not null check (allocated_distance_km > 0),
  allocation_method text not null default 'gps_distance_weighted_by_remaining_cargo_kg'
    check (allocation_method='gps_distance_weighted_by_remaining_cargo_kg'),
  details jsonb not null default '{}'::jsonb,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique (fleet_id,cost_entry_id,customer_id),
  foreign key (fleet_id,cost_entry_id) references public.trip_cost_entries(fleet_id,id) on delete restrict,
  foreign key (fleet_id,trip_id) references public.trips(fleet_id,id) on delete restrict,
  foreign key (fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict
);

create table public.trip_cost_audit_events (
  id bigint generated always as identity primary key,
  fleet_id uuid not null,
  cost_entry_id uuid not null,
  event_type text not null check (event_type in ('cost_recorded','cost_allocated')),
  actor_id uuid not null references auth.users(id) on delete restrict,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  foreign key (fleet_id,cost_entry_id) references public.trip_cost_entries(fleet_id,id) on delete restrict
);

create index trip_cost_entries_fleet_trip_idx on public.trip_cost_entries(fleet_id,trip_id,created_at desc);
create index trip_cost_allocations_fleet_customer_idx on public.trip_cost_allocations(fleet_id,customer_id,created_at desc);
create index shipment_stop_lines_fleet_weight_idx on public.shipment_stop_lines(fleet_id,shipment_id,stop_id);

alter table public.trip_cost_entries enable row level security;
alter table public.trip_cost_entries force row level security;
alter table public.trip_cost_allocations enable row level security;
alter table public.trip_cost_allocations force row level security;
alter table public.trip_cost_audit_events enable row level security;
alter table public.trip_cost_audit_events force row level security;

create policy trip_cost_entries_select_finance_managers on public.trip_cost_entries
for select to authenticated using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));
create policy trip_cost_allocations_select_finance_managers on public.trip_cost_allocations
for select to authenticated using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));
create policy trip_cost_audit_select_finance_managers on public.trip_cost_audit_events
for select to authenticated using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));

revoke all on public.trip_cost_entries,public.trip_cost_allocations,public.trip_cost_audit_events from anon,authenticated;
grant select on public.trip_cost_entries,public.trip_cost_allocations,public.trip_cost_audit_events to authenticated;

create or replace function public.create_shipment(
 p_fleet_id uuid,p_customer_name text,p_customer_reference text,p_delivery_reference text,
 p_scheduled_at timestamptz,p_assigned_driver_id uuid,p_assigned_vehicle_id uuid,p_notes text,
 p_lines jsonb,p_stops jsonb
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid(); v_shipment_id uuid; v_driver public.drivers%rowtype; v_vehicle public.vehicles%rowtype;
 v_line jsonb; v_stop jsonb; v_item jsonb; v_line_ids uuid[]:=array[]::uuid[];
 v_line_quantities numeric[]:=array[]::numeric[]; v_line_weights numeric[]:=array[]::numeric[];
 v_allocated numeric[]:=array[]::numeric[]; v_line_index integer; v_line_no integer:=0; v_stop_no integer:=0;
 v_quantity numeric(14,3); v_unit_weight numeric(14,3); v_child_id uuid; v_unit text; v_description text;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
  raise exception 'Only an authorized dispatcher may create shipments';
 end if;
 if p_customer_name is null or length(btrim(p_customer_name))=0 then raise exception 'Customer name is required'; end if;
 if p_assigned_driver_id is not null then
  select d.* into v_driver from public.drivers d where d.id=p_assigned_driver_id and d.fleet_id=p_fleet_id;
  if not found or v_driver.status<>'active' then raise exception 'Assigned driver is not active in this fleet'; end if;
 end if;
 if p_assigned_vehicle_id is not null then
  select v.* into v_vehicle from public.vehicles v where v.id=p_assigned_vehicle_id and v.fleet_id=p_fleet_id;
  if not found or v_vehicle.status not in ('available','assigned') then raise exception 'Assigned vehicle is not available in this fleet'; end if;
 end if;
 if p_lines is null or jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines)<1 or jsonb_array_length(p_lines)>100 then
  raise exception 'A shipment must contain between 1 and 100 cargo lines';
 end if;
 if p_stops is null or jsonb_typeof(p_stops)<>'array' or jsonb_array_length(p_stops)<1 or jsonb_array_length(p_stops)>30 then
  raise exception 'A shipment must contain between 1 and 30 stops';
 end if;
 insert into public.shipments(fleet_id,customer_name,customer_reference,delivery_reference,status,scheduled_at,assigned_driver_id,assigned_vehicle_id,notes,created_by)
 values(p_fleet_id,btrim(p_customer_name),nullif(btrim(coalesce(p_customer_reference,'')),''),nullif(btrim(coalesce(p_delivery_reference,'')),''),
  case when p_assigned_driver_id is null then 'planned' else 'assigned' end,p_scheduled_at,p_assigned_driver_id,p_assigned_vehicle_id,
  nullif(btrim(coalesce(p_notes,'')),''),v_actor) returning id into v_shipment_id;
 for v_line in select value from jsonb_array_elements(p_lines) loop
  v_line_no:=v_line_no+1; v_unit:=v_line->>'unit'; v_description:=btrim(coalesce(v_line->>'description',''));
  begin
   v_quantity:=(v_line->>'planned_quantity')::numeric;
   v_unit_weight:=case when v_unit='kg' then 1 when v_unit='tonne' then 1000 else nullif(v_line->>'unit_weight_kg','')::numeric end;
  exception when others then raise exception 'Cargo line % has an invalid quantity or unit weight',v_line_no;
  end;
  if v_unit is null or v_unit not in ('pallet','carton','package','piece','roll','bundle','container','kg','tonne')
    or v_description='' or v_quantity is null or v_quantity<=0 or v_quantity<>round(v_quantity,3)
    or (v_unit_weight is not null and (v_unit_weight<=0 or v_unit_weight>100000 or v_unit_weight<>round(v_unit_weight,3))) then
   raise exception 'Cargo line % has invalid description, unit, quantity or unit weight',v_line_no;
  end if;
  insert into public.shipment_lines(fleet_id,shipment_id,line_no,item_code,description,unit,planned_quantity,unit_weight_kg)
  values(p_fleet_id,v_shipment_id,v_line_no,nullif(btrim(coalesce(v_line->>'item_code','')),''),v_description,v_unit,v_quantity,v_unit_weight)
  returning id into v_child_id;
  v_line_ids:=array_append(v_line_ids,v_child_id); v_line_quantities:=array_append(v_line_quantities,v_quantity);
  v_line_weights:=array_append(v_line_weights,v_unit_weight); v_allocated:=array_append(v_allocated,0::numeric);
 end loop;
 for v_stop in select value from jsonb_array_elements(p_stops) loop
  v_stop_no:=v_stop_no+1;
  if btrim(coalesce(v_stop->>'address',''))='' then raise exception 'Stop % requires a delivery address',v_stop_no; end if;
  insert into public.shipment_stops(fleet_id,shipment_id,sequence_no,stop_type,address,scheduled_at)
  values(p_fleet_id,v_shipment_id,v_stop_no,coalesce(nullif(v_stop->>'stop_type',''),'delivery'),btrim(v_stop->>'address'),nullif(v_stop->>'scheduled_at','')::timestamptz)
  returning id into v_child_id;
  if jsonb_typeof(v_stop->'items') is distinct from 'array' or jsonb_array_length(v_stop->'items')<1 then
   raise exception 'Stop % must contain at least one cargo line',v_stop_no;
  end if;
  for v_item in select value from jsonb_array_elements(v_stop->'items') loop
   begin v_line_index:=(v_item->>'line_index')::integer; v_quantity:=(v_item->>'planned_quantity')::numeric;
   exception when others then raise exception 'Stop % contains an invalid cargo allocation',v_stop_no; end;
   if v_line_index is null or v_line_index<0 or v_line_index>=array_length(v_line_ids,1)
     or v_quantity is null or v_quantity<=0 or v_quantity<>round(v_quantity,3) then
    raise exception 'Stop % contains an invalid cargo allocation',v_stop_no;
   end if;
   v_allocated[v_line_index+1]:=v_allocated[v_line_index+1]+v_quantity;
   if v_allocated[v_line_index+1]>v_line_quantities[v_line_index+1] then raise exception 'Stop allocations exceed planned cargo line %',v_line_index+1; end if;
   insert into public.shipment_stop_lines(fleet_id,shipment_id,stop_id,shipment_line_id,planned_quantity,planned_weight_kg)
   values(p_fleet_id,v_shipment_id,v_child_id,v_line_ids[v_line_index+1],v_quantity,
    case when v_line_weights[v_line_index+1] is null then null else round(v_quantity*v_line_weights[v_line_index+1],3) end);
  end loop;
 end loop;
 for v_line_no in 1..array_length(v_line_ids,1) loop
  if v_allocated[v_line_no]<>v_line_quantities[v_line_no] then
   raise exception 'Stop allocations must equal the planned quantity for cargo line %',v_line_no;
  end if;
 end loop;
 return v_shipment_id;
end;
$function$;

revoke all on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb) from public,anon;
grant execute on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb) to authenticated;

create or replace function public.create_trip_cost_entry(
 p_fleet_id uuid,p_trip_id uuid,p_category text,p_amount numeric,p_description text
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_trip public.trips%rowtype; v_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can record trip expenses'; end if;
 if p_category not in ('fuel','toll','parking','maintenance','driver','other')
   or p_amount is null or p_amount<=0 or p_amount>100000000 or p_amount<>round(p_amount,2)
   or p_description is null or length(btrim(p_description)) not between 3 and 500 then
  raise exception 'Trip expense category, amount or description is invalid';
 end if;
 select t.* into v_trip from public.trips t where t.fleet_id=p_fleet_id and t.id=p_trip_id for share;
 if not found or v_trip.daily_work_plan_id is null or v_trip.status not in ('active','completed') then
  raise exception 'Expense must belong to an active or completed daily distribution trip';
 end if;
 insert into public.trip_cost_entries(fleet_id,trip_id,vehicle_id,category,amount,description,created_by)
 values(p_fleet_id,p_trip_id,v_trip.vehicle_id,p_category,p_amount,btrim(p_description),v_actor)
 returning id into v_id;
 insert into public.trip_cost_audit_events(fleet_id,cost_entry_id,event_type,actor_id,details)
 values(p_fleet_id,v_id,'cost_recorded',v_actor,jsonb_build_object('trip_id',p_trip_id,'category',p_category,'amount',p_amount,'currency','ILS'));
 return v_id;
end;
$function$;

create or replace function public.allocate_trip_cost_by_route_distance(p_fleet_id uuid,p_cost_entry_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid(); v_cost public.trip_cost_entries%rowtype; v_trip public.trips%rowtype;
 v_plan public.daily_work_plans%rowtype; v_leg_count integer; v_customer_count integer; v_total_km numeric;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can allocate trip expenses'; end if;
 select * into v_cost from public.trip_cost_entries where fleet_id=p_fleet_id and id=p_cost_entry_id for update;
 if not found or v_cost.allocation_status<>'unallocated' then raise exception 'Trip expense was not found or has already been allocated'; end if;
 select * into v_trip from public.trips where fleet_id=p_fleet_id and id=v_cost.trip_id for share;
 if not found or v_trip.status<>'completed' or v_trip.started_at is null or v_trip.ended_at is null or v_trip.ended_at<=v_trip.started_at or v_trip.daily_work_plan_id is null then
  raise exception 'GPS allocation is available only after a linked distribution trip is completed';
 end if;
 select * into v_plan from public.daily_work_plans where fleet_id=p_fleet_id and id=v_trip.daily_work_plan_id for share;
 if not found or v_plan.status<>'completed' then raise exception 'The daily distribution plan must be completed before cost allocation'; end if;
 if exists(select 1 from public.daily_work_stops d where d.fleet_id=p_fleet_id and d.plan_id=v_plan.id and (d.operation_kind<>'unload' or d.status<>'completed' or d.completed_at is null))
   or exists(select 1 from public.daily_work_stops d where d.fleet_id=p_fleet_id and d.plan_id=v_plan.id and not exists(select 1 from public.daily_work_stop_shipment_stops a where a.fleet_id=p_fleet_id and a.daily_work_stop_id=d.id)) then
  raise exception 'Automatic allocation currently requires every run stop to be a completed customer delivery stop; use manual review for mixed loading or skipped-stop routes';
 end if;
 if not exists(select 1 from public.daily_work_stop_shipment_stops a join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id
   where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id) then raise exception 'No customer shipments are linked to this distribution trip'; end if;
 if exists(select 1 from public.daily_work_stop_shipment_stops a
   join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id
   join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id and ss.shipment_id=a.shipment_id
   where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id and (ss.completed_at is null or ss.status not in ('completed','partially_completed'))) then
  raise exception 'Every linked customer delivery must be completed before cost allocation';
 end if;
 if exists(select 1 from public.daily_work_stop_shipment_stops a
   join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id
   join public.shipment_stop_lines sl on sl.fleet_id=a.fleet_id and sl.shipment_id=a.shipment_id and sl.stop_id=a.shipment_stop_id
   where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id and (sl.planned_weight_kg is null or sl.planned_weight_kg<=0)) then
  raise exception 'Cargo weight is missing for one or more shipment lines; enter unit weights before automatic allocation';
 end if;

 with run_stops as (
  select d.id stop_id,d.sequence_no,d.completed_at
  from public.daily_work_stops d where d.fleet_id=p_fleet_id and d.plan_id=v_plan.id
 ),
 stop_weights as (
  select rs.sequence_no,s.customer_id,s.id shipment_id,sum(sl.planned_weight_kg)::numeric weight_kg
  from run_stops rs
  join public.daily_work_stop_shipment_stops a on a.fleet_id=p_fleet_id and a.daily_work_stop_id=rs.stop_id
  join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id and ss.shipment_id=a.shipment_id
  join public.shipments s on s.fleet_id=a.fleet_id and s.id=a.shipment_id
  join public.shipment_stop_lines sl on sl.fleet_id=ss.fleet_id and sl.shipment_id=ss.shipment_id and sl.stop_id=ss.id
  group by rs.sequence_no,s.customer_id,s.id
 ),
 ordered_stops as (
  select sequence_no,completed_at,lag(completed_at) over(order by sequence_no) previous_completed_at
  from run_stops
 ),
 legs as (
  select row_number() over(order by sequence_no)::integer leg_no,
   coalesce(previous_completed_at,v_trip.started_at) leg_start,completed_at leg_end,sequence_no destination_sequence,false is_return
  from ordered_stops
  union all
  select (select count(*)+1 from run_stops),max(completed_at),v_trip.ended_at,null::integer,true
  from run_stops
 ),
 gps_pairs as (
  select recorded_at,latitude,longitude,
   lag(recorded_at) over(order by recorded_at) previous_at,
   lag(latitude) over(order by recorded_at) previous_latitude,
   lag(longitude) over(order by recorded_at) previous_longitude
  from public.trip_locations where trip_id=v_trip.id
 ),
 gps_segments as (
  select recorded_at,previous_at,(recorded_at-previous_at) gap,
   2*6371*asin(sqrt(least(1.0,greatest(0.0,
    power(sin(radians(latitude-previous_latitude)/2),2)+cos(radians(previous_latitude))*cos(radians(latitude))*
    power(sin(radians(longitude-previous_longitude)/2),2))))) distance_km
  from gps_pairs where previous_at is not null
 ),
 leg_distances as (
  select l.leg_no,l.destination_sequence,l.is_return,l.leg_start,l.leg_end,
   sum(g.distance_km)::numeric distance_km,count(g.*)::integer segment_count,max(g.gap) max_gap
  from legs l left join gps_segments g on g.recorded_at>l.leg_start and g.recorded_at<=l.leg_end
  group by l.leg_no,l.destination_sequence,l.is_return,l.leg_start,l.leg_end
 ),
 leg_weights as (
  select ld.leg_no,ld.destination_sequence,ld.is_return,ld.distance_km,sw.customer_id,sum(sw.weight_kg)::numeric customer_weight_kg
  from leg_distances ld
  join stop_weights sw on ld.is_return or sw.sequence_no>=ld.destination_sequence
  group by ld.leg_no,ld.destination_sequence,ld.is_return,ld.distance_km,sw.customer_id
 ),
 weighted_legs as (
  select lw.*,sum(lw.customer_weight_kg) over(partition by lw.leg_no) total_weight_kg
  from leg_weights lw
 ),
 customer_km as (
  select customer_id,sum(distance_km*customer_weight_kg/nullif(total_weight_kg,0))::numeric allocated_km
  from weighted_legs group by customer_id
 ),
 totals as (select sum(allocated_km)::numeric total_km from customer_km),
 rounded as (
  select ck.customer_id,ck.allocated_km,t.total_km,
   round(v_cost.amount*ck.allocated_km/nullif(t.total_km,0),2) rounded_amount,
   row_number() over(order by ck.allocated_km desc,ck.customer_id) rn,
   sum(round(v_cost.amount*ck.allocated_km/nullif(t.total_km,0),2)) over() rounded_total
  from customer_km ck cross join totals t
 )
 insert into public.trip_cost_allocations(fleet_id,cost_entry_id,trip_id,customer_id,amount,allocated_distance_km,details,created_by)
 select p_fleet_id,v_cost.id,v_trip.id,r.customer_id,
  case when r.rn=1 then r.rounded_amount+(v_cost.amount-r.rounded_total) else r.rounded_amount end,
  round(r.allocated_km,3),
  jsonb_build_object('basis','GPS distance weighted by remaining planned cargo weight','allocated_distance_km',round(r.allocated_km,3),'total_allocated_distance_km',round(r.total_km,3)),
  v_actor
 from rounded r where r.allocated_km>0 and r.total_km>0 and
  (case when r.rn=1 then r.rounded_amount+(v_cost.amount-r.rounded_total) else r.rounded_amount end)>0;

 get diagnostics v_customer_count=row_count;
 if v_customer_count=0 then raise exception 'No reliable GPS distance and cargo-weight basis was available for allocation'; end if;
 select count(*) into v_leg_count from (
  select d.sequence_no from public.daily_work_stops d where d.fleet_id=p_fleet_id and d.plan_id=v_plan.id
 ) q;
 select sum(allocated_distance_km) into v_total_km from public.trip_cost_allocations where fleet_id=p_fleet_id and cost_entry_id=v_cost.id;
 update public.trip_cost_entries set allocation_status='allocated',allocated_at=now() where fleet_id=p_fleet_id and id=v_cost.id;
 insert into public.trip_cost_audit_events(fleet_id,cost_entry_id,event_type,actor_id,details)
 values(p_fleet_id,v_cost.id,'cost_allocated',v_actor,jsonb_build_object('customer_count',v_customer_count,'allocated_distance_km',v_total_km,'method','gps_distance_weighted_by_remaining_cargo_kg'));
 return jsonb_build_object('cost_entry_id',v_cost.id,'customer_count',v_customer_count,'allocated_distance_km',round(v_total_km,3),'allocation_status','allocated');
end;
$function$;

revoke all on function public.create_trip_cost_entry(uuid,uuid,text,numeric,text) from public,anon;
grant execute on function public.create_trip_cost_entry(uuid,uuid,text,numeric,text) to authenticated;
revoke all on function public.allocate_trip_cost_by_route_distance(uuid,uuid) from public,anon;
grant execute on function public.allocate_trip_cost_by_route_distance(uuid,uuid) to authenticated;

commit;
