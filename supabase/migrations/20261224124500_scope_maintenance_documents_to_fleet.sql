-- Tighten maintenance-document tenant integrity with a fleet-scoped composite FK.
begin;
alter table public.fleet_compliance_documents
  drop constraint if exists fleet_compliance_documents_maintenance_record_id_fkey;
alter table public.fleet_compliance_documents
  add constraint fleet_documents_maintenance_same_fleet_fkey
  foreign key (fleet_id,maintenance_record_id)
  references public.maintenance_records(fleet_id,id)
  on delete restrict;
commit;
