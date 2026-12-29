# Enterprise inline CSV staging — 29 December 2026

## Scope implemented

Draft PR #103 adds a server-side staging path for the existing Drivers and Vehicles CSV preview. It deliberately stops before changing fleet business records.

- Only a fleet owner can create, stage or finalize an import job. Authorization is checked in the API route and again in every SECURITY DEFINER RPC.
- The browser parses the selected CSV and sends only normalized row chunks (maximum 250 rows per request). The raw source file is not uploaded or persisted.
- The browser computes a SHA-256 source fingerprint; the server computes mapping and schema fingerprints. These are audit metadata, not a claim that the server independently re-parsed the original file.
- The database revalidates normalized records against strict field allowlists, types, lengths and numeric/date ranges. It checks existing fleet identities and duplicates across staged chunks.
- Each staged row receives a server-computed SHA-256 hash. Chunk replay is idempotent when the same chunk ID and payload are retried; changed payload under the same ID is rejected.
- Job revision locking serializes chunks. Finalization requires the staged row count to equal the declared source row count and sets the job to ready or needs_review.
- Audit events record job creation, chunk staging and finalization.
- The staging RPCs write only to enterprise_import_jobs, enterprise_import_datasets, enterprise_import_staging and enterprise_import_audit_events. They do not insert or update drivers, vehicles, tasks, shipments or trips.

## Safety and review behavior

- Driver rows with missing/expired licence identity details are marked review_required; invalid required fields are rejected.
- Vehicle rows are always marked for review because a CSV cannot attest registration evidence. Missing dimensions/weights are also flagged. No vehicle is marked registration-verified by import.
- Duplicate driver licence numbers or vehicle registration numbers in the fleet or within the same import are flagged for review.
- The import UI explains that a saved draft does not create or update fleet records. Vehicle registration evidence and safety profile must be verified before a vehicle is activated for operations.

## Limits

- Inline CSV only; up to 5,000 rows per dataset.
- API requests are bounded to 4 MiB and staged in 250-row chunks.
- Drivers and Vehicles only in this first server-staging increment.
- No raw file storage, XLS/XLSX support, archive intake, malware scanning or attachment ingestion. Those require the separately gated scanner/storage work.
- No owner approval RPC, conflict-resolution workflow, transactional business-record commit, reconciliation, rollback, or import-job history/status screen yet. A ready staging state is not permission to apply records.
- The source checksum is client-computed metadata because the raw CSV is intentionally not sent to or stored by the server. The server independently validates every normalized row and computes per-row hashes.

## Validation performed before Test application

- The migration was syntax-preflighted inside a transaction and rolled back.
- Runtime smoke transactions created jobs, staged driver and vehicle rows, finalized them, and then rolled back.
- Verified outcomes included: valid driver row accepted; missing required driver data rejected; duplicate licence number flagged across rows; complete vehicle profile still review-gated for registration evidence; invalid empty/gross-weight relationship rejected.
- Chunk retry returned the same revision with idempotent_replay=true; finalize retry returned the same terminal staging result.
- These smoke tests did not persist import jobs, staging rows or business-record changes.
- CI must pass before applying this migration to Supabase Test. No Production schema, data, merge or deployment is authorized.
