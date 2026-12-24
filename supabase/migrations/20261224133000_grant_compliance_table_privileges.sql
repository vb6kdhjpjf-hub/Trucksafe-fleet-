-- Explicit least-privilege table grants for the new compliance tables.
-- RLS remains the authorization boundary; no DELETE/TRUNCATE/REFERENCES/trigger privileges.
begin;
grant select,insert,update on public.trailers to authenticated;
grant select,insert,update on public.fleet_compliance_documents to authenticated;
grant select on public.fleet_compliance_document_audit to authenticated;
drop policy if exists trailers_delete_managers on public.trailers;
commit;
