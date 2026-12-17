-- Add direct-to-shipment cost attribution alongside GPS/weight-based shared-cost allocation.
begin;
alter table public.trip_cost_entries add column direct_shipment_id uuid;
alter table public.trip_cost_entries add constraint trip_cost_entries_direct_shipment_fkey
 foreign key(fleet_id,direct_shipment_id) references public.shipments(fleet_id,id) on delete restrict;
alter table public.trip_cost_entries add constraint trip_cost_entries_direct_allocation_state_check
 check(direct_shipment_id is null or allocation_status='allocated');
alter table public.trip_cost_allocations add column shipment_id uuid;
alter table public.trip_cost_allocations add constraint trip_cost_allocations_shipment_fkey
 foreign key(fleet_id,shipment_id) references public.shipments(fleet_id,id) on delete restrict;
alter table public.trip_cost_allocations drop constraint trip_cost_allocations_allocated_distance_km_check;
alter table public.trip_cost_allocations add constraint trip_cost_allocations_method_evidence_check
 check(
  (allocation_method='gps_distance_weighted_by_remaining_cargo_kg' and shipment_id is null and allocated_distance_km>0)
  or (allocation_method='direct_to_shipment' and shipment_id is not null and allocated_distance_km=0)
 );
alter table public.trip_cost_allocations drop constraint trip_cost_allocations_allocation_method_check;
alter table public.trip_cost_allocations add constraint trip_cost_allocations_allocation_method_check
 check(allocation_method in ('gps_distance_weighted_by_remaining_cargo_kg','direct_to_shipment'));
alter table public.trip_cost_audit_events drop constraint trip_cost_audit_events_event_type_check;
alter table public.trip_cost_audit_events add constraint trip_cost_audit_events_event_type_check
 check(event_type in ('cost_recorded','cost_allocated','cost_directly_allocated'));
create index trip_cost_allocations_fleet_shipment_idx on public.trip_cost_allocations(fleet_id,shipment_id) where shipment_id is not null;
create or replace function public.allocate_trip_cost_direct_to_shipment(p_fleet_id uuid,p_cost_entry_id uuid,p_shipment_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_cost public.trip_cost_entries%rowtype; v_trip public.trips%rowtype; v_customer_id uuid; v_shipment_reference text;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can allocate direct shipment expenses'; end if;
 if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then raise exception 'A direct-allocation reason between 8 and 500 characters is required'; end if;
 select * into v_cost from public.trip_cost_entries where fleet_id=p_fleet_id and id=p_cost_entry_id for update;
 if not found or v_cost.allocation_status<>'unallocated' or v_cost.direct_shipment_id is not null then raise exception 'Trip expense was not found or has already been allocated'; end if;
 select * into v_trip from public.trips where fleet_id=p_fleet_id and id=v_cost.trip_id for share;
 if not found or v_trip.daily_work_plan_id is null then raise exception 'Expense is not linked to a distribution trip'; end if;
 select s.customer_id,coalesce(s.delivery_reference,s.customer_reference,s.customer_name) into v_customer_id,v_shipment_reference
 from public.shipments s where s.fleet_id=p_fleet_id and s.id=p_shipment_id and s.customer_id is not null
 and exists(select 1 from public.daily_work_stop_shipment_stops a join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id
  where a.fleet_id=p_fleet_id and a.shipment_id=s.id and d.plan_id=v_trip.daily_work_plan_id);
 if not found then raise exception 'Direct expense shipment must be a customer shipment assigned to this exact distribution trip'; end if;
 insert into public.trip_cost_allocations(fleet_id,cost_entry_id,trip_id,customer_id,shipment_id,amount,allocated_distance_km,allocation_method,details,created_by)
 values(p_fleet_id,v_cost.id,v_trip.id,v_customer_id,p_shipment_id,v_cost.amount,0,'direct_to_shipment',
  jsonb_build_object('basis','directly attributable to one shipment','reason',btrim(p_reason),'shipment_reference',v_shipment_reference),v_actor);
 update public.trip_cost_entries set allocation_status='allocated',allocated_at=now(),direct_shipment_id=p_shipment_id where fleet_id=p_fleet_id and id=v_cost.id;
 insert into public.trip_cost_audit_events(fleet_id,cost_entry_id,event_type,actor_id,details)
 values(p_fleet_id,v_cost.id,'cost_directly_allocated',v_actor,jsonb_build_object('shipment_id',p_shipment_id,'customer_id',v_customer_id,'amount',v_cost.amount,'reason',btrim(p_reason)));
 return jsonb_build_object('cost_entry_id',v_cost.id,'shipment_id',p_shipment_id,'customer_id',v_customer_id,'amount',v_cost.amount,'allocation_status','allocated');
end;
$function$;
revoke all on function public.allocate_trip_cost_direct_to_shipment(uuid,uuid,uuid,text) from public,anon;
grant execute on function public.allocate_trip_cost_direct_to_shipment(uuid,uuid,uuid,text) to authenticated;
do $patch$
declare v_definition text; v_updated text;
begin
 v_definition:=pg_get_functiondef('public.allocate_trip_cost_by_route_distance(uuid,uuid)'::regprocedure);
 if position('Every delivery stop for each shipment must be linked to this run' in v_definition)>0 then return; end if;
 v_updated:=replace(v_definition,' with run_stops as (',
  E' if exists(\n  select 1 from public.daily_work_stop_shipment_stops a\n  join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id\n  join public.shipment_stops attached on attached.fleet_id=a.fleet_id and attached.id=a.shipment_stop_id and attached.shipment_id=a.shipment_id\n  join public.shipment_stops other on other.fleet_id=a.fleet_id and other.shipment_id=a.shipment_id and other.stop_type=''delivery''\n  where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id\n   and not exists(select 1 from public.daily_work_stop_shipment_stops a2 join public.daily_work_stops d2 on d2.fleet_id=a2.fleet_id and d2.id=a2.daily_work_stop_id where a2.fleet_id=p_fleet_id and a2.shipment_stop_id=other.id and d2.plan_id=v_plan.id)\n ) then raise exception ''Every delivery stop for each shipment must be linked to this run before allocation''; end if;\n if exists(\n  select 1 from public.daily_work_stop_shipment_stops a\n  join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id\n  join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id and ss.shipment_id=a.shipment_id\n  where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id\n   and abs(extract(epoch from (ss.completed_at-d.completed_at)))>600\n ) then raise exception ''Customer stop completion time differs from physical stop time by more than 10 minutes''; end if;\n with run_stops as (');
 if v_updated=v_definition then raise exception 'Could not locate allocation CTE for route completeness guard'; end if;
 execute v_updated;
end;
$patch$;
commit;