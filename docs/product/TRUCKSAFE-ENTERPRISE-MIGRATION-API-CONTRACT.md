# TruckSafe Enterprise Migration — API Contract

**Status:** Design contract only. No route, storage resource, queue, database object or customer upload flow is implemented by this document.
**Audience:** Product/backend/security implementation.
**Scale target:** 200–2,000+ vehicles, with millions of historical operational and financial rows.

## 1. API boundary

All endpoints are same-origin authenticated application routes under **/api/enterprise-import**. The browser never supplies an authoritative fleet ID, actor ID, role, approval status, storage object key, worker state, or destination record ID.

For every request the server must:
1. Validate the session with the server-side Supabase Auth client and **auth.getUser()**; do not authorize from an unverified cookie decode or **getSession()** alone.
2. Resolve the caller's active fleet membership from the database.
3. Require the owner role, or a separately persisted and explicitly delegated **enterprise_migration_admin** permission.
4. Derive fleet ID and actor ID from that verified context.
5. Apply tenant scope to every query and object key.
6. Record a safe audit event for every privileged transition.
7. Apply request-size limits, schema validation, rate limits and per-tenant concurrency quotas.

Never use user_metadata for authorization. Do not put service-role credentials in browser code or NEXT_PUBLIC variables. Prefer caller-scoped database operations and RLS; any narrowly privileged server operation needs a documented threat model and explicit permission checks.

## 2. Endpoint catalogue

All IDs are opaque UUIDs. All responses include request_id. Dates are ISO-8601 UTC. Error responses use the envelope in section 8.

| Method and path | Purpose | State effect |
|---|---|---|
| GET /api/enterprise-import/capabilities | Return supported source formats, datasets, limits and enabled adapters | None |
| POST /api/enterprise-import/jobs | Create a tenant-scoped migration job and immutable manifest draft | uploaded |
| GET /api/enterprise-import/jobs/:jobId | Read status, counts, progress and safe exception summaries | None |
| GET /api/enterprise-import/jobs/:jobId/plan | Read the discovered dataset/mapping/review plan | None |
| PATCH /api/enterprise-import/jobs/:jobId/mappings | Save a versioned mapping draft while job is still editable | Increment revision |
| POST /api/enterprise-import/jobs/:jobId/upload-intents | Create short-lived upload intents for server-generated private object keys | None |
| POST /api/enterprise-import/jobs/:jobId/uploads/:uploadId/complete | Verify uploaded object metadata and enqueue content inspection | validating when all required uploads are complete |
| POST /api/enterprise-import/jobs/:jobId/validate | Request or resume bounded discovery/validation | validating |
| POST /api/enterprise-import/jobs/:jobId/approve | Record owner approval for the exact manifest and mapping fingerprint | ready only after validation gates pass |
| POST /api/enterprise-import/jobs/:jobId/commit | Enqueue staged, idempotent application after re-authorizing approval | committing |
| POST /api/enterprise-import/jobs/:jobId/cancel | Cancel before irreversible cutover; workers must observe cancellation | cancelled where safe |
| POST /api/enterprise-import/jobs/:jobId/retry | Retry only eligible failed checkpoints | validating or committing |
| GET /api/enterprise-import/jobs/:jobId/report | Download reconciliation and exception report | None |

A listed endpoint is a future contract, not evidence that it exists. Do not expose a route until its database, storage and worker dependencies are deployed and tested in an isolated environment.

## 3. Job creation contract

POST /jobs accepts only:
- source_type: an enabled adapter key or file_bundle.
- source_label: optional sanitized human-readable label.
- requested_datasets: allow-listed dataset keys.
- mapping_profile_id: optional server-owned saved mapping profile reference.

It must not accept fleet_id, created_by, status, revision, object_key, source_checksum, approved_by, or arbitrary storage paths. The server creates the job ID, derives tenant and actor, initializes the revision and state, and stores an audit event.

Return only the job ID, current state, revision, supported upload requirements and safe limits. Never return secrets, signed upload URLs for unrelated objects, raw imported rows or internal storage paths.

## 4. Upload intent and completion

An upload intent request contains a safe filename, declared MIME type, byte size and dataset association. The server:
- checks the job belongs to the caller's resolved tenant;
- checks the job is in an upload-eligible state;
- validates the file against the server-side plan and tenant quota;
- generates a cryptographically random object key under a private job prefix;
- issues a short-lived, single-object, single-purpose signed upload URL;
- records expected size, expected metadata, expiry and a one-time upload-intent ID.

The completion request references only the server-created uploadId. The server independently checks the object exists at the expected key, its actual byte count, file signature and SHA-256, then marks it quarantined pending malware scanning. Client MIME, filename, size and checksum are hints, not proof.

A successful upload is not yet trusted or importable. Parsing and archive extraction are blocked until malware scan, signature inspection and archive policy checks pass. Never accept a browser-supplied object key or allow overwriting a completed upload intent.

## 5. Mapping and validation contract

