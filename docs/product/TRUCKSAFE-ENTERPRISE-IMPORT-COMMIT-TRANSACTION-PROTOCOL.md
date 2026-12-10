# Enterprise Import Commit Transaction Protocol

Status: design contract only. This document does not imply that import tables, RPCs, or routes are deployed.

## Trust boundary

- Invoke only from a server-side endpoint/RPC after validating the caller's Supabase JWT with `auth.getUser()`.
- Derive actor identity from the verified JWT. Never accept `ownerUserId`, `approvedBy`, fleet membership, or approval claims as trusted client input.
- Re-check active fleet membership and owner/authorized migration role inside the transaction. The pure JavaScript commit gate is defense-in-depth policy, not authorization.
- Never expose service-role credentials to a browser, mobile client, logs, or import payload.

## Required atomic transaction

1. Begin transaction; establish transaction-local actor/fleet context from verified claims.
2. Lock the import job row (`SELECT ... FOR UPDATE`) scoped by both job and fleet.
3. Verify the caller's fleet authorization again and confirm the job revision equals the supplied expected revision and state is `ready`.
4. Enforce a unique idempotency identity scoped to fleet and source checksum plus mapping fingerprint. A replay returns the prior committed result; it must not duplicate target records.
5. Re-evaluate all commit prerequisites from trusted persisted rows: approved revision/actor/timestamp, file scan/checksum status, dataset counts, row-level rejects/duplicates/review flags, relationship integrity, reconciliation, delta-sync completion/conflicts.
6. Apply accepted staged rows in bounded batches inside the transaction or via a transactionally safe database procedure. Resolve foreign keys through tenant-scoped natural keys; never trust imported IDs to cross tenant boundaries.
7. Persist per-dataset applied counts and reconciliation totals; assert source/accepted/applied accounting invariants.
8. Append an immutable audit event with actor, fleet, job, revision, action, result, and correlation/idempotency key. Do not log credentials, raw row payloads, or sensitive documents.
9. Update job state and revision with compare-and-swap semantics; commit only if all checks and writes succeeded. Any failure rolls back the complete cutover.

## Concurrency, retries, and recovery

- Serialize commits per job using row locks and unique constraints; protect cross-job idempotency with a database unique key.
- Retry only known transient database errors, with bounded attempts and the same idempotency key.
- Treat a timeout after commit as an unknown outcome: query the idempotency record before retrying.
- Do not perform external network calls, file scanning, or provider API requests inside the transaction. Their signed/verified outcomes must be recorded before commit.
- For large imports that cannot fit one transaction, use an explicit resumable apply protocol with per-chunk idempotency and a separately guarded final cutover; never present partial writes as completed.

## Security and observability

- RLS and explicit grants must remain least-privilege. Client roles must not directly mutate staging, audit, or commit-state tables.
- Validate every tenant relationship at the database boundary, including child rows and referenced target records.
- Audit denial and failure codes without leaking row contents. Keep operational logs separate from immutable business audit records.
- Add integration tests against a disposable database for cross-tenant denial, stale revision, concurrent commit, replay, rollback, and partial failure before enabling a route.

## Release gate

No production route/RPC, schema migration, or cutover is authorized by this design document. First reconcile Test and Production migration histories, review schema/RLS against actual deployed state, implement and test a transaction/RPC, and obtain explicit approval before applying any hosted database change or deployment.
