# TruckSafe malware-scanning integration plan

## Current truth

The ClamAV service in the parent PR is only a private scanning API foundation. The application still uploads evidence directly from the browser to Supabase Storage. Malware scanning is **not operational** until every upload and read path below is integrated, legacy objects are backfilled, and the end-to-end security tests pass.

## Existing evidence paths found

| UI surface | Current bucket | Current behavior |
|---|---|---|
| Vehicle registration | `vehicle-registrations` | Browser uploads, then writes `vehicles.registration_document_path`; browser creates signed read URL |
| Special equipment evidence | `vehicle-registrations` | Browser uploads lifting-chart/manual files; browser creates signed read URLs |
| Fleet compliance documents | `fleet-compliance-documents` | Browser uploads before inserting the compliance row; database trigger verifies exact object path, size, and MIME |
| Safety incident photos | `incident-photos` | Browser uploads before inserting the incident row; browser creates signed read URLs |
| Delivery signatures and photos | `delivery-proof-private` | Browser uploads proof media before calling the delivery-proof RPC; the RPC verifies object existence, MIME, size, and tenant-bound path |

The existing final bucket names and object-path formats must be preserved because database triggers and immutable delivery-proof records depend on them.

## Target architecture

1. The browser asks a TruckSafe server route to start an upload. It never chooses an arbitrary tenant, final bucket, scan state, or storage path.
2. The server authenticates the user's Supabase access token, resolves the active fleet membership, checks the exact role and referenced vehicle/shipment/stop/document, and creates a server-generated job ID and quarantine object path.
3. The server creates a short-lived signed upload URL for one object in a new private quarantine bucket. The client receives only that URL/token and uploads the bytes. The quarantine bucket has no authenticated read/list policy.
4. A trusted worker claims uploaded jobs atomically, reads the exact quarantine object, verifies expected size and MIME, computes SHA-256, and sends the bytes to the private ClamAV API.
5. Only an explicit clean verdict permits the worker to copy the bytes to the existing final bucket/path. It then records the clean verdict and removes the quarantine object. Infected or failed scans never create a readable final object.
6. The client polls a tenant- and actor-scoped status endpoint. Existing UI workflows continue only after the worker reports clean. The client cannot write scan status.
7. Storage SELECT policies require a matching clean scan record for every object in the four final evidence buckets. Existing objects are backfilled and scanned before their reads are re-enabled; otherwise legacy files could bypass the scanner.
8. Signed read URLs are issued only after the final object exists and the matching clean scan state is confirmed server-side. Pending, infected, expired, and error states fail closed.

## Database design requirements

- A private quarantine bucket with size/MIME restrictions and no authenticated SELECT, LIST, UPDATE, or DELETE access.
- A scan-job table with RLS enabled and no table privileges for `anon` or `authenticated`; only trusted server/worker credentials can read or write it.
- Tenant ID, actor ID, target bucket/path, quarantine path, expected size/MIME, SHA-256, state, attempt count, timestamps, scanner signature metadata, and bounded error code.
- An atomic claim function using row locking / `SKIP LOCKED`, callable only by `service_role`.
- An RLS-safe helper used by final-bucket SELECT policies to require `state = 'clean'`.
- A backfill that creates scan jobs for every existing object in the four final buckets before enabling the clean-scan read gate.

## State machine

`pending_upload -> uploaded -> scanning -> clean | infected | retryable_error`

`pending_upload -> expired`

`retryable_error -> scanning`

`clean`, `infected`, and `expired` are terminal. Reprocessing requires an explicit new job; a client cannot reset a verdict.

## Required integration and tests

- Replace direct uploads in the five UI surfaces above with the signed-quarantine flow.
- Replace client-side signed URL generation with a server endpoint that verifies the clean job, tenant, and object reference before signing.
- Preserve existing database invariants: compliance trigger path format, incident ownership, vehicle/special-equipment path conventions, and delivery-proof RPC's exact object existence and metadata checks.
- Test clean file, EICAR test signature, scanner timeout/unavailable, malformed scanner response, upload incomplete/expired, duplicate/replay, object substitution, hash/size mismatch, cross-tenant job IDs, deactivated drivers, pending/infected read denial, legacy backfill, worker retry after partial final upload, and idempotent completion.
- Test the real Docker Compose topology: ClamAV can reach FreshClam updates; the scanner API is not exposed and has no outbound network; only the worker has the required Supabase egress.
- No Production schema, data, deployment, or branch changes are included in this work.

## Approval gates

- Preparing code and migrations on a feature branch is development work.
- Applying the new schema/backfill to Supabase Test is a separate operation and requires explicit approval before execution.
- Provisioning the scanner host, selecting region/provider, and incurring recurring charges also requires explicit approval after the exact quote and data-residency implications are presented.
- No Production changes or merge to `main` without fresh explicit authorization.
