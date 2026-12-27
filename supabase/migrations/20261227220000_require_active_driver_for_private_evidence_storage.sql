begin;

-- Storage policies are independent from table RLS. Keep them aligned with the
-- active-driver rule so deactivated drivers cannot read, upload, or delete
-- private evidence merely because a fleet_members row remains present.

drop policy if exists fleet_compliance_documents_read on storage.objects;
create policy fleet_compliance_documents_read
on storage.objects for select to authenticated
using (
  bucket_id='fleet-compliance-documents'
  and exists (
    select 1
    from public.fleet_compliance_documents d
    where d.file_path=objects.name
      and d.archived_at is null
      and (
        private.has_fleet_role(d.fleet_id,array['owner','fleet_manager','safety_manager']::text[])
        or (
          d.entity_type='driver'
          and d.driver_id is not null
          and private.is_active_assigned_fleet_driver(d.fleet_id,d.driver_id)
        )
      )
  )
);

drop policy if exists incident_photos_member_upload on storage.objects;
create policy incident_photos_member_upload
on storage.objects for insert to authenticated
with check (
  bucket_id='incident-photos'
  and case
    when array_length(storage.foldername(name),1)>=1
     and (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    then (
      private.has_fleet_role(
        ((storage.foldername(name))[1])::uuid,
        array['owner','fleet_manager','dispatcher','safety_manager']::text[]
      )
      or exists (
        select 1 from public.drivers d
        where d.fleet_id=((storage.foldername(name))[1])::uuid
          and private.is_active_assigned_fleet_driver(d.fleet_id,d.id)
      )
    )
    else false
  end
);

drop policy if exists incident_photos_member_delete_own on storage.objects;
create policy incident_photos_member_delete_own
on storage.objects for delete to authenticated
using (
  bucket_id='incident-photos'
  and owner=(select auth.uid())
  and not private.storage_object_is_referenced(bucket_id,name)
  and case
    when array_length(storage.foldername(name),1)>=1
     and (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    then (
      private.has_fleet_role(
        ((storage.foldername(name))[1])::uuid,
        array['owner','fleet_manager','dispatcher','safety_manager']::text[]
      )
      or exists (
        select 1 from public.drivers d
        where d.fleet_id=((storage.foldername(name))[1])::uuid
          and private.is_active_assigned_fleet_driver(d.fleet_id,d.id)
      )
    )
    else false
  end
);

commit;
