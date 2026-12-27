begin;

drop policy if exists fleet_documents_read_scoped on public.fleet_compliance_documents;

create policy fleet_documents_read_scoped
on public.fleet_compliance_documents
for select
to authenticated
using (
  private.has_fleet_role(
    public.fleet_compliance_documents.fleet_id,
    array['owner','fleet_manager','safety_manager']::text[]
  )
  or (
    public.fleet_compliance_documents.entity_type = 'driver'
    and public.fleet_compliance_documents.archived_at is null
    and public.fleet_compliance_documents.driver_id is not null
    and private.is_fleet_member(public.fleet_compliance_documents.fleet_id)
    and exists (
      select 1
      from public.drivers d
      where d.id = public.fleet_compliance_documents.driver_id
        and d.fleet_id = public.fleet_compliance_documents.fleet_id
        and d.user_id = (select auth.uid())
    )
  )
);

commit;
