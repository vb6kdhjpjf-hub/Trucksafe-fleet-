-- Shipment stop-result writes must lock driver and vehicle before shipment.
-- The shipment status trigger checks vehicle workflow reservations; locking the
-- vehicle after the shipment row would deadlock against finish_trip.

DO $migration$
DECLARE
  v_definition text;
  v_old_declaration text := ' v_shipment public.shipments%rowtype;';
  v_new_declaration text := ' v_shipment public.shipments%rowtype;' || E'\n' ||
    ' v_candidate_driver_id uuid;' || E'\n' ||
    ' v_candidate_vehicle_id uuid;';
  v_old_lock text := $old$ select s.* into v_shipment from public.shipments s
 where s.id=p_shipment_id and s.fleet_id=p_fleet_id for update;
 if not found then
  raise exception 'Shipment is not available for stop completion';
 end if;$old$;
  v_new_lock text := $new$ -- Snapshot assignment, then acquire parent locks before the shipment row.
 select s.assigned_driver_id,s.assigned_vehicle_id
 into v_candidate_driver_id,v_candidate_vehicle_id
 from public.shipments s
 where s.id=p_shipment_id and s.fleet_id=p_fleet_id;
 if not found then
  raise exception 'Shipment is not available for stop completion';
 end if;

 if v_candidate_driver_id is not null then
  perform 1 from public.drivers d
  where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found then
   raise exception 'Shipment driver is not available in this fleet';
  end if;
 end if;

 if v_candidate_vehicle_id is not null then
  perform 1 from public.vehicles v
  where v.id=v_candidate_vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found then
   raise exception 'Shipment vehicle is not available in this fleet';
  end if;
 end if;

 select s.* into v_shipment from public.shipments s
 where s.id=p_shipment_id and s.fleet_id=p_fleet_id for update;
 if not found then
  raise exception 'Shipment is not available for stop completion';
 end if;
 if v_shipment.assigned_driver_id is distinct from v_candidate_driver_id
    or v_shipment.assigned_vehicle_id is distinct from v_candidate_vehicle_id then
  raise exception 'Shipment assignment changed concurrently; reload and retry'
   using errcode='40001';
 end if;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.record_shipment_stop_result(uuid,uuid,uuid,uuid,jsonb,text)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_declaration IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_declaration,''))<>length(v_old_declaration)
     OR position(v_old_lock IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_lock,''))<>length(v_old_lock) THEN
    RAISE EXCEPTION 'Expected shipment stop-result lock block was not found exactly once; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_declaration,v_new_declaration);
  v_definition := replace(v_definition,v_old_lock,v_new_lock);
  EXECUTE v_definition;
END;
$migration$;
