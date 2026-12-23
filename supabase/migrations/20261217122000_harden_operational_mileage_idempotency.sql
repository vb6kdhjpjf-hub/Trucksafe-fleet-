begin;

create or replace function public.create_vehicle_non_distribution_usage(
 p_fleet_id uuid,p_vehicle_id uuid,p_activity_type text,p_started_at timestamptz,p_ended_at timestamptz,
 p_odometer_start_km numeric,p_odometer_end_km numeric,p_description text,p_idempotency_key uuid
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid();
 v_existing public.vehicle_non_distribution_usage%rowtype;
 v_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
  raise exception 'Only fleet owners and fleet managers may record non-distribution mileage';
 end if;
 if p_idempotency_key is null then raise exception 'Idempotency key is required'; end if;
 if p_activity_type not in ('workshop','refuelling','personal','operational','other')
  or p_started_at is null or p_ended_at is null or p_ended_at<=p_started_at
  or p_odometer_start_km is null or p_odometer_end_km is null
  or p_odometer_start_km<0 or p_odometer_end_km<=p_odometer_start_km
  or p_odometer_end_km-p_odometer_start_km>100000
  or p_odometer_start_km<>round(p_odometer_start_km,3)
  or p_odometer_end_km<>round(p_odometer_end_km,3)
  or p_description is null or length(btrim(p_description)) not between 3 and 500 then
  raise exception 'Non-distribution mileage details are invalid';
 end if;
 if not exists(select 1 from public.vehicles v where v.fleet_id=p_fleet_id and v.id=p_vehicle_id) then
  raise exception 'Vehicle does not belong to this fleet';
 end if;
 -- Serialize retries with the same fleet/user/idempotency key before lookup.
 perform pg_advisory_xact_lock(hashtextextended(
  p_fleet_id::text||':'||v_actor::text||':'||p_idempotency_key::text,0
 ));
 select * into v_existing from public.vehicle_non_distribution_usage
 where fleet_id=p_fleet_id and created_by=v_actor and idempotency_key=p_idempotency_key for update;
 if found then
  if v_existing.vehicle_id<>p_vehicle_id or v_existing.activity_type<>p_activity_type
   or v_existing.started_at<>p_started_at or v_existing.ended_at<>p_ended_at
   or v_existing.odometer_start_km<>p_odometer_start_km or v_existing.odometer_end_km<>p_odometer_end_km
   or v_existing.description<>btrim(p_description) then
   raise exception 'Idempotency key was already used for a different mileage record';
  end if;
  return v_existing.id;
 end if;
 insert into public.vehicle_non_distribution_usage(
  fleet_id,vehicle_id,activity_type,started_at,ended_at,odometer_start_km,odometer_end_km,description,created_by,idempotency_key
 ) values(
  p_fleet_id,p_vehicle_id,p_activity_type,p_started_at,p_ended_at,p_odometer_start_km,p_odometer_end_km,btrim(p_description),v_actor,p_idempotency_key
 ) returning id into v_id;
 insert into public.vehicle_non_distribution_usage_audit(fleet_id,usage_id,event_type,actor_id,details)
 values(p_fleet_id,v_id,'usage_recorded',v_actor,jsonb_build_object(
  'vehicle_id',p_vehicle_id,'activity_type',p_activity_type,'distance_km',p_odometer_end_km-p_odometer_start_km,
  'odometer_start_km',p_odometer_start_km,'odometer_end_km',p_odometer_end_km
 ));
 return v_id;
end;
$function$;

revoke all on function public.create_vehicle_non_distribution_usage(uuid,uuid,text,timestamptz,timestamptz,numeric,numeric,text,uuid) from public,anon;
grant execute on function public.create_vehicle_non_distribution_usage(uuid,uuid,text,timestamptz,timestamptz,numeric,numeric,text,uuid) to authenticated;

commit;