Mapping edits are versioned. A mapping fingerprint is calculated server-side from canonicalized mapping JSON and schema version. The server rejects unknown source/destination fields, excessive nesting/size, executable expressions, formula evaluation, and mappings to authentication secrets.

Validation results are per dataset:
- discovered_count
- accepted_count
- rejected_count
- duplicate_count
- missing_parent_count
- review_required_count
- checkpoint
- last_safe_error_code

Never return raw row payloads in progress polling. The plan view may show a small, explicitly redacted sample only after PII review; default to field-level mapping examples and aggregated exception reasons.

Critical vehicle dimensions/weights, identity mismatches, legal/compliance records and financial totals require explicit review. A row being syntactically valid does not mean it is safe to activate.

## 6. Approval, commit and cutover

Approval must bind to:
- exact job ID and current revision;
- manifest version and source checksum;
- mapping fingerprint and destination schema version;
- dataset counts, rejected rows and unresolved exception list;
- final delta-sync checkpoint, if the source remained active.

Any mapping, source file, schema version or critical validation result change invalidates prior approval.

Commit must re-check membership and delegated permission, owner approval, revision, fingerprint, quota and job state in one authoritative transaction before enqueuing work. It must not accept a client boolean such as approved=true.

The worker applies staged records in dependency order with stable source identities and idempotency keys. It records provenance for every created or updated record. The source remains authoritative until the owner accepts cutover. Cutover is a separate audited action and must not be hidden inside the initial commit request.

## 7. Concurrency, replay and large-fleet behavior

- Every state-changing request carries expected_revision and an idempotency key.
- Use atomic compare-and-swap updates on (job_id, fleet_id, status, revision).
- Use unique constraints for tenant/job/source identity and upload-intent consumption.
- Queue messages contain opaque job/dataset/chunk identifiers, not raw PII or credentials.
- Workers acquire leases, heartbeat, checkpoint and release leases. Expired leases can be reclaimed safely.
- Bound chunks, memory, per-tenant parallelism and database write rates.
- A retry reuses the same deterministic chunk identity and cannot duplicate a completed chunk.
- Cancellation is cooperative and only available before the documented irreversible boundary.
- Progress is persisted; polling must not trigger work or scan files.

For 200–2,000+ vehicles, performance tests must include multi-million trip/fuel/expense rows and realistic document counts. Do not promise a one-click completion time until measured.

## 8. Error envelope

Use stable machine-readable codes and safe user-facing messages:

| HTTP | Code | Meaning |
|---|---|---|
| 400 | invalid_request | Request schema or required field invalid |
| 401 | unauthenticated | Session missing or invalid |
| 403 | migration_permission_required | No owner/delegated migration permission |
| 404 | job_not_found | Job absent or not visible in this tenant |
| 409 | stale_revision | State changed; refresh before retry |
| 409 | invalid_job_transition | Requested transition is not allowed |
| 409 | approval_invalidated | Approved fingerprint/revision no longer matches |
| 413 | upload_limit_exceeded | File or batch exceeds policy |
| 415 | unsupported_file_type | Type/signature not supported |
| 422 | validation_failed | Data cannot pass required validation gates |
| 429 | tenant_quota_exceeded | Tenant or user rate/concurrency limit reached |
| 503 | migration_worker_unavailable | Durable queue/worker is unavailable |

Never return SQL errors, stack traces, object-store credentials, signed URLs, raw source rows or cross-tenant existence hints.

## 9. Storage and database prerequisites

Before enabling any endpoint, a reviewed schema must provide:
- tenant-scoped jobs, datasets, files, audit events and staging/provenance;
- unique constraints and indexes for idempotency, source identity, queue claiming and tenant/status reads;
- RLS on every exposed table and minimal grants;
- a private migration bucket with tenant/job-scoped policies;
- short-lived upload URLs and server-controlled object key generation;
- lifecycle cleanup for abandoned, rejected and expired objects;
- tested retention and deletion policy for source files and staging data.

Do not reuse delivery-proof-private as a migration bucket. Existing Test and Production storage configuration differs. Do not apply a common hosted migration until both migration histories and the canonical schema baseline are reconciled.

## 10. Release gates

The first implementation slice is not the entire importer. It is:
1. server-side session and membership resolver tests with two tenants;
2. job create/read API against an isolated disposable schema;
3. RLS and cross-tenant negative tests;
4. atomic revision/state transition tests;
5. audit event tests;
6. no file upload or commit endpoint until private storage, malware scanning and durable workers are ready.

A production release requires independent security review, operational monitoring, backup/restore rehearsal, load tests, supervised pilot and explicit owner cutover approval.


## 11. Current application authorization implementation boundary

The product branch now includes a request-scoped bearer-authentication helper. It calls Supabase Auth getUser with the supplied access token, creates a non-persistent caller-scoped client, and resolves the requested fleet through fleet_members using both user_id and fleet_id filters. It permits only role=owner because that is the only currently approved migration authority in the live schema.

The helper is not an API route and does not create or persist migration jobs. It does not use a service-role key. It must be covered by unit tests and a later two-tenant integration test before any endpoint relies on it.
