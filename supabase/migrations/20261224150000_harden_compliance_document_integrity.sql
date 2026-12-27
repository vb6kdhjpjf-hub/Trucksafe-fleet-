-- Tighten metadata, type/entity binding and storage-object integrity for fleet compliance records.
begin;
alter table public.trailers
  add constraint trailers_registration_nonempty check (length(btrim(registration_number)) between 1 and 32),
  add constraint trailers_type_allowed check (trailer_type in ('general','flatbed','refrigerated','low_loader','tanker','container','other')),
  add constraint trailers_tare_not_over_gross check (gross_weight_kg is null or tare_weight_kg is null or tare_weight_kg<=gross_weight_kg);
create unique index if not exists trailers_fleet_registration_ci_uidx
  on public.trailers(fleet_id,upper(btrim(registration_number)));

alter table public.fleet_compliance_documents
  add constraint fleet_documents_type_matches_entity check (
    document_type='other' or
    (entity_type='vehicle' and document_type in ('vehicle_registration','vehicle_test','vehicle_insurance')) or
    (entity_type='driver' and document_type in ('driver_license','driver_permit','driver_medical_certificate')) or
    (entity_type='trailer' and document_type in ('trailer_registration','trailer_test','trailer_insurance')) or
    (entity_type='maintenance' and document_type in ('maintenance_invoice','maintenance_warranty')) or
    (entity_type='equipment' and document_type in ('equipment_manual','equipment_certificate'))
  ),
  add constraint fleet_documents_required_expiry check (
    document_type not in ('vehicle_test','vehicle_insurance','vehicle_registration','driver_license','driver_permit','driver_medical_certificate','trailer_registration','trailer_test','trailer_insurance')
    or expires_at is not null
  ),
  add constraint fleet_documents_metadata_bounds check (
    length(btrim(title)) between 1 and 160 and
    length(btrim(original_filename)) between 1 and 255 and
    mime_type in ('application/pdf','image/jpeg','image/png','image/webp') and
    (document_number is null or length(document_number)<=128) and
    (verification_note is null or length(verification_note)<=1000) and
    (rejection_reason is null or length(rejection_reason)<=1000)
  );

create or replace function public.audit_fleet_compliance_document()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_event text;
  v_details jsonb;
  v_entity_id uuid;
  v_object_size bigint;
  v_object_mime text;
begin
  if v_actor is null or not private.has_fleet_role(new.fleet_id,array['owner','fleet_manager','safety_manager']) then
    raise exception 'Only authorized fleet compliance reviewers may change document records';
  end if;
  if tg_op='INSERT' then
    v_entity_id := coalesce(new.vehicle_id,new.driver_id,new.trailer_id,new.maintenance_record_id);
    if array_length(string_to_array(new.file_path,'/'),1)<>5
       or split_part(new.file_path,'/',1)<>new.fleet_id::text
       or split_part(new.file_path,'/',2)<>new.entity_type
       or split_part(new.file_path,'/',3)<>v_entity_id::text
       or split_part(new.file_path,'/',4)<>new.id::text
       or nullif(split_part(new.file_path,'/',5),'') is null
       or new.file_path like '%..%' then
      raise exception 'Document storage path must be bound to its fleet, entity and document identifiers';
    end if;
    select nullif(o.metadata->>'size','')::bigint,o.metadata->>'mimetype'
      into v_object_size,v_object_mime
    from storage.objects o
    where o.bucket_id='fleet-compliance-documents' and o.name=new.file_path;
    if not found or v_object_size is distinct from new.file_size_bytes
       or v_object_mime is distinct from new.mime_type then
      raise exception 'Stored document object, MIME type and byte size must match the document record';
    end if;
    v_event := 'uploaded';
    v_details := jsonb_build_object('document_type',new.document_type,'entity_type',new.entity_type,'verification_status',new.verification_status);
  else
    if old.fleet_id is distinct from new.fleet_id or old.file_path is distinct from new.file_path
       or old.entity_type is distinct from new.entity_type
       or old.vehicle_id is distinct from new.vehicle_id
       or old.driver_id is distinct from new.driver_id
       or old.trailer_id is distinct from new.trailer_id
       or old.maintenance_record_id is distinct from new.maintenance_record_id then
      raise exception 'Document ownership and storage path are immutable';
    end if;
    v_event := case
      when old.verification_status is distinct from new.verification_status and new.verification_status='verified' then 'verified'
      when old.verification_status is distinct from new.verification_status and new.verification_status='rejected' then 'rejected'
      when old.archived_at is null and new.archived_at is not null then 'archived'
      else 'metadata_updated'
    end;
    v_details := jsonb_build_object(
      'document_type',new.document_type,
      'verification_status',new.verification_status,
      'previous_verification_status',old.verification_status,
      'expires_at',new.expires_at
    );
  end if;
  insert into public.fleet_compliance_document_audit(fleet_id,document_id,event_type,actor_id,details)
  values(new.fleet_id,new.id,v_event,v_actor,v_details);
  return new;
end;
$$;

revoke all on function public.audit_fleet_compliance_document() from public,anon,authenticated;
drop trigger if exists fleet_compliance_document_audit_trigger on public.fleet_compliance_documents;
create trigger fleet_compliance_document_audit_trigger
after insert or update on public.fleet_compliance_documents
for each row execute function public.audit_fleet_compliance_document();
commit;
