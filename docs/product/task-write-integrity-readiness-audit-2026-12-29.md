# Task write integrity — 29 December 2026

## Scope

This change closes three gaps in the parent-first `save_task` boundary:
- Lost updates from stale task forms.
- Duplicate task creation or repeated writes after an uncertain network response.
- Missing immutable actor/operation/before-after evidence for task mutations.

## Optimistic concurrency

- Adds `public.tasks.revision bigint NOT NULL DEFAULT 1`.
- A task-specific BEFORE UPDATE trigger increments the revision from `OLD.revision + 1`; this is monotonic and does not depend on transaction-start `now()` timestamps.
- Edit and manual-status calls must supply the exact revision read from the task row. A mismatch raises SQLSTATE `40001` and rolls back the write.
- Create calls must omit the expected revision.
- `updated_at` remains a display/audit timestamp, not the concurrency token.

## Idempotency

- `private.task_write_requests` is keyed by fleet, authenticated actor and client request UUID.
- The request payload is stored as JSONB and compared on replay. A matching committed retry returns the original task ID; a reused request UUID with different content is rejected.
- The request reservation, task mutation, audit event and result task ID update are one transaction.
- The UI retains request UUIDs in session storage and in-memory state so a retry after a lost response reuses the same key. Request keys are scoped by fleet, actor, task/action and expected revision.

## Append-only audit

- `private.task_audit_events` records fleet, task, actor, request UUID, operation, before-state, after-state and timestamp.
- The event is inserted in the same transaction as the task write.
- Direct table privileges are revoked and RLS is enabled without client policies.
- A trigger rejects UPDATE and DELETE, making the event stream append-only for application callers.

## Validation

The disposable PostgreSQL fixture:
1. Applies the parent-first task RPC migration.
2. Applies the direct task table write-revocation migration.
3. Applies this revision/idempotency/audit migration.
4. Creates an assigned task and replays the same create request; verifies only one task exists.
5. Edits using the current revision and replays the same edit request; verifies one audit event per successful request.
6. Rejects a stale revision and a reused request UUID with different payload.
7. Verifies before/after audit snapshots, append-only enforcement and private-table RLS.
8. Verifies authenticated task SELECT remains available while direct INSERT/UPDATE/DELETE are revoked; verifies the legacy 11-argument RPC is absent and only authenticated can execute the new 13-argument RPC.
9. Runs two concurrent edit sessions against the same revision and requires exactly one commit, one stale-revision conflict, one revision increment and one audit event.
10. Applies driver deactivation/licence-expiry guards and verifies a driver with a reserved task cannot be set off duty or have their licence expired.

This fixture is an isolated schema test, not a full hosted Supabase schema or multi-session business workload test. The migration has not been applied to hosted Test or Production. Test application remains gated on the complete branch CI, source/migration provenance review and an explicit deployment step.

## Caller inventory

A source review of all 29 application JavaScript/TypeScript files on this branch found:
- `app/tasks/page.js` is the only UI module that mutates `public.tasks`; create, edit and manual status changes now call the revision-aware `save_task` RPC.
- `app/daily-work/page.js` reads tasks and uses dedicated RPCs for daily-plan creation, task attachment and activation; it does not directly mutate task rows or membership rows.
- `app/drivers/page.js` reads reserved tasks and changes driver records only; task reservation enforcement is handled by the server-side guards in the parent branch migrations.
- `app/shipments/page.js` and `app/delivery-acceptance/page.js` read task assignments and use shipment-specific RPCs; no direct task-row writes were found.
- No other app page/API route in the reviewed set directly inserts, updates, upserts or deletes `public.tasks`.

This is an application-source caller inventory, not proof that external integrations, service-role jobs or untracked clients have migrated. The direct-write privilege cutover is deliberately paired with the RPC migration so authenticated browser clients cannot bypass the new boundary.

## CI status

- Push run #1973 passed complete CI, production dependency audit, isolated ClamAV protocol tests, Next.js build, lock-order simulation, daily-plan attachment fixture, and task revision/idempotency/audit fixture.
- Run #1974 reruns the same suite with explicit assertions for direct-write privilege revocation and RPC execute grants. At the time this document was updated, run #1974 was still in progress.
- Live ClamAV integration is skipped because the private scanner worker host is not provisioned.

