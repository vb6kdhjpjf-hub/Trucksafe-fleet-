-- Trip-start RPCs transition the vehicle to on_trip immediately before inserting the trip.
-- Keep availability validation in those RPCs; this trigger validates the compliance evidence only.
begin;
create or replace function public.enforce_trip_compliance_documents()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := (pg_catalog.now() at time zone 'Asia/Jerusalem')::date;
  v_vehicle public.vehicles%rowtype;
  v_driver public.drivers%rowtype;
  v_trailer_count integer;
begin
  if new.status is distinct from 'active' then return new; end if;
  if auth.uid() is null or not private.is_fleet_member(new.fleet_id) then
    raise exception 'Only an authenticated active fleet member may start a trip';
  end if;

  select v.* into v_vehicle from public.vehicles v
  where v.id=new.vehicle_id and v.fleet_id=new.fleet_id;
  if not found then raise exception 'Vehicle is not registered in this fleet'; end if;

  select d.* into v_driver from public.drivers d
  where d.id=new.driver_id and d.fleet_id=new.fleet_id;
  if not found then raise exception 'Driver is not registered in this fleet'; end if;

  if v_driver.status<>'active' or v_driver.license_expires_at is null
     or v_driver.license_expires_at<v_today
     or nullif(btrim(v_driver.license_class),'') is null then
    raise exception 'Driver licence is inactive, expired, or missing its class/expiry details';
  end if;

  if not exists (
    select 1 from public.fleet_compliance_documents d
    join storage.objects o on o.bucket_id='fleet-compliance-documents' and o.name=d.file_path
      and coalesce(o.is_delete_marker,false)=false and o.archived_at is null
    where d.fleet_id=new.fleet_id and d.entity_type='driver' and d.driver_id=new.driver_id
      and d.document_type='driver_license' and d.verification_status='verified'
      and d.archived_at is null and d.expires_at=v_driver.license_expires_at
      and d.expires_at>=v_today and d.verified_by is not null and d.verified_at is not null
  ) then
    raise exception 'A current verified driver licence document is required before starting a trip';
  end if;

  if v_vehicle.test_due_at is null or v_vehicle.insurance_due_at is null
     or v_vehicle.registration_due_at is null
     or v_vehicle.test_due_at<v_today or v_vehicle.insurance_due_at<v_today
     or v_vehicle.registration_due_at<v_today then
    raise exception 'Vehicle status or legal document expiry dates are not valid for a trip';
  end if;

  if v_vehicle.registration_verification_status is distinct from 'verified'
     or v_vehicle.registration_document_path is null
     or v_vehicle.registration_document_path not like new.fleet_id::text||'/'||new.vehicle_id::text||'/%'
     or not exists (
       select 1 from storage.objects o
       where o.bucket_id='vehicle-registrations' and o.name=v_vehicle.registration_document_path
         and coalesce(o.is_delete_marker,false)=false and o.archived_at is null
     ) then
    raise exception 'A verified vehicle registration document must be available before starting a trip';
  end if;

  if not exists (
    select 1 from public.fleet_compliance_documents d
    join storage.objects o on o.bucket_id='fleet-compliance-documents' and o.name=d.file_path
      and coalesce(o.is_delete_marker,false)=false and o.archived_at is null
    where d.fleet_id=new.fleet_id and d.entity_type='vehicle' and d.vehicle_id=new.vehicle_id
      and d.document_type='vehicle_test' and d.verification_status='verified'
      and d.archived_at is null and d.expires_at=v_vehicle.test_due_at
      and d.expires_at>=v_today and d.verified_by is not null and d.verified_at is not null
  ) then
    raise exception 'A current verified vehicle inspection document is required before starting a trip';
  end if;

  if not exists (
    select 1 from public.fleet_compliance_documents d
    join storage.objects o on o.bucket_id='fleet-compliance-documents' and o.name=d.file_path
      and coalesce(o.is_delete_marker,false)=false and o.archived_at is null
    where d.fleet_id=new.fleet_id and d.entity_type='vehicle' and d.vehicle_id=new.vehicle_id
      and d.document_type='vehicle_insurance' and d.verification_status='verified'
      and d.archived_at is null and d.expires_at=v_vehicle.insurance_due_at
      and d.expires_at>=v_today and d.verified_by is not null and d.verified_at is not null
  ) then
    raise exception 'A current verified vehicle insurance document is required before starting a trip';
  end if;

  if v_vehicle.trailer_count>0 then
    select count(*) into v_trailer_count from public.trailers t
    where t.fleet_id=new.fleet_id and t.assigned_vehicle_id=new.vehicle_id;
    if v_trailer_count<>v_vehicle.trailer_count then
      raise exception 'The vehicle trailer count does not match registered trailer records';
    end if;

    if exists (
      select 1 from public.trailers t
      where t.fleet_id=new.fleet_id and t.assigned_vehicle_id=new.vehicle_id
        and (t.status not in ('available','assigned')
          or t.gross_weight_kg is null or t.tare_weight_kg is null
          or t.gross_weight_kg<=t.tare_weight_kg
          or t.length_cm is null or t.width_cm is null or t.height_cm is null
          or t.axle_count is null or t.test_due_at is null
          or t.insurance_due_at is null or t.registration_due_at is null
          or t.test_due_at<v_today or t.insurance_due_at<v_today or t.registration_due_at<v_today)
    ) then
      raise exception 'Trailer is unavailable or has incomplete physical data or expired legal documents';
    end if;

    if exists (
      select 1 from public.trailers t
      where t.fleet_id=new.fleet_id and t.assigned_vehicle_id=new.vehicle_id
        and (
          not exists (select 1 from public.fleet_compliance_documents d join storage.objects o
            on o.bucket_id='fleet-compliance-documents' and o.name=d.file_path
              and coalesce(o.is_delete_marker,false)=false and o.archived_at is null
            where d.fleet_id=t.fleet_id and d.entity_type='trailer' and d.trailer_id=t.id
              and d.document_type='trailer_registration' and d.verification_status='verified'
              and d.archived_at is null and d.expires_at=t.registration_due_at and d.expires_at>=v_today)
          or not exists (select 1 from public.fleet_compliance_documents d join storage.objects o
            on o.bucket_id='fleet-compliance-documents' and o.name=d.file_path
              and coalesce(o.is_delete_marker,false)=false and o.archived_at is null
            where d.fleet_id=t.fleet_id and d.entity_type='trailer' and d.trailer_id=t.id
              and d.document_type='trailer_test' and d.verification_status='verified'
              and d.archived_at is null and d.expires_at=t.test_due_at and d.expires_at>=v_today)
          or not exists (select 1 from public.fleet_compliance_documents d join storage.objects o
            on o.bucket_id='fleet-compliance-documents' and o.name=d.file_path
              and coalesce(o.is_delete_marker,false)=false and o.archived_at is null
            where d.fleet_id=t.fleet_id and d.entity_type='trailer' and d.trailer_id=t.id
              and d.document_type='trailer_insurance' and d.verification_status='verified'
              and d.archived_at is null and d.expires_at=t.insurance_due_at and d.expires_at>=v_today)
        )
    ) then
      raise exception 'Each assigned trailer requires current verified registration, inspection and insurance documents';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists enforce_trip_compliance_documents_trigger on public.trips;
create trigger enforce_trip_compliance_documents_trigger
before insert or update of status on public.trips
for each row execute function public.enforce_trip_compliance_documents();
commit;
