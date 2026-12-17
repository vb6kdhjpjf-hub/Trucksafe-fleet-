begin;

grant usage on schema private to authenticated;

create or replace function private.record_vehicle_maintenance_financial_internal(
 p_fleet_id uuid,p_maintenance_record_id uuid,p_cost_kind text,p_amount numeric,
 p_basis_odometer_km numeric,p_target_odometer_km numeric,p_idempotency_key uuid
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid();
 v_record public.maintenance_records%rowtype;
 v_existing public.vehicle_maintenance_financials%rowtype;
 v_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
  raise exception 'Only fleet owners and fleet managers may record maintenance financial data';
 end if;
 if p_idempotency_key is null or p_cost_kind not in ('planned_service','actual_service','direct_repair')
  or p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) then
  raise exception 'Maintenance financial details are invalid';
 end if;
 select * into v_record from public.maintenance_records
 where fleet_id=p_fleet_id and id=p_maintenance_record_id for update;
 if not found then raise exception 'Maintenance record was not found in this fleet'; end if;
 if p_cost_kind='planned_service' then
  if v_record.status not in ('scheduled','in_progress')
   or p_basis_odometer_km is null or p_target_odometer_km is null
   or p_basis_odometer_km<0 or p_target_odometer_km<=p_basis_odometer_km
   or p_basis_odometer_km<>round(p_basis_odometer_km,3)
   or p_target_odometer_km<>round(p_target_odometer_km,3) then
   raise exception 'A planned service requires an active scheduled record and a valid explicit odometer range';
  end if;
 elsif p_basis_odometer_km is not null or p_target_odometer_km is not null then
  raise exception 'Odometer reserve targets are only valid for planned services';
 elsif v_record.status<>'completed' then
  raise exception 'Actual service and direct repair costs can only be recorded on completed maintenance records';
 end if;

 perform pg_advisory_xact_lock(hashtextextended(p_fleet_id::text||':'||v_actor::text||':'||p_idempotency_key::text,0));
 select * into v_existing from public.vehicle_maintenance_financials
 where fleet_id=p_fleet_id and created_by=v_actor and idempotency_key=p_idempotency_key for update;
 if found then
  if v_existing.maintenance_record_id<>p_maintenance_record_id or v_existing.cost_kind<>p_cost_kind
   or v_existing.amount<>p_amount or v_existing.basis_odometer_km is distinct from p_basis_odometer_km
   or v_existing.target_odometer_km is distinct from p_target_odometer_km then
   raise exception 'Idempotency key was already used for different maintenance financial data';
  end if;
  return v_existing.id;
 end if;

 insert into public.vehicle_maintenance_financials(
  fleet_id,vehicle_id,maintenance_record_id,cost_kind,amount,basis_odometer_km,target_odometer_km,created_by,idempotency_key
 ) values(
  p_fleet_id,v_record.vehicle_id,p_maintenance_record_id,p_cost_kind,p_amount,p_basis_odometer_km,p_target_odometer_km,v_actor,p_idempotency_key
 ) returning id into v_id;

 insert into public.vehicle_maintenance_financial_audit(fleet_id,financial_id,event_type,actor_id,details)
 values(p_fleet_id,v_id,'financial_recorded',v_actor,jsonb_build_object(
  'maintenance_record_id',p_maintenance_record_id,'vehicle_id',v_record.vehicle_id,
  'cost_kind',p_cost_kind,'amount',p_amount,'currency_code','ILS',
  'basis_odometer_km',p_basis_odometer_km,'target_odometer_km',p_target_odometer_km
 ));
 return v_id;
end;
$function$;

create or replace function public.record_vehicle_maintenance_financial(
 p_fleet_id uuid,p_maintenance_record_id uuid,p_cost_kind text,p_amount numeric,
 p_basis_odometer_km numeric,p_target_odometer_km numeric,p_idempotency_key uuid
)
returns uuid language sql security invoker set search_path=''
as $function$
 select private.record_vehicle_maintenance_financial_internal(
  p_fleet_id,p_maintenance_record_id,p_cost_kind,p_amount,p_basis_odometer_km,p_target_odometer_km,p_idempotency_key
 );
$function$;

create or replace function private.void_vehicle_maintenance_financial_internal(
 p_fleet_id uuid,p_financial_id uuid,p_reason text
)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_financial public.vehicle_maintenance_financials%rowtype;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
  raise exception 'Only fleet owners and fleet managers may void maintenance financial data';
 end if;
 if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then
  raise exception 'A void reason between 8 and 500 characters is required';
 end if;
 select * into v_financial from public.vehicle_maintenance_financials
 where fleet_id=p_fleet_id and id=p_financial_id for update;
 if not found or v_financial.status<>'active' or v_financial.cost_kind='historical_unclassified' then
  raise exception 'Active non-historical financial record was not found';
 end if;
 update public.vehicle_maintenance_financials
 set status='voided',voided_by=v_actor,voided_at=now(),void_reason=btrim(p_reason)
 where fleet_id=p_fleet_id and id=p_financial_id;
 insert into public.vehicle_maintenance_financial_audit(fleet_id,financial_id,event_type,actor_id,details)
 values(p_fleet_id,p_financial_id,'financial_voided',v_actor,jsonb_build_object('reason',btrim(p_reason),'cost_kind',v_financial.cost_kind,'amount',v_financial.amount));
end;
$function$;

create or replace function public.void_vehicle_maintenance_financial(
 p_fleet_id uuid,p_financial_id uuid,p_reason text
)
returns void language sql security invoker set search_path=''
as $function$
 select private.void_vehicle_maintenance_financial_internal(p_fleet_id,p_financial_id,p_reason);
$function$;

revoke all on function private.record_vehicle_maintenance_financial_internal(uuid,uuid,text,numeric,numeric,numeric,uuid) from public,anon;
grant execute on function private.record_vehicle_maintenance_financial_internal(uuid,uuid,text,numeric,numeric,numeric,uuid) to authenticated;
revoke all on function public.record_vehicle_maintenance_financial(uuid,uuid,text,numeric,numeric,numeric,uuid) from public,anon;
grant execute on function public.record_vehicle_maintenance_financial(uuid,uuid,text,numeric,numeric,numeric,uuid) to authenticated;

revoke all on function private.void_vehicle_maintenance_financial_internal(uuid,uuid,text) from public,anon;
grant execute on function private.void_vehicle_maintenance_financial_internal(uuid,uuid,text) to authenticated;
revoke all on function public.void_vehicle_maintenance_financial(uuid,uuid,text) from public,anon;
grant execute on function public.void_vehicle_maintenance_financial(uuid,uuid,text) to authenticated;

commit;