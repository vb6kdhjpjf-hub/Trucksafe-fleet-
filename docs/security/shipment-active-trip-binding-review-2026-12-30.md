# Shipment stop and delivery proof active-trip binding review — 2026-12-30

## Scope and evidence

Read-only review of the hosted Supabase Test definitions and execute grants for:
- `public.record_shipment_stop_result(uuid,uuid,uuid,uuid,jsonb,text)`
- `public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)`
- `public.finish_trip(uuid,uuid)`

Also inspected the current columns of `trips`, `shipments`, `daily_work_plan_tasks`, `tasks`, `shipment_stops`, and `delivery_proofs`.

Both current authenticated writer RPCs are SECURITY DEFINER with empty search_path. The legacy short-argument delivery-document overload is service-role-only; anon cannot execute either authenticated writer.

## Current positive controls

### Stop result
- Requires an authenticated active fleet member.
- Snapshots the shipment's assigned driver/vehicle, locks those parent rows, then locks the shipment and revalidates that its assignment did not change (SQLSTATE 40001).
- Allows owner/fleet_manager/dispatcher or the active assigned fleet driver.
- Locks the target stop and each stop-line row, validates complete line coverage and quantities, and writes an idempotent stop event.
- Same event key is replayed only for the same actor, stop and exact result payload; a different actor/stop/payload is rejected.
- Shipment status is recomputed after stop completion.

### Delivery proof
- Locks the shipment first, validates fleet membership and manager/assigned-driver authority, then checks the event key for an exact same-actor/same-payload replay.
- Locks the stop and requires completed/partially-completed status.
- Enforces one delivery document per stop, signature requirement or manager exception reason, private object path scoping, file type/size/aggregate limits, and idempotent proof/note creation.
- Legacy overload is not executable by anon/authenticated.

### Trip finish
- Locks driver, vehicle, plan/task, shipments, stops and evidence before final trip-row completion checks.
- Enforces delivery evidence requirements before completing the trip.
- The lock order is broadly compatible with stop-result's driver/vehicle → shipment → stop path, while delivery proof starts at shipment → stop. This is not proof that every concurrent schedule is deadlock-free; dedicated two-session tests are still required.

## Confirmed active-trip binding gap

Neither `record_shipment_stop_result` nor `complete_delivery_document` requires a matching active `trips` row. Their checks establish shipment assignment and fleet membership/role, but do not establish that the write belongs to the exact currently active trip.

The available relational path for a plan trip is:
- `trips.daily_work_plan_id` → `daily_work_plan_tasks.plan_id`
- `daily_work_plan_tasks.task_id` → `shipments.task_id`

For a task trip, the direct path is `trips.task_id = shipments.task_id`.

A candidate exact binding therefore needs same fleet, active trip, same driver, same vehicle, and either direct task equality or membership of the shipment task in the trip's daily plan. Null/unassigned shipment driver or vehicle, legacy shipments without task linkage, multi-stop tasks, dispatcher-entered corrections, and cancelled/paused trips require explicit policy.

This is an operational integrity gap, not evidence of cross-fleet access: both RPCs already scope the shipment/stop by fleet and enforce actor/role checks.

## Why no runtime migration is included here

Adding a strict active-trip requirement now could break legitimate workflows:
- Dispatcher/manager may record a stop correction when no driver trip is active.
- A legacy shipment may not be linked to a task or daily plan.
- A retry after trip completion may need to return an already-committed idempotent result.
- The delivery-proof RPC currently has a service-role-only legacy overload and a current authenticated signature; both paths must remain intentionally governed.
- A new trip lock in these RPCs must be ordered consistently with driver → vehicle → plan/task → shipment → stop → evidence and tested against trip finish, shipment reassignment, plan activation and driver/vehicle changes.

## Required design before implementation

1. Define whether stop-result and delivery-proof writes are strictly driver-trip-bound, or whether managers have a separate correction/legacy path.
2. For strict driver writes, require the exact active trip matching fleet, driver, vehicle and shipment task/plan membership.
3. Preserve exact idempotent replay of an already committed result without allowing a new write after trip closure.
4. If manager corrections remain allowed without a trip, require a reason, actor, audit event and explicit source such as `manager_correction`; do not silently treat it as driver field execution.
5. Acquire parent locks before shipment/stop/evidence locks, and add isolated PostgreSQL two-session tests for stop result vs finish, proof vs finish, reassignment vs stop/proof, and plan/task membership changes.
6. Add tests for null assignments, taskless legacy shipments, paused/cancelled/completed trips, duplicate replay and cross-fleet identifiers.

## Status and safety

Documentation only. No hosted database writes, migration, function/trigger/grant changes, Edge deployment, Auth changes, merges, Production deployment, or paid service changes were made. The Test inspection is not a substitute for production-data verification.
