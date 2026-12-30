# Daily load operation retry and idempotency review — 2026-12-30

## Scope and evidence

Read-only inspection of the hosted Test database project `yxxrgblpqzhnnyojbwcr` on 2026-12-30. Reviewed the authenticated `public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamp with time zone,text,text,integer)` SECURITY DEFINER RPC, the `public.daily_load_events` constraints, the rollback-only SQL test, the client state test, and the current daily-work UI callsite in `app/daily-work/page.js`.

No database objects, grants, policies, data, Auth settings, or deployments were changed.

## Existing positive controls

- The RPC requires a non-null authenticated actor.
- It allows only owner, fleet manager, dispatcher, or the active assigned fleet driver.
- It locks the plan, verifies the plan is active, locks and revalidates the vehicle's verified registration/weight profile, and locks the target stop.
- It requires the expected load revision and checks that the measured gross weight equals the expected result; it enforces registered gross and axle limits.
- It writes an event row and advances the plan revision in the same transaction.
- The table has unique constraints on `(plan_id,event_key)` and `(plan_id,revision)`, plus same-fleet foreign keys to the plan and stop.
- Existing rollback-only SQL coverage rejects duplicate event keys, stale revisions, axle overload, unloading below remaining cargo, and cross-fleet access. Client-side state tests also reject duplicate event IDs and stale revisions.

## Reliability gap: lost-response retry

The RPC currently treats an existing `(plan_id,event_key)` as an unconditional duplicate and raises `Duplicate load operation event`. It does not load the prior event, compare the original actor and request payload, or return the already-committed result.

Consequently, if the database transaction commits but the mobile client loses the response, retrying the exact same operation with the same event key is rejected instead of replaying the original successful result. This is not evidence of unauthorized access or duplicate physical loading; the unique constraint prevents a second event. It is an operational recovery gap that can leave a driver uncertain whether a weighing/loading operation was accepted.

## Confirmed client-side contributor

The current `app/daily-work/page.js` `completeStop` handler calls `record_daily_load_operation` with `p_event_key: crypto.randomUUID()` directly inside each invocation. The key is not persisted in session storage or retained in a pending-attempt ref. A second click/retry therefore generates a different key. The timeout message correctly tells the driver to check status before retrying, but the client does not itself reconcile the prior request or guarantee reuse of its identity.

The existing `.github/tests/daily-load-ledger-e2e.sql` explicitly expects a duplicate event to be rejected, so its contract will need to be revised when safe replay is implemented. Do not simply change the test to accept any repeated key; verify actor and full payload equality.

## Recommended implementation

1. Keep a pending operation object per plan/stop in client state, including a stable event key and a canonical payload fingerprint. Reuse it after timeout, transport failure, refresh, or component remount until a definitive result is reconciled.
2. Treat `(fleet_id, plan_id, event_key)` as an idempotency identity (the existing unique key is `(plan_id,event_key)`; retain fleet scoping in every lookup).
3. On retry, read the existing event under the plan's serialization lock.
4. Return the original result only when the authenticated actor, stop, operation kind, quantity, measurement values, timestamp, source, reference, and relevant expected revision match the committed event.
5. Reject reuse of the same key with any different actor or payload.
6. Preserve the stale-revision check for genuinely new operations. Define whether an exact retry with an old expected revision is replayed before the current-revision rejection, as the task-write RPC does.
7. Add disposable PostgreSQL regression tests for: lost-response exact retry, same key/different payload, same key/different actor, concurrent identical requests, concurrent distinct events at one revision, and a stale new request.
8. Add UI contract tests proving the event key survives timeout/remount and is cleared only after a definitive success or verified rejection; test that a new physical operation receives a new key.

## Release status

Documentation-only review. No runtime fix is included. Implement only after lock-order and transaction tests are added; do not weaken weight validation, revision checks, unique constraints, or authorization to make retries pass.
