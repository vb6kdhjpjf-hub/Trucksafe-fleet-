-- Test-only hardening: identity sequences should not be callable by browser roles.
-- Table privileges and RLS remain the primary row boundary; sequence ACLs are
-- independently restricted to trusted database roles.
revoke all privileges on sequence
  public.enterprise_import_staging_id_seq,
  public.enterprise_import_audit_events_id_seq
from public, anon, authenticated;
