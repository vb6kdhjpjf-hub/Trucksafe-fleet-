# Operational trip / shipment lock graph audit — 2026-12-30

## Scope and safety

Read-only inspection of the Supabase Test project `yxxrgblpqzhnnyojbwcr` function definitions and non-internal triggers for daily plans, trips, shipments, stops, delivery evidence, drivers, and vehicles.

No SQL writes, migrations, grants, RLS changes, Edge Function changes, data changes, deployments, or Auth settings were performed.

This is a lock-order and trigger-call-graph review, not a proof that a production deadlock has occurred. A potential inversion must be reproduced under controlled concurrent transactions before changing the live RPCs.

## Observed explicit lock sequences

### `start_daily_work_plan_trip(fleet_id, plan_id, checklist)`

1. Reads candidate driver and vehicle from the plan without row locks.
2. Locks the driver row `FOR UPDATE`.
3. Locks the daily work plan `FOR UPDATE`.
4. Locks the vehicle `FOR UPDATE`.
5. Validates driver, vehicle, compliance, load evidence, incidents, tasks, shipments and stops.
6. Updates vehicle state, inserts an active trip, then updates tasks.

The active-trip insert fires `enforce_trip_compliance_documents`, which locks the vehicle row again and reads the driver and compliance documents. The trip insert also fires `reject_trip_vehicle_if_open_shipment`, which locks the vehicle again and reads open shipments, plan and stop associations. The daily-plan activation trigger `reject_daily_plan_if_other_work_active` independently locks the vehicle when a plan transitions to active.

### `finish_trip(fleet_id, trip_id)`

1. Reads candidate driver/task/vehicle/plan IDs without row locks.
2. Locks driver.
3. Locks vehicle.
4. Locks daily work plan when present.
5. Locks task(s), shipment(s), stop(s), and delivery evidence for the linked task/plan.
6. Updates trip to completed, vehicle state, plan state, and task state.

The trip completion update fires deferred driver/vehicle consistency constraint triggers and route-delivery evidence validation. The daily-plan status update also fires the pending-stop completion guard.

### `record_shipment_stop_result(...)`

1. Reads shipment's candidate driver and vehicle IDs without row locks.
2. Locks assigned driver, when present.
3. Locks assigned vehicle, when present.
4. Locks shipment and revalidates the assignment snapshot.
5. Locks stop, then stop lines.
6. Writes event, stop/shipment state.

The RPC has an exact actor/stop/payload idempotency replay check. It does not currently lock a daily plan or trip row, nor require an active trip or a shipment-to-active-trip association.

### `complete_delivery_document(...)`

The inspected implementation locks the shipment first, validates membership/driver assignment and idempotency, then locks the stop. It later locks delivery-note settings and inserts immutable proof/note records. It does not lock/verify an active trip association. Its lock prefix differs from the parent-first stop-result RPC.

## Trigger and deferred-constraint interactions

- `trips.enforce_trip_compliance_documents_trigger`: BEFORE active status insert/update; locks vehicle, reads driver and verified compliance evidence; locks assigned trailers in ID order.
- `trips.zz_trips_reject_open_shipment_vehicle`: BEFORE insert/update of active/planned trip vehicle; locks vehicle and reads open shipment/plan/stop bindings.
- `shipments.z_shipments_reject_active_daily_plan` and `shipments.zz_shipments_reject_other_workflow_vehicle`: BEFORE shipment assignment/status writes; both can lock vehicle and inspect plan/task/trip reservations.
- `daily_work_plans.z_daily_work_plans_reject_other_work_active`: BEFORE plan activation/update; locks vehicle and inspects shipments, tasks and trips.
- Deferred trip/driver/vehicle consistency triggers execute `private.assert_driver_trip_status` and `private.assert_vehicle_trip_status` at transaction end. Their full lock behavior must be included in a complete wait-for graph before standardizing order.
- Driver deactivation and licence-expiry guards inspect trips, tasks, plans and shipments. Their parent row is already being updated by the caller; any RPC that also locks these operational rows must be included in concurrency analysis.
- Compliance-document verification expiry sync runs AFTER document status update and updates the parent driver/vehicle/trailer expiry field. This creates a document-row → parent-row write path; a future parent-first compliance RPC must avoid introducing a cycle with this trigger.

