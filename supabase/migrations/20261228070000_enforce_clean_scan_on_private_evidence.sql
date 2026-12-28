-- Apply only after all valid legacy evidence has a clean scan job.
-- These ALTER POLICY statements preserve the existing tenant/role checks and add
-- a mandatory clean-scan requirement. Do not replace them with a separate
-- permissive SELECT policy: permissive policies are OR-combined.

alter policy vehicle_registrations_manager_read on storage.objects
using (
 bucket_id='vehicle-registrations'
 and array_length(storage.foldername(name),1)=2
 and case
  when ((storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    and (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
  then private.has_fleet_role(((storage.foldername(name))[1])::uuid,array['owner','fleet_manager']::text[])
  else false
 end
 and private.file_scan_is_clean(bucket_id,name)
);

alter policy fleet_compliance_documents_read on storage.objects
using (
 bucket_id='fleet-compliance-documents'
 and exists (
  select 1 from public.fleet_compliance_documents d
  where d.file_path=objects.name
   and d.archived_at is null
   and (
    private.has_fleet_role(d.fleet_id,array['owner','fleet_manager','safety_manager']::text[])
    or (d.entity_type='driver' and d.driver_id is not null
      and private.is_active_assigned_fleet_driver(d.fleet_id,d.driver_id))
   )
 )
 and private.file_scan_is_clean(bucket_id,name)
);

alter policy incident_photos_member_read on storage.objects
using (
 bucket_id='incident-photos'
 and exists (select 1 from public.incidents i where i.photo_path=objects.name)
 and private.file_scan_is_clean(bucket_id,name)
);

alter policy delivery_proof_objects_read_scoped on storage.objects
using (
 bucket_id='delivery-proof-private'
 and cardinality(string_to_array(name,'/'))=4
 and exists (
  select 1 from public.shipments s
  where s.id::text=split_part(objects.name,'/',2)
   and s.fleet_id::text=split_part(objects.name,'/',1)
   and split_part(objects.name,'/',3) in (
    select st.id::text from public.shipment_stops st
    where st.shipment_id=s.id and st.fleet_id=s.fleet_id
   )
   and (
    private.has_fleet_role(s.fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
    or private.is_active_assigned_fleet_driver(s.fleet_id,s.assigned_driver_id)
   )
 )
 and private.file_scan_is_clean(bucket_id,name)
);

-- All new final evidence objects must be written by the trusted worker after a
-- clean verdict. Clients upload only to the private quarantine bucket.
drop policy if exists vehicle_registrations_manager_upload on storage.objects;
drop policy if exists fleet_compliance_documents_upload on storage.objects;
drop policy if exists incident_photos_member_upload on storage.objects;
drop policy if exists delivery_proof_objects_upload_scoped on storage.objects;
