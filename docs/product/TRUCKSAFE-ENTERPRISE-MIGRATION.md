# TruckSafe Enterprise Fleet Migration — One-Click Onboarding Blueprint

**Status:** Product and technical specification only. This document does not create import writes, change schemas, connect providers, or touch Production.
**Target customer:** Existing transport companies, including fleets with 200+ trucks and larger.
**Product promise:** A company should not have to rebuild its fleet data by hand. After a one-time secure source connection and a clear approval, it should be able to launch a guided migration with one primary action, track progress, and verify the result.

## 1. The experience we are building

The experience should feel like:

1. **Connect the source once** — choose an existing fleet/ERP/TMS/accounting system, upload a standard export bundle, or use a supported API/secure file transfer.
2. **TruckSafe scans everything** — identifies available datasets, formats, relationships, row counts, date ranges, attachments and data quality.
3. **Review one migration plan** — TruckSafe proposes mappings and reports missing fields, duplicates, conflicts, unsupported records and safety-critical values.
4. **Start migration** — one prominent “התחלת העברת הצי” action starts a resumable background job after an authorised owner confirms the plan.
5. **Watch progress** — a single progress centre shows records scanned, accepted, needing review, rejected, files transferred, last checkpoint and estimated remaining work where reliable.
6. **Verify and go live** — reconcile source and destination counts, review exceptions, confirm ownership/roles and approve cutover.

“one click” means one primary action after secure source access and an explicit review/approval. It does not mean silently copying data before the company has authorised access, reviewed mappings or approved consequential changes.

## 2. Sources to support

Build a source-adapter architecture rather than a bespoke importer for every customer.

- Standard CSV / XLSX export bundle with a documented template.
- ZIP bundle containing multiple data files and related documents, subject to strict archive safety limits.
- Supported TMS / ERP / fleet platforms through documented APIs and customer-authorised OAuth/API credentials.
- SFTP or managed secure file transfer for enterprise customers.
- Database export / backup only through a specifically designed, reviewed adapter; never ask customers to expose a production database publicly.

Do not advertise a connector as supported until it has been implemented, tested against representative customer exports, documented and contractually permitted. Keep source credentials encrypted server-side, least-privileged and revocable.

## 3. Migration coverage

The canonical TruckSafe data model should support mapping of the following datasets when the source contains them:

| Domain | Examples | Import treatment |
|---|---|---|
| Organisation | company details, branches, depots, business units | map to one tenant and controlled sub-entities |
| Fleet | trucks, trailers, special equipment, registration, dimensions, weights, axle data | preserve source identifiers; safety-critical attributes require documentary verification |
| People | drivers, dispatchers, mechanics, finance/admin users | import profiles and employment metadata only; never import passwords or authentication secrets |
| Compliance | licences, vehicle tests, insurance, permits, expiry dates | preserve document provenance and verification status; do not treat imported values as verified |
| Customers | customer master data, contacts, billing references | deduplicate and preserve source IDs |
| Work | orders, quotes, jobs, assignments, stops, schedules | retain status history and source references where available |
| Trips | historical trips, routes, timestamps, odometer, distance | preserve source timezone, units and precision; do not invent missing GPS traces |
| Delivery | proof of delivery, signatures, photos, documents, exceptions | transfer attachments securely and preserve linkage, timestamps and provenance |
| Fuel | fuel cards, transactions, litres, unit price, receipts, odometer | preserve source/card identifiers and verification state; deduplicate carefully |
| Costs | tolls, repairs, tyres, wages/driver cost, subcontracting, expenses | preserve currency, tax treatment, date, source and allocation basis |
| Maintenance | work orders, service schedules, defects, repair history, downtime | retain historical status and source evidence |
| Finance | invoices, bills, payments, balances, credit notes | import only with explicit mapping, currency/tax validation and reconciliation; accounting system remains source of truth until cutover |
| Documents | registration, licences, insurance, invoices, contracts, attachments | virus scan, type validation, access controls, metadata and retention policy |
| Reference data | depots, vehicle types, cost centres, job types, status codes | map to controlled TruckSafe dictionaries |