## Findings and confidence

### L-1 — Different parent lock order between trip start and trip finish

Trip start uses driver → plan → vehicle; trip finish uses driver → vehicle → plan. This is a genuine lock-order inconsistency in the current code. It is a deadlock candidate if concurrent transactions can hold different parent rows and request them in opposite order. Same-driver operations serialize at the driver lock, and vehicle/plan exclusivity guards may narrow reachable schedules; therefore an actual deadlock is **not established** by static inspection alone.

### L-2 — Stop result and delivery document do not bind evidence to an active trip

The stop-result RPC verifies active fleet membership, assigned driver/vehicle snapshot, and role, but it does not require a matching active trip or plan/task relationship. The delivery-document RPC similarly verifies shipment/stop and evidence but not an active trip. Trip completion later validates the evidence and associations, but that is a downstream guard rather than a binding at evidence creation time.

This is an operational integrity gap, not evidence of cross-fleet access. A legacy/offline correction path needs explicit manager authority, reason, audit trail and a clear way to distinguish it from normal driver operation.

### L-3 — Shipment/stop lock prefixes are not uniform

Stop-result RPC locks driver → vehicle → shipment → stop. Delivery-document RPC locks shipment → stop. Trip finish locks driver → vehicle → plan/task → shipment → stop → evidence. Reconciliation must consider all callers and trigger-induced locks, not only the two primary trip RPCs.

### L-4 — Trigger writes and deferred checks are part of the lock graph

A global lock policy that ignores BEFORE triggers, AFTER triggers, FK actions, and deferred constraint triggers can create new cycles or leave a false sense of safety. The compliance expiry trigger additionally updates parent rows after a document-row update, so document lifecycle work needs its own coordinated protocol.

## Recommended design direction — not yet implemented

1. Build a complete directed lock graph for every writer of driver, plan, vehicle, task, shipment, stop, proof/note, compliance-document, and trip rows. Include all trigger functions, FK cascades/actions, and deferred constraint triggers.
2. Define a single documented parent-first order. A candidate to evaluate is driver → daily plan (when applicable) → vehicle → task(s) → shipment(s) → stop(s) → evidence/settings → trip row. Do not adopt it until every trigger and writer is proven compatible.
3. For non-plan/task-only trips, define the exact branch order explicitly; do not invent or silently skip parent locks.
4. Bind normal driver stop-result and delivery-proof writes to a single active trip matching fleet, driver, vehicle and associated plan/task/shipment. Keep an explicit manager-only legacy/offline correction path with reason, audit and distinct event source.
5. Move compliance review/revocation to a narrow RPC that acquires the relevant parent locks before document locks and checks active trips. Rework the AFTER expiry-sync trigger as part of the same transaction design; do not merely add a parent lock in a BEFORE trigger that runs after the document row has already been locked.
6. Add isolated PostgreSQL concurrency tests with two-session barriers for:
   - start vs finish on same and different plans sharing a vehicle;
   - stop result vs finish trip;
   - delivery proof vs finish trip;
   - shipment reassignment vs stop result/finish;
   - plan activation vs trip start;
   - driver deactivation/licence expiry vs trip start/finish;
   - compliance verification/revocation vs trip start;
   - deferred constraint trigger execution at commit.
7. Assert no deadlock, no duplicate active trip, no evidence attached to the wrong trip, and no bypass of required delivery proof. Also test deterministic SQLSTATE behavior and retry policy.

## Next implementation gate

Do not change the hosted Test or Production database, and do not deploy RPC/trigger changes until:
- the full lock graph has been reviewed,
- the candidate global order is validated against all writers and triggers,
- the isolated two-session concurrency fixture reproduces the old candidate schedule and passes with the proposed fix,
- all existing operational, idempotency, RLS, and build suites pass.


## Additional database invariant review

