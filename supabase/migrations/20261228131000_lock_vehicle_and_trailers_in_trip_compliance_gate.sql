-- The compliance gate itself must take the parent vehicle lock before it
-- reads/locks assigned trailers. This protects direct trip inserts as well as
-- both trip-start RPCs, and serializes compliance updates with trip start.
begin;
do $migration$
declare
  v_definition text;
  v_old_vehicle text := E'  select v.* into v_vehicle from public.vehicles v\n  where v.id=new.vehicle_id and v.fleet_id=new.fleet_id;';
  v_new_vehicle text := E'  select v.* into v_vehicle from public.vehicles v\n  where v.id=new.vehicle_id and v.fleet_id=new.fleet_id\n  for update;';
  v_old_trailer text := E'  if v_vehicle.trailer_count>0 then\n    select count(*) into v_trailer_count from public.trailers t\n    where t.fleet_id=new.fleet_id and t.assigned_vehicle_id=new.vehicle_id;';
  v_new_trailer text := E'  if v_vehicle.trailer_count>0 then\n    perform 1 from public.trailers t\n    where t.fleet_id=new.fleet_id and t.assigned_vehicle_id=new.vehicle_id\n    order by t.id for update;\n\n    select count(*) into v_trailer_count from public.trailers t\n    where t.fleet_id=new.fleet_id and t.assigned_vehicle_id=new.vehicle_id;';
begin
  select pg_catalog.pg_get_functiondef(
    'public.enforce_trip_compliance_documents()'::pg_catalog.regprocedure
  ) into v_definition;
  if length(v_definition)-length(replace(v_definition,v_old_vehicle,''))<>length(v_old_vehicle)
     or length(v_definition)-length(replace(v_definition,v_old_trailer,''))<>length(v_old_trailer) then
    raise exception 'Trip compliance function shape changed; refusing an unsafe lock-order patch';
  end if;
  v_definition:=replace(v_definition,v_old_vehicle,v_new_vehicle);
  v_definition:=replace(v_definition,v_old_trailer,v_new_trailer);
  execute v_definition;
end
$migration$;
commit;
