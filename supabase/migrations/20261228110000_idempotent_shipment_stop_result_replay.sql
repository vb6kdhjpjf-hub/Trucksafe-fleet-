-- Make stop-result submissions safely replayable after a committed write loses its response.
-- The shipment row lock serializes concurrent submissions; the existing unique event key
-- remains the final database-level duplicate guard.
begin;

create or replace function public.record_shipment_stop_result(
 p_fleet_id uuid,
 p_shipment_id uuid,
 p_stop_id uuid,
 p_event_key uuid,
 p_results jsonb,
 p_exception_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
 v_actor uuid:=auth.uid();
 v_shipment public.shipments%rowtype;
 v_stop public.shipment_stops%rowtype;
 v_line public.shipment_stop_lines%rowtype;
 v_result jsonb;
 v_seen uuid[]:=array[]::uuid[];
 v_line_id uuid;
 v_delivered numeric(14,3);
 v_accepted numeric(14,3);
 v_damaged numeric(14,3);
 v_rejected numeric(14,3);
 v_returned numeric(14,3);
 v_has_shortage boolean:=false;
 v_next_status text;
 v_any_partial boolean;
 v_pending boolean;
 v_count integer:=0;
 v_existing_event public.shipment_stop_events%rowtype;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if p_event_key is null or p_fleet_id is null or p_shipment_id is null or p_stop_id is null then
  raise exception 'Missing shipment stop identifiers';
 end if;
 if p_results is null or jsonb_typeof(p_results)<>'array' then
  raise exception 'Stop results must be an array';
 end if;

 select s.* into v_shipment
 from public.shipments s
 where s.id=p_shipment_id and s.fleet_id=p_fleet_id
 for update;
 if not found then
  raise exception 'Shipment is not available for stop completion';
 end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[])
  and not private.is_active_assigned_fleet_driver(p_fleet_id,v_shipment.assigned_driver_id) then
  raise exception 'Only the active assigned fleet driver or an authorized dispatcher may complete this stop';
 end if;

 -- A committed event is the source of truth after a lost response. Return it
 -- only to the same authorized actor, for the same stop and identical payload.
 select e.* into v_existing_event
 from public.shipment_stop_events e
 where e.fleet_id=p_fleet_id and e.shipment_id=p_shipment_id and e.event_key=p_event_key
 for update;
 if found then
  if v_existing_event.performed_by=v_actor
   and v_existing_event.stop_id=p_stop_id
   and v_existing_event.payload->'results'=p_results
   and v_existing_event.payload->>'exception_reason' is not distinct from nullif(btrim(coalesce(p_exception_reason,'')),'') then
   return jsonb_build_object(
    'shipment_id',p_shipment_id,
    'stop_id',p_stop_id,
    'stop_status',v_existing_event.payload->>'status',
    'replayed',true
   );
  end if;
  raise exception 'Shipment stop idempotency key was already used with a different actor, stop or payload';
 end if;

 if v_shipment.status in ('cancelled','delivered') then
  raise exception 'Shipment is not available for stop completion';
 end if;

 select s.* into v_stop
 from public.shipment_stops s
 where s.id=p_stop_id and s.shipment_id=p_shipment_id and s.fleet_id=p_fleet_id
 for update;
 if not found or v_stop.status not in ('pending','in_progress') then
  raise exception 'Shipment stop is not pending';
 end if;

 select count(*) into v_count
 from public.shipment_stop_lines sl
 where sl.stop_id=p_stop_id and sl.shipment_id=p_shipment_id and sl.fleet_id=p_fleet_id;
 if v_count=0 or jsonb_array_length(p_results)<>v_count then
  raise exception 'A result is required for every planned cargo line at this stop';
 end if;

 for v_result in select value from jsonb_array_elements(p_results) loop
  begin
   v_line_id:=(v_result->>'stop_line_id')::uuid;
   v_delivered:=coalesce((v_result->>'delivered_quantity')::numeric,0);
   v_damaged:=coalesce((v_result->>'damaged_quantity')::numeric,0);
   v_rejected:=coalesce((v_result->>'rejected_quantity')::numeric,0);
   v_returned:=coalesce((v_result->>'returned_quantity')::numeric,0);
   -- Older clients omit accepted_quantity. For those requests, preserve the
   -- historic behavior by treating delivered less returns as accepted.
   v_accepted:=case
    when v_result ? 'accepted_quantity'
     then coalesce((v_result->>'accepted_quantity')::numeric,0)
    else greatest(v_delivered-v_returned,0)
   end;
  exception when others then
   raise exception 'Stop result contains an invalid line or quantity';
  end;

  if v_line_id is null or v_line_id=any(v_seen) then
   raise exception 'Stop result contains a missing or duplicate line';
  end if;
  v_seen:=array_append(v_seen,v_line_id);

  select sl.* into v_line
  from public.shipment_stop_lines sl
  where sl.id=v_line_id and sl.stop_id=p_stop_id
   and sl.shipment_id=p_shipment_id and sl.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'Stop result references a line outside this stop'; end if;

  if least(v_delivered,v_accepted,v_damaged,v_rejected,v_returned)<0
   or greatest(v_delivered,v_accepted,v_damaged,v_rejected,v_returned)
      <>round(greatest(v_delivered,v_accepted,v_damaged,v_rejected,v_returned),3)
   or v_delivered+v_damaged+v_rejected>v_line.planned_quantity
   or v_returned>v_delivered
   or v_accepted+v_returned>v_delivered then
   raise exception 'Stop result quantities are invalid or exceed the planned amount';
  end if;

  if v_delivered+v_damaged+v_rejected<v_line.planned_quantity then
   v_has_shortage:=true;
  end if;

  update public.shipment_stop_lines
  set delivered_quantity=v_delivered,
   accepted_quantity=v_accepted,
   damaged_quantity=v_damaged,
   rejected_quantity=v_rejected,
   returned_quantity=v_returned,
   updated_at=now()
  where id=v_line_id and fleet_id=p_fleet_id;
 end loop;

 if v_has_shortage and length(btrim(coalesce(p_exception_reason,'')))=0 then
  raise exception 'A reason is required for a short, damaged or rejected delivery';
 end if;

 v_next_status:=case when v_has_shortage then 'partially_completed' else 'completed' end;
 update public.shipment_stops
 set status=v_next_status,completed_at=now(),
  exception_reason=nullif(btrim(coalesce(p_exception_reason,'')),''),
  updated_at=now()
 where id=p_stop_id and fleet_id=p_fleet_id;

 insert into public.shipment_stop_events(
  fleet_id,shipment_id,stop_id,event_key,event_type,payload,performed_by
 ) values(
  p_fleet_id,p_shipment_id,p_stop_id,p_event_key,'stop_result_recorded',
  jsonb_build_object(
   'results',p_results,
   'exception_reason',nullif(btrim(coalesce(p_exception_reason,'')),''),
   'status',v_next_status
  ),v_actor
 );

 select exists(
  select 1 from public.shipment_stops s
  where s.shipment_id=p_shipment_id and s.fleet_id=p_fleet_id
   and s.status='partially_completed'
 ) into v_any_partial;
 select exists(
  select 1 from public.shipment_stops s
  where s.shipment_id=p_shipment_id and s.fleet_id=p_fleet_id
   and s.status in ('pending','in_progress')
 ) into v_pending;

 update public.shipments
 set status=case
  when not v_pending and (v_any_partial or v_next_status='partially_completed') then 'partially_delivered'
  when not v_pending then 'delivered'
  when v_any_partial or v_next_status='partially_completed' then 'partially_delivered'
  else 'in_transit'
 end,updated_at=now()
 where id=p_shipment_id and fleet_id=p_fleet_id;

 return jsonb_build_object(
  'shipment_id',p_shipment_id,
  'stop_id',p_stop_id,
  'stop_status',v_next_status
 );
end;
$function$;

commit;
