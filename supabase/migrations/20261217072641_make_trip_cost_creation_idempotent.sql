begin;
alter table public.trip_cost_entries add column idempotency_key uuid not null default gen_random_uuid();
create unique index trip_cost_entries_fleet_actor_idempotency_uidx on public.trip_cost_entries(fleet_id,created_by,idempotency_key);
create or replace function public.create_trip_cost_entry(p_fleet_id uuid,p_trip_id uuid,p_category text,p_amount numeric,p_description text,p_idempotency_key uuid)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_trip public.trips%rowtype; v_id uuid; v_existing public.trip_cost_entries%rowtype;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can record trip expenses'; end if;
 if p_idempotency_key is null then raise exception 'An idempotency key is required'; end if;
 if p_category not in ('fuel','toll','parking','maintenance','driver','other') or p_amount is null or p_amount<=0 or p_amount>100000000 or p_amount<>round(p_amount,2) or p_description is null or length(btrim(p_description)) not between 3 and 500 then raise exception 'Trip expense category, amount or description is invalid'; end if;
 select * into v_existing from public.trip_cost_entries where fleet_id=p_fleet_id and created_by=v_actor and idempotency_key=p_idempotency_key for update;
 if found then
  if v_existing.trip_id<>p_trip_id or v_existing.category<>p_category or v_existing.amount<>p_amount or v_existing.description<>btrim(p_description) then raise exception 'Idempotency key was already used for a different trip expense'; end if;
  return v_existing.id;
 end if;
 select * into v_trip from public.trips t where t.fleet_id=p_fleet_id and t.id=p_trip_id for share;
 if not found or v_trip.daily_work_plan_id is null or v_trip.status not in ('active','completed') then raise exception 'Expense must belong to an active or completed daily distribution trip'; end if;
 insert into public.trip_cost_entries(fleet_id,trip_id,vehicle_id,category,amount,description,idempotency_key,created_by)
 values(p_fleet_id,p_trip_id,v_trip.vehicle_id,p_category,p_amount,btrim(p_description),p_idempotency_key,v_actor) returning id into v_id;
 insert into public.trip_cost_audit_events(fleet_id,cost_entry_id,event_type,actor_id,details)
 values(p_fleet_id,v_id,'cost_recorded',v_actor,jsonb_build_object('trip_id',p_trip_id,'category',p_category,'amount',p_amount,'currency','ILS'));
 return v_id;
end;
$function$;
revoke all on function public.create_trip_cost_entry(uuid,uuid,text,numeric,text) from public,anon,authenticated;
revoke all on function public.create_trip_cost_entry(uuid,uuid,text,numeric,text,uuid) from public,anon;
grant execute on function public.create_trip_cost_entry(uuid,uuid,text,numeric,text,uuid) to authenticated;
create or replace function public.create_direct_trip_cost_entry(p_fleet_id uuid,p_trip_id uuid,p_shipment_id uuid,p_category text,p_amount numeric,p_description text,p_reason text,p_idempotency_key uuid)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_cost_entry_id uuid; v_existing public.trip_cost_entries%rowtype;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can record direct shipment expenses'; end if;
 if p_idempotency_key is null then raise exception 'An idempotency key is required'; end if;
 select * into v_existing from public.trip_cost_entries where fleet_id=p_fleet_id and created_by=v_actor and idempotency_key=p_idempotency_key for update;
 if found then
  if v_existing.trip_id<>p_trip_id or v_existing.category<>p_category or v_existing.amount<>p_amount or v_existing.description<>btrim(p_description) or v_existing.direct_shipment_id is distinct from p_shipment_id then raise exception 'Idempotency key was already used for a different direct shipment expense'; end if;
  if v_existing.allocation_status='allocated' and v_existing.direct_shipment_id=p_shipment_id then return v_existing.id; end if;
  raise exception 'The previous direct shipment expense request is not in a retryable state';
 end if;
 v_cost_entry_id:=public.create_trip_cost_entry(p_fleet_id,p_trip_id,p_category,p_amount,p_description,p_idempotency_key);
 perform public.allocate_trip_cost_direct_to_shipment(p_fleet_id,v_cost_entry_id,p_shipment_id,p_reason);
 return v_cost_entry_id;
end;
$function$;
revoke all on function public.create_direct_trip_cost_entry(uuid,uuid,uuid,text,numeric,text,text) from public,anon,authenticated;
revoke all on function public.create_direct_trip_cost_entry(uuid,uuid,uuid,text,numeric,text,text,uuid) from public,anon;
grant execute on function public.create_direct_trip_cost_entry(uuid,uuid,uuid,text,numeric,text,text,uuid) to authenticated;
commit;