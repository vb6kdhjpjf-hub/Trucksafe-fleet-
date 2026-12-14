# Enterprise import foundation — Test rollout record (2026-12-14)

## Change performed
With explicit user approval, applied Supabase migration `enterprise_import_foundation_test_only` to the **Test** project only (`yxxrgblpqzhnnyojbwcr`). Matching source migration is committed on the product branch.

Created:
- `enterprise_import_jobs`
- `enterprise_import_datasets`
- `enterprise_import_files`
- `enterprise_import_staging`
- `enterprise_import_audit_events`

## Verified immediately after migration
- All five base tables have RLS enabled.
- Authenticated has SELECT only on jobs, datasets, files metadata, and audit events; no INSERT/UPDATE/DELETE grants.
- Staging has no authenticated table grant and no client-facing policy.
- Owner-only SELECT policies exist for the four metadata/audit tables.
- Migration appears in Supabase Test migration history as version `20261214061347`.
- No rows were imported, no Storage bucket or signed-upload flow was created, no worker/RPC/API was enabled, and no Production project was touched.

## Important limitations
- This is a schema foundation, not a functional import system.
- No authenticated two-fleet negative test was run yet because there are no new API routes and no disposable fleet/JWT fixtures provisioned.
- Table grants for trusted worker/service operations need a deliberate later design; do not assume this foundation enables writes.
- The hosted migration is Test-only. Production deployment remains explicitly out of scope.

## Next safe engineering sequence
1. Unit/integration tests for schema contract, FK tenant consistency and RLS with disposable two-tenant JWT fixtures.
2. Server-only job create/read endpoints with membership-derived fleet ID and revision CAS.
3. Audit write path and controlled worker role.
4. Private upload quarantine, malware scan, object lifecycle and signed URLs.
5. Durable worker and idempotent staging/apply; no cutover until reconciliation and owner approval.
