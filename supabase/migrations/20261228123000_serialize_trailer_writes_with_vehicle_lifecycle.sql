-- Serialize trailer writes with trip lifecycle changes using one lock order:
-- affected vehicle rows (UUID order) -> trailer row. The existing count trigger
-- may safely update the already-locked vehicle rows after the trailer write.
begin;

create or replace function public.save_trailer(
  p_fleet_id uuid,
  p_trailer_id uuid,
  p_payload jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_old_vehicle_id uuid;
  v_new_vehicle_id uuid;
  v_current public.trailers%rowtype;
  v_input public.trailers%rowtype;
  v_vehicle_id uuid;
begin
  if v_user_id is null or not private.has_fleet_role(
    p_fleet_id, array['owner','fleet_manager']::text[]
  ) then
    raise exception 'Only an authenticated fleet owner or fleet manager may save a trailer';
  end if;
  if p_trailer_id is null or p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Invalid trailer request';
  end if;
  if exists (
    select 1 from jsonb_object_keys(p_payload) supplied(key)
    where supplied.key <> all(array[
      'registration_number','make','model','year','trailer_type','assigned_vehicle_id',
      'gross_weight_kg','tare_weight_kg','length_cm','width_cm','height_cm','axle_count',
      'test_due_at','insurance_due_at','registration_due_at','status','notes'
    ]::text[])
  ) then
    raise exception 'Unexpected trailer field';
  end if;
  if nullif(btrim(p_payload->>'registration_number'),'') is null
     or length(btrim(p_payload->>'registration_number')) > 32
     or coalesce(p_payload->>'trailer_type','') not in
       ('general','flatbed','refrigerated','low_loader','tanker','container','other')
     or coalesce(p_payload->>'status','') not in
       ('available','assigned','maintenance','inactive','in_use') then
    raise exception 'Invalid trailer registration, type, or status';
  end if;

  select * into v_input
  from jsonb_populate_record(null::public.trailers,p_payload);
  v_new_vehicle_id := v_input.assigned_vehicle_id;

  -- Snapshot the old parent without locking the child. All competing writers
  -- use this same protocol, then re-check the snapshot after parent locks.
  select t.assigned_vehicle_id into v_old_vehicle_id
  from public.trailers t
  where t.id=p_trailer_id and t.fleet_id=p_fleet_id;

  -- Parent vehicle rows are always locked before the trailer row. Sorting
  -- makes two-vehicle reassignment deterministic and prevents A->B / B->A cycles.
  for v_vehicle_id in
    select distinct x.vehicle_id
    from unnest(array[v_old_vehicle_id,v_new_vehicle_id]) as x(vehicle_id)
    where x.vehicle_id is not null
    order by x.vehicle_id
  loop
    perform 1 from public.vehicles v
    where v.fleet_id=p_fleet_id and v.id=v_vehicle_id
    for update;
    if not found then
      raise exception 'Assigned vehicle does not belong to this fleet';
    end if;
  end loop;

  select * into v_current
  from public.trailers t
  where t.id=p_trailer_id and t.fleet_id=p_fleet_id
  for update;

  if found then
    if v_current.assigned_vehicle_id is distinct from v_old_vehicle_id then
      raise exception 'Trailer assignment changed concurrently; reload and retry';
    end if;
    if v_current.status='in_use' and (
      v_input.registration_number is distinct from v_current.registration_number
      or v_input.make is distinct from v_current.make
      or v_input.model is distinct from v_current.model
      or v_input.year is distinct from v_current.year
      or v_input.trailer_type is distinct from v_current.trailer_type
      or v_input.assigned_vehicle_id is distinct from v_current.assigned_vehicle_id
      or v_input.gross_weight_kg is distinct from v_current.gross_weight_kg
      or v_input.tare_weight_kg is distinct from v_current.tare_weight_kg
      or v_input.length_cm is distinct from v_current.length_cm
      or v_input.width_cm is distinct from v_current.width_cm
      or v_input.height_cm is distinct from v_current.height_cm
      or v_input.axle_count is distinct from v_current.axle_count
      or v_input.test_due_at is distinct from v_current.test_due_at
      or v_input.insurance_due_at is distinct from v_current.insurance_due_at
      or v_input.registration_due_at is distinct from v_current.registration_due_at
      or v_input.status is distinct from v_current.status
    ) then
      raise exception 'An in-use trailer cannot have its assignment, status, or physical/compliance profile changed';
    end if;
  else
    if v_old_vehicle_id is not null then
      raise exception 'Trailer state changed; reload and retry';
    end if;
    if v_input.status='in_use' then
      raise exception 'Trailer in-use status is managed by trip lifecycle';
    end if;
  end if;

  if v_current.id is null then
    insert into public.trailers (
      id,fleet_id,registration_number,make,model,year,trailer_type,assigned_vehicle_id,
      gross_weight_kg,tare_weight_kg,length_cm,width_cm,height_cm,axle_count,
      test_due_at,insurance_due_at,registration_due_at,status,notes,updated_at
    ) values (
      p_trailer_id,p_fleet_id,btrim(v_input.registration_number),v_input.make,v_input.model,
      v_input.year,v_input.trailer_type,v_input.assigned_vehicle_id,
      v_input.gross_weight_kg,v_input.tare_weight_kg,v_input.length_cm,v_input.width_cm,
      v_input.height_cm,v_input.axle_count,v_input.test_due_at,v_input.insurance_due_at,
      v_input.registration_due_at,v_input.status,v_input.notes,pg_catalog.now()
    );
  elsif v_current.status='in_use' then
    update public.trailers set notes=v_input.notes,updated_at=pg_catalog.now()
    where id=p_trailer_id and fleet_id=p_fleet_id;
  else
    if v_input.status='in_use' then
      raise exception 'Trailer in-use status is managed by trip lifecycle';
    end if;
    update public.trailers set
      registration_number=btrim(v_input.registration_number),
      make=v_input.make,model=v_input.model,year=v_input.year,trailer_type=v_input.trailer_type,
      assigned_vehicle_id=v_input.assigned_vehicle_id,gross_weight_kg=v_input.gross_weight_kg,
      tare_weight_kg=v_input.tare_weight_kg,length_cm=v_input.length_cm,width_cm=v_input.width_cm,
      height_cm=v_input.height_cm,axle_count=v_input.axle_count,test_due_at=v_input.test_due_at,
      insurance_due_at=v_input.insurance_due_at,registration_due_at=v_input.registration_due_at,
      status=v_input.status,notes=v_input.notes,updated_at=pg_catalog.now()
    where id=p_trailer_id and fleet_id=p_fleet_id;
  end if;
  return p_trailer_id;
end;
$$;

revoke all on function public.save_trailer(uuid,uuid,jsonb) from public,anon;
grant execute on function public.save_trailer(uuid,uuid,jsonb) to authenticated;

-- Remove the bypass only after the UI has switched to save_trailer above.
revoke insert,update on public.trailers from authenticated;

commit;
