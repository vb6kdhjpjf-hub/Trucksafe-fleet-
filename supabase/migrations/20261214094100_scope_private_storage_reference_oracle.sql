-- Prevent authenticated fleet members from probing referenced storage paths in other tenants.
-- The helper is consumed by Storage DELETE policies; retain its EXECUTE grant for those policies,
-- but return no cross-fleet reference signal to callers outside the object's owning fleet.
create or replace function private.storage_object_is_referenced(p_bucket_id text, p_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_folder text[];
  v_fleet_id uuid;
begin
  if p_bucket_id not in ('vehicle-registrations', 'incident-photos')
     or p_name is null
     or length(p_name) = 0 then
    return false;
  end if;

  v_folder := storage.foldername(p_name);
  if v_folder is null or array_length(v_folder, 1) < 1
     or v_folder[1] !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;

  v_fleet_id := v_folder[1]::uuid;
  if not private.is_fleet_member(v_fleet_id) then
    return false;
  end if;

  return case p_bucket_id
    when 'vehicle-registrations' then
      exists (select 1 from public.vehicles v where v.fleet_id = v_fleet_id and v.registration_document_path = p_name)
      or exists (select 1 from public.vehicle_special_equipment e where e.fleet_id = v_fleet_id and e.lifting_chart_document_path = p_name)
      or exists (select 1 from public.vehicle_special_equipment e where e.fleet_id = v_fleet_id and e.operating_manual_document_path = p_name)
    when 'incident-photos' then
      exists (select 1 from public.incidents i where i.fleet_id = v_fleet_id and i.photo_path = p_name)
    else false
  end;
end;
$function$;
