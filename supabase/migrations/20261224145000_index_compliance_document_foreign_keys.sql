-- Cover newly introduced foreign keys so audit and document lookups remain efficient at fleet scale.
begin;
create index if not exists fleet_documents_uploaded_by_idx
  on public.fleet_compliance_documents(uploaded_by);
create index if not exists fleet_documents_verified_by_idx
  on public.fleet_compliance_documents(verified_by)
  where verified_by is not null;
create index if not exists fleet_documents_maintenance_fk_idx
  on public.fleet_compliance_documents(fleet_id,maintenance_record_id)
  where maintenance_record_id is not null;
create index if not exists fleet_document_audit_document_fk_idx
  on public.fleet_compliance_document_audit(document_id);
create index if not exists fleet_document_audit_actor_fk_idx
  on public.fleet_compliance_document_audit(actor_id)
  where actor_id is not null;
commit;
