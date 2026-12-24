-- Permit verification of non-expiring documents (e.g. manuals and invoices),
-- while still requiring valid expiry dates for regulated licences and insurance/test evidence.
begin;
create or replace function public.sync_verified_compliance_document_expiry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := (pg_catalog.now() at time zone 'Asia/Jerusalem')::date;
begin
  if new.verification_status <> 'verified'
     or old.verification_status is not distinct from new.verification_status then
    return new;
  end if;
  if (new.document_type in ('vehicle_test','vehicle_insurance','vehicle_registration','driver_license','driver_permit','driver_medical_certificate','trailer_registration','trailer_test','trailer_insurance')
       and (new.expires_at is null or new.expires_at < v_today))
     or new.verified_by is distinct from auth.uid()
     or new.verified_at is null then
    raise exception 'A verified compliance document must have a valid expiry date and an authenticated reviewer';
  end if;

  if new.entity_type='vehicle' and new.document_type='vehicle_test' then
    update public.vehicles set test_due_at=new.expires_at,updated_at=pg_catalog.now()
    where fleet_id=new.fleet_id and id=new.vehicle_id;
  elsif new.entity_type='vehicle' and new.document_type='vehicle_insurance' then
    update public.vehicles set insurance_due_at=new.expires_at,updated_at=pg_catalog.now()
    where fleet_id=new.fleet_id and id=new.vehicle_id;
  elsif new.entity_type='vehicle' and new.document_type='vehicle_registration' then
    update public.vehicles set registration_due_at=new.expires_at,updated_at=pg_catalog.now()
    where fleet_id=new.fleet_id and id=new.vehicle_id;
  elsif new.entity_type='driver' and new.document_type='driver_license' then
    update public.drivers set license_expires_at=new.expires_at,updated_at=pg_catalog.now()
    where fleet_id=new.fleet_id and id=new.driver_id;
  elsif new.entity_type='trailer' and new.document_type='trailer_registration' then
    update public.trailers set registration_due_at=new.expires_at,updated_at=pg_catalog.now()
    where fleet_id=new.fleet_id and id=new.trailer_id;
  elsif new.entity_type='trailer' and new.document_type='trailer_test' then
    update public.trailers set test_due_at=new.expires_at,updated_at=pg_catalog.now()
    where fleet_id=new.fleet_id and id=new.trailer_id;
  elsif new.entity_type='trailer' and new.document_type='trailer_insurance' then
    update public.trailers set insurance_due_at=new.expires_at,updated_at=pg_catalog.now()
    where fleet_id=new.fleet_id and id=new.trailer_id;
  end if;
  return new;
end;
$$;

drop trigger if exists sync_verified_compliance_document_expiry_trigger on public.fleet_compliance_documents;
create trigger sync_verified_compliance_document_expiry_trigger
after update of verification_status on public.fleet_compliance_documents
for each row execute function public.sync_verified_compliance_document_expiry();
commit;
