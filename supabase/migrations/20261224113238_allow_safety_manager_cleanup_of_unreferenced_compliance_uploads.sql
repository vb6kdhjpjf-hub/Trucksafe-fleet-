-- Allow safety managers to clean up an unreferenced upload when its metadata insert fails.
-- Referenced compliance files remain immutable and cannot be deleted through this policy.
begin;
drop policy if exists fleet_compliance_documents_delete_unreferenced on storage.objects;
create policy fleet_compliance_documents_delete_unreferenced
on storage.objects
for delete
to authenticated
using (
  bucket_id='fleet-compliance-documents'
  and private.has_fleet_role(
    (storage.foldername(name))[1]::uuid,
    array['owner','fleet_manager','safety_manager']::text[]
  )
  and not exists (
    select 1
    from public.fleet_compliance_documents d
    where d.file_path=objects.name
  )
);
commit;
