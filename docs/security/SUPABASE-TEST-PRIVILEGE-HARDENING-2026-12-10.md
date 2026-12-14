# Supabase Test privilege hardening — 2026-12-10

Scope: Test project only. No Production changes, no data rows modified, no deployment or PR merge.

## Applied

Migration `revoke_authenticated_truncate`:
```sql
REVOKE TRUNCATE ON ALL TABLES IN SCHEMA public FROM authenticated;
```

Migration `harden_postgres_default_table_grants`:
```sql
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE SELECT, INSERT, UPDATE, DELETE ON TABLES FROM authenticated;
```

Migration `remove_authenticated_default_non_dml_table_privileges`:
```sql
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLES FROM authenticated;
REVOKE REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM authenticated;
```

Migration `remove_authenticated_maintain_privilege`:
```sql
REVOKE MAINTAIN ON ALL TABLES IN SCHEMA public FROM authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE MAINTAIN ON TABLES FROM authenticated;
```

## Verification

Post-change read-only privilege query returned zero public tables where authenticated retained any of:
- TRUNCATE
- REFERENCES
- TRIGGER
- MAINTAIN

Post-change postgres-owned default privileges no longer grant authenticated table DML, TRUNCATE, REFERENCES, TRIGGER, or MAINTAIN. Existing row-level policies and SELECT/DML paths were intentionally preserved.

## Limitation requiring privileged follow-up

The separate default-privilege ACL for role `supabase_admin` still includes broad grants to anon/authenticated/service_role. Attempting to alter that role's defaults through the connected SQL migration runner failed with PostgreSQL `42501 permission denied to change default privileges`. No workaround or escalation was attempted. An authorized database owner/admin should review and tighten that creator-role default ACL; until then, newly created objects by that role may inherit grants.

## Remaining security review

Supabase Security Advisor still reports 11 authenticated-callable SECURITY DEFINER overloads/functions and leaked-password protection disabled. The reviewed functions have empty search_path configuration; the primary mutation functions checked include auth.uid() and fleet-role validation, and the legacy complete_delivery_document overload delegates to the newer guarded overload. Do not blanket-revoke EXECUTE: that would break intended RPC workflows. Continue function-by-function audit and enable breached-password protection through Auth settings after appropriate approval/testing.