The Test database has several important protections already in place:
- `trips_one_active_per_driver`, `trips_one_active_per_vehicle`, and `trips_one_active_per_task` are valid unique partial indexes for active trips.
- `trips_one_active_per_daily_work_plan` is a valid unique partial index for planned/active trips attached to a daily plan.
- `daily_work_plans_one_active_vehicle_idx` and `daily_work_plans_one_active_driver_idx` prevent two active plans from sharing a vehicle or driver.
- Shipment stop events have a unique `(shipment_id,event_key)` index; delivery proofs have unique event-key and per-stop indexes; delivery notes have a unique per-stop index.
- The trips CHECK constraint requires `task_id` and `daily_work_plan_id` not both be populated. The non-plan task-trip path therefore needs its own explicit lock/association branch.

These constraints materially reduce duplicate-active-trip and duplicate-evidence risks, but they do not prove that a stop event or proof belongs to the currently active trip. Nor do unique indexes establish a deadlock-free lock order. They are necessary backstops, not replacements for the RPC-level relationship checks and concurrency fixtures above.

## Additional writer inventory and execute grants

A read-only inventory of public functions that write shipment stops, stop lines, delivery proofs or delivery notes found these relevant paths:
- Authenticated execution: idempotent `create_shipment(..., idempotency_key)`, `create_shipment_for_customer(..., idempotency_key)`, `attach_daily_work_stop_shipment_stops`, `detach_daily_work_stop_shipment_stop`, `record_shipment_stop_result`, and the current extended `complete_delivery_document(..., gps_fix_timestamp_ms, gps_accuracy_m)`.
- The legacy non-idempotent `create_shipment(...)` overload is not executable by authenticated users; it is service-role-only. The legacy short-argument `complete_delivery_document(...)` overload is likewise not executable by authenticated users; it is service-role-only.
- The active shipment-creation functions require owner/fleet_manager/dispatcher and use idempotency bindings/records. Plan-stop attach/detach are dispatcher/manager paths and lock the plan before changing associations. The stop-result path permits the active assigned driver or owner/fleet_manager/dispatcher. Delivery proof creation requires fleet membership and allows a signature exception only for owner/fleet_manager with a reason.

This narrows the authenticated write surface, but does not close the active-trip binding gap: the stop-result and delivery-proof RPCs still do not establish that the actor's shipment stop belongs to the exact active trip. No anon-executable writer was identified in this focused inventory.

## Clarification: hosted Test state vs pending migration branch

The live Test database currently has `start_daily_work_plan_trip` and `record_daily_load_operation` using driver → daily plan → vehicle. The code branch `work/operational-lock-concurrency-tests-2026-12-29` contains migration `20261229230000_daily_plan_parent_lock_order.sql`, which changes daily-plan activation, trip start and load-operation writes to driver → vehicle → daily plan, matching the existing `finish_trip` parent order.

Therefore the proposed canonical parent order for these daily-plan paths is **driver → vehicle → daily plan**, not driver → daily plan → vehicle. The earlier candidate order in this document is superseded by this clarification. The migration remains pending for hosted Test/Production and must pass its disposable migration-application fixture before any hosted rollout.

The start/finish inversion is also conditional: both paths first lock the same assigned driver for a given daily plan, so same-driver operations serialize before they acquire the conflicting plan/vehicle locks. Static order difference alone does not establish a reachable deadlock for a valid trip/plan pair. A mismatched legacy trip-to-plan driver/vehicle association would remove that serialization assumption; the database FK currently enforces same-fleet linkage but not matching driver/vehicle values. PR #119 adds a fail-closed binding check to `finish_trip` and an isolated migration fixture. Keep PR #119 unmerged until its CI run and dependency/base ordering are reviewed.

A read-only data check in hosted Test found **zero rows** in `trips` joined to `daily_work_plans` (zero plan-linked trips in the current Test dataset). Therefore no existing mismatched trip/plan rows were observed, but the empty dataset cannot establish that legacy production data is clean. The new isolated fixture validates both mismatch directions independently.
