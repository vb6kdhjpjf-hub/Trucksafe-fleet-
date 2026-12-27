-- Compliance file objects and their identity metadata are immutable after upload.
-- Review and archive actions may change only review state and timestamps.
begin;

create or replace function public.guard_fleet_compliance_document_immutable_metadata()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id is distinct from old.id
     or new.fleet_id is distinct from old.fleet_id
     or new.entity_type is distinct from old.entity_type
     or new.vehicle_id is distinct from old.vehicle_id
     or new.driver_id is distinct from old.driver_id
     or new.trailer_id is distinct from old.trailer_id
     or new.maintenance_record_id is distinct from old.maintenance_record_id
     or new.document_type is distinct from old.document_type
     or new.title is distinct from old.title
     or new.file_path is distinct from old.file_path
     or new.original_filename is distinct from old.original_filename
     or new.mime_type is distinct from old.mime_type
     or new.file_size_bytes is distinct from old.file_size_bytes
     or new.document_number is distinct from old.document_number
     or new.issued_at is distinct from old.issued_at
     or new.expires_at is distinct from old.expires_at
     or new.uploaded_by is distinct from old.uploaded_by
     or new.uploaded_at is distinct from old.uploaded_at then
    raise exception 'Compliance document identity and file metadata are immutable after upload';
  end if;

  if old.archived_at is not null and new.archived_at is distinct from old.archived_at then
    raise exception 'Archived compliance documents cannot be restored or re-archived';
  end if;

  return new;
end;
$$;

revoke all on function public.guard_fleet_compliance_document_immutable_metadata() from public,anon,authenticated;
drop trigger if exists guard_fleet_compliance_document_immutable_metadata_trigger
  on public.fleet_compliance_documents;
create trigger guard_fleet_compliance_document_immutable_metadata_trigger
before update on public.fleet_compliance_documents
for each row execute function public.guard_fleet_compliance_document_immutable_metadata();

commit;
