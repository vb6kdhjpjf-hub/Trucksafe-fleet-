# Enterprise import implementation gap audit — 28 December 2026

Status: source and migration inventory on `security/clamav-ui-cutover-live-2026-12-28`. No application code or database was changed by this audit.

## What exists today

### Browser workflow
`app/imports/page.js` is a client-side CSV preview for two datasets only: drivers and vehicles. It reads the selected file in browser memory, maps columns, validates values, checks selected identity fields against the current fleet with paginated read-only queries, and exports a review CSV. The UI explicitly says it does not upload, persist, or mutate fleet data. It supports CSV only and caps the file at 20 MiB.

### Reusable import foundation
The repository contains reusable pure modules for:
- bounded file and archive intake checks, including ZIP path traversal, symlink, duplicate-path, expansion-size and compression-ratio checks;
- manifest creation, supported dataset policies, credential-field rejection and chunk planning;
- mapping, CSV parsing, conflict preflight and job-state transition checks;
- a pure commit eligibility gate that checks owner approval, revision, checksums, row accounting, file scan status, reconciliation and delta-sync outcomes.

These modules and their unit/contract tests are valuable validation primitives. They do not themselves authenticate a request, write staged rows, or commit fleet records.

### Test database foundation
The Test-only migrations create import job, dataset, file, staging and audit tables with fleet-scoped foreign keys and least-privilege client grants. Staging is not directly readable or writable by authenticated clients. The schema is a foundation, not an operational import service.

## Confirmed missing operational path

The branch inventory contains no `app/api/*import*` route. The import page has no server upload, stage, approve, commit, reconcile, rollback or status endpoint. The migration inventory contains the foundation and FK-index migrations, but no transactional import-apply RPC. The current screen therefore cannot onboard a fleet, even though some of its pure validation building blocks and Test metadata tables exist.

Do not describe the current capability as “enterprise migration” or claim it can import 200+ trucks end-to-end. It is currently a safe preview/preflight experience.

## Required implementation sequence

1. **Secure intake service:** authenticated server endpoint validates JWT with `auth.getUser()`, resolves fleet membership/role from trusted DB state, creates a fleet-scoped job and short-lived upload intents, and never accepts caller-supplied actor/fleet authority.
2. **Malware and file validation:** accept only bounded allowlisted formats; quarantine uploads; wait for durable clean verdict and checksum; reject stale/missing scan status. The existing file-scan feature flag remains OFF until private worker hosting, legacy backfill and storage RLS cutover are complete.
3. **Server-side parsing/staging:** parse CSV/XLSX/JSON/NDJSON/approved archive formats on a worker, enforce actual decompressed byte/entry limits, reject credentials, normalize records, and persist bounded idempotent chunks. Do not trust browser-provided row validation or counts.
4. **Relationship resolution:** resolve imported driver/vehicle/customer/job/trip/document/fuel/maintenance relationships by fleet-scoped natural keys. Do not import foreign user IDs, fleet IDs, role claims or cross-tenant target IDs.
5. **Review and approval:** expose owner-scoped job metadata and safe row-level issue summaries; require explicit approval of the exact immutable revision. Vehicle dimensions/weights and financial datasets need their designated human review.
6. **Transactional apply:** implement a database RPC or transaction worker with job row lock, expected-revision compare-and-swap, fleet authorization recheck, unique fleet/source/mapping idempotency, bounded atomic chunks, immutable audit events and all-or-nothing final cutover. For very large jobs, use resumable per-chunk idempotency and a separate guarded cutover; never label partial application complete.
7. **Reconciliation and recovery:** compare source/accepted/applied/rejected counts, relationship totals and financial totals; preserve rollback/recovery evidence; resolve unknown outcomes by querying idempotency before retrying.
8. **Scale validation:** run disposable-DB integration tests for at least 200 vehicles plus associated drivers/customers, duplicate/replay, concurrent commit, stale approval, cross-tenant denial, partial failure rollback, oversized archives and recovery after worker interruption. Add performance tests with realistic row counts before promising 200+ fleet onboarding.

## Release boundary

Keep the current preview-only screen honest until the complete server path exists. Do not grant authenticated write access to staging, enable file scanning, apply new hosted migrations, or run a customer import as a substitute for the missing worker/RPC. No Production change or paid infrastructure is authorized by this audit.
