# Daily load operation retry and idempotency review — 2026-12-30

## Scope and evidence

Read-only inspection of the hosted Test database project `yxxrgblpqzhnnyojbwcr` on 2026-12-30. Reviewed the authenticated `public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamp with time zone,text,text,integer)` SECURITY DEFINER RPC and the `public.daily_load_events` constraints.

No database objects, grants, policies, data, Auth settings, or deployments were changed.

## Existing positive controls

- The RPC requires a non-null authenticated actor.
- It allows only owner, fleet manager, dispatcher, or the active assigned fleet driver.
- It locks the plan, verifies the plan is active, locks and revalidates the vehicle's verified registration/weight profile, and locks the target stop.
- It requires the expected load revision and checks that the measured gross weight equals the expected result; it enforces registered gross and axle limits.
- It writes an immutable-looking event row and advances the plan revision in the same transaction.
- The table has unique constraints on `(plan_id,event_key)` and `(plan_id,revision)`, plus same-fleet foreign keys to the plan and stop.

## Reliability gap: lost-response retry

The RPC currently treats an existing `(plan_id,event_key)` as an unconditional duplicate and raises `Duplicate load operation event`. It does not load the prior event, compare the original actor and request payload, or return the already-committed result.

Consequently, if the database transaction commits but the mobile client loses the response, retrying the exact same operation with the same event key is rejected instead of replaying the original successful result. This is not evidence of unauthorized access or duplicate physical loading; the unique constraint prevents a second event. It is an operational recovery gap that can leave a driver uncertain whether a weighing/loading operation was accepted.

## Recommended implementation

1. Treat `(fleet_id, plan_id, event_key)` as an idempotency identity (the existing unique key is `(plan_id,event_key)`; retain fleet scoping in every lookup).
2. On retry, read the existing event under the plan's serialization lock.
3. Return the original result only when the authenticated actor, stop, operation kind, quantity, measurement values, timestamp, source, reference, and relevant expected revision match the committed event.
4. Reject reuse of the same key with any different actor or payload.
5. Preserve the stale-revision check for genuinely new operations. Define whether an exact retry with an old expected revision is replayed before the current-revision rejection, as the task-write RPC does.
6. Add disposable PostgreSQL regression tests for: lost-response exact retry, same key/different payload, same key/different actor, concurrent identical requests, concurrent distinct events at one revision, and a stale new request.
7. Ensure the mobile client persists the event key until it receives a definitive result and does not generate a new key merely because a request timed out.

## Release status

Documentation-only review. No runtime fix is included. Implement only after lock-order and transaction tests are added; do not weaken weight validation, revision checks, unique constraints, or authorization to make retries pass.
