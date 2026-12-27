-- Defensively scope driver self-read access to the document's fleet.
-- The composite FK already prevents cross-fleet driver/document pairs; this
-- explicit predicate avoids relying on that constraint to repair an ambiguous
-- column reference in the original RLS policy.
begin;

drop policy if exists fleet_documents_read_scoped
  on public.fleet_compliance_documents;

create policy fleet_documents_read_scoped
  on public.fleet_compliance_documents
  for select
  to authenticated
  using (
    private.has_fleet_role(
      fleet_compliance_documents.fleet_id,
      array['owner','fleet_manager','safety_manager']::text[]
    )
    or (
      fleet_compliance_documents.entity_type = 'driver'
      and exists (
        select 1
        from public.drivers as driver_row
        where driver_row.id = fleet_compliance_documents.driver_id
          and driver_row.fleet_id = fleet_compliance_documents.fleet_id
          and driver_row.user_id = (select auth.uid())
      )
    )
  );

commit;
