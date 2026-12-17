-- Serialize allocation release using the same lock order as allocation creation.
begin;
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
revoke all on function public.release_work_order_line_allocation(uuid,uuid,text) from public,anon;
grant execute on function public.release_work_order_line_allocation(uuid,uuid,text) to authenticated;
commit;