The migration report must clearly distinguish **imported**, **verified**, **inferred**, **missing**, **rejected** and **requires review**. Imported data is not automatically accurate or legally verified.

## 4. Large-fleet performance: 200+ vehicles and beyond

Do not process a large migration inside a browser request or a single database transaction.

- Create a durable migration job with tenant ID, initiating user, source adapter, schema version, manifest and immutable job ID.
- Upload large files directly to private object storage using short-lived signed URLs; enforce size, file-count, archive expansion and content-type limits.
- Scan and parse asynchronously in bounded chunks. Use background workers/queues, checkpoints, retry with backoff and idempotency keys.
- Support pause, resume, safe retry and cancellation before cutover.
- Apply per-tenant concurrency and resource quotas so one large customer cannot degrade other fleets.
- Use bulk upsert/staging tables and indexed source-identity lookups; avoid one network request per row.
- Separate staging from live operational tables. No partially imported fleet should appear as live data.
- Maintain a migration manifest with per-dataset counts, checksums where practical, source file IDs and processing status.
- Provide operational observability: throughput, queue age, failure categories, retries and worker health without exposing customer data in logs.
- Test with realistic datasets well beyond 200 trucks, including tens of thousands of trips and large document collections. Set service-level targets only after load tests.

## 5. Mapping, identity and data quality

- Auto-detect columns, languages, date formats, decimal separators, currencies, units and common source-system labels.
- Show proposed mappings in one consolidated review, not dozens of repeated dialogs.
- Preserve original source values and identifiers in a restricted migration ledger.
- Use stable source keys plus tenant-scoped identity constraints; never deduplicate solely by a person's name.
- Detect duplicates within the source and against the destination; present merge / keep-separate / skip choices with evidence.
- Normalize registration numbers and licence identifiers carefully without discarding the original value.
- Validate foreign-key relationships, missing parents, orphaned trips, invalid dates, impossible odometer sequences and inconsistent totals.
- Preserve source timezone and currency; never silently convert without recording the rate, date and method.
- Safety-critical vehicle dimensions, weights, axle configuration, licence class and compliance documents require a review/verification workflow.
- If a value cannot be safely mapped, quarantine it for review rather than guessing.

## 6. Security, privacy and enterprise controls

- Strict tenant isolation at every storage, worker, API and database layer; tenant ID must come from verified server-side membership, never from a client-supplied arbitrary field.
- Explicit owner-authorised scope, purpose and source access; least privilege and revocable credentials.
- Encrypt data in transit and at rest; use managed secrets and key rotation.
- Private object storage, malware scanning, archive traversal protection, decompression-bomb protection and strict file validation.
- No passwords, session tokens, API secrets or authentication-provider credentials in imports.
- Role-based access to migration plans, source files, exceptions and reports.
- Immutable audit trail for who connected the source, approved mappings, started/cancelled migration, resolved conflicts and approved cutover.
- Data-processing agreement, retention/deletion policy, subprocessor disclosure and customer export path before enterprise launch.
- Redact personal and financial values from application logs and telemetry.
- Support legal hold and customer-requested deletion according to applicable law and contract.
- Independent threat model and security review before enabling production enterprise migrations.

## 7. Safe cutover and rollback

1. **Discover:** scan source and produce inventory; no live writes.
2. **Stage:** copy and normalize into isolated staging; source remains authoritative.
3. **Validate:** reconcile counts, relationships, financial totals, date ranges and document checksums.
4. **Review:** customer resolves exceptions and confirms sensitive/safety-critical data.
5. **Delta sync:** for sources that keep changing, capture changes since the initial snapshot and reconcile them before cutover.
6. **Freeze window:** agree on a source-system write freeze or a reliable delta mechanism; never assume the source stopped changing.
7. **Cutover:** owner approves activation; switch the tenant to TruckSafe only after acceptance checks.
8. **Observe:** heightened monitoring and support window; retain source references and migration evidence.
9. **Rollback:** a documented, tested rollback plan must restore the previous operating path without deleting the source system. Reversing an import must be scoped to that migration job and must not erase legitimate post-migration activity.

Never overwrite a live customer record merely because a source export contains an older value. Conflict policy must be explicit per dataset and field.

## 8. Migration completion report

Every migration ends with a downloadable and in-app report:

- Source and destination, migration ID, start/end time and schema version.
- Counts by dataset: discovered, imported, skipped, rejected, merged and awaiting review.
- Financial reconciliation totals by currency and period, where supported.
- Document counts and integrity-check results.
- Missing or unsupported fields and all unresolved exceptions.
- Duplicate and conflict decisions.
- Data freshness and last delta-sync timestamp.
- Acceptance checklist and owner approval.
- Exportable exception file and audit reference.

Do not show a green “100% complete” badge while unresolved critical exceptions remain. Use explicit states such as “העברה הושלמה — נדרשת בדיקה” and “מוכן לאישור הפעלה”.

## 9. Acceptance tests before enterprise launch

- A 200-truck fleet can complete discovery, staging, validation and cutover without browser timeouts.
- Larger synthetic datasets can be resumed after worker restart without duplicate rows or lost records.
- Re-running the same import is idempotent.
- Two tenants importing concurrently cannot read or alter one another's data.
- A driver, dispatcher or finance user cannot start or approve a fleet-wide migration without the required permission.
- Invalid archive, malware, path traversal, oversized files and decompression bombs are rejected safely.
- Duplicate identities, missing relationships, bad units, timezone differences and financial rounding are surfaced.
- Reconciliation totals match source within explicitly documented tolerances.
- Cancellation and rollback are tested, including failure halfway through each dataset.
- Mobile and desktop progress views remain clear and usable.
- A real customer pilot is accepted by the customer owner before general availability.

## 10. Commercial onboarding

For 200+ truck fleets, migration is part of the enterprise product, not a hidden technical chore.

- Offer a guided pre-migration assessment and compatibility report.
- Provide a named migration owner / support channel for enterprise pilots.
- Agree scope, data responsibilities, cutover window, retention and acceptance criteria in writing.
- Make migration pricing transparent: standard self-service for supported formats; paid assisted migration for custom legacy systems or data cleansing.
- Measure time-to-first-operational-value, migration success rate, exception rate, support hours and 30-day active fleet usage.
- Never promise “all data, one click” until the specific source connector and dataset coverage have been verified.

## 11. Current implementation gap — important

The existing `/imports` page is only a read-only CSV preview for **drivers and vehicles**. It accepts CSV files up to 20 MB, maps a limited field set, checks some row validation and identity conflicts, and explicitly does not write imported records. It does not yet provide multi-file bundles, XLSX, documents, trips, customers, fuel, maintenance, finance, asynchronous jobs, progress/resume, cutover or rollback.

This is a useful starting point for field-mapping logic, not an enterprise migration capability. Do not present it to a 200+ truck customer as a one-click migration solution.

## 12. Recommended build sequence

1. Canonical migration manifest and source-identity model; inventory existing schema and tenant constraints.
2. Server-side migration job lifecycle, staging model, audit events and private file intake.
3. Hardened CSV/XLSX bundle discovery and unified mapping/validation review.
4. Drivers and vehicles end-to-end in staging, with idempotency, reconciliation and tested rollback.
5. Customers, jobs, trips, delivery evidence and maintenance.
6. Fuel, costs, invoices and accounting reconciliation with explicit financial acceptance.
7. Document migration, supported TMS/ERP adapters and delta sync.
8. 200+ fleet load testing, independent security review and supervised customer pilot.
9. One-primary-action launch UX only after the entire approved plan is validated.

**Product principle:** The customer should experience one simple migration action. TruckSafe must do the hard work—discovery, mapping, validation, safe transfer, reconciliation and recovery—behind the scenes.
