# Shipment stop completion — trip binding review (2026-12-30)

## Scope and evidence

Read-only review of the hosted Supabase Test definitions for:

- `public.record_shipment_stop_result(uuid,uuid,uuid,uuid,jsonb,text)`
- `public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)`
- `public.finish_trip(uuid,uuid)`
- `public.start_daily_work_plan_trip(uuid,uuid,jsonb)`

No database objects, grants, policies, data, Auth settings, Storage settings, or deployments were changed.

The stop-result RPC:
- Requires an authenticated active fleet member.
- Locks and revalidates the shipment's assigned driver and vehicle, then locks the shipment and stop.
- Permits owner/fleet_manager/dispatcher, or the active fleet driver assigned to the shipment.
- Validates every planned cargo line and quantity, requires a reason for shortages/damage/rejections, and records an idempotent stop event.
- Updates shipment/stop status.
- Does **not** query or require a linked active trip, a started daily-work plan, or a trip-to-shipment association. The inspected function body contains no reference to `public.trips`.

The delivery-document RPC requires a completed/partially completed stop and a fleet member; the assigned driver or an authorized manager/dispatcher may issue proof. It enforces shipment/stop-scoped object paths, a signature or manager-authorized documented exception, file type/size limits, and idempotent issuance. It also does not establish that the stop completion occurred during an active trip.

The trip-finish RPC does enforce that delivery stops have stop results, delivery proofs and delivery notes before a delivery trip can close. This is a strong close-out gate, but it does not prevent a stop result being recorded before a trip exists or outside a trip.

## Finding — operational evidence is not bound to a trip

The server-side write path can mark an assigned shipment stop completed without proving that the assigned vehicle/driver has an active trip covering that shipment and stop. The subsequent delivery-note path accepts the completed stop as its prerequisite. Therefore, a caller with the permitted shipment role can potentially create operational completion evidence outside the intended trip lifecycle.

This is an operational integrity gap, not evidence of cross-fleet data access. The RPCs do scope their row lookups and writes by fleet and enforce shipment assignment/role checks.

## Additional finding — lock order is not yet globally consistent

The current Test definitions expose different parent-row lock sequences:

- `start_daily_work_plan_trip`: driver → daily work plan → vehicle; it then checks route tasks and shipments before creating the active trip.
- `finish_trip`: driver → vehicle → daily work plan (when present) → task → shipment(s) → shipment stop(s) → delivery proof(s)/note(s) → trip row.
- `record_shipment_stop_result`: assigned driver → assigned vehicle → shipment → stop → stop lines; it currently does not lock a daily plan, task, or trip.
- The `trips` compliance trigger also locks the vehicle when a trip becomes active. Shipment-assignment triggers lock the assigned vehicle during shipment writes.

This means daily-plan activation and trip finish do not currently follow the same driver/plan/vehicle order. Adding a plan lock to the stop RPC without first reconciling the existing paths could introduce a lock inversion. The vehicle-locking triggers also need to be included in the lock graph rather than treating RPC statements as the whole transaction.

A candidate order to validate—not yet approved for implementation—is: driver → daily work plan (if applicable) → vehicle → task(s) → shipment(s) → stop(s) → proof(s)/note(s) → trip row. Task-only trips need a clearly specified branch of this order. Every RPC, trigger, reassignment path and deferred constraint trigger that touches these rows must be checked against it before changing production functions.

## Required design before implementation

1. Decide which shipment workflows legitimately allow stop completion without a trip (e.g. manual office corrections, legacy imports, or exceptional off-system deliveries).
2. For normal driver execution, bind the stop-result write to exactly one active trip whose fleet, assigned driver, vehicle, shipment/task and (when applicable) daily plan all match. Daily-plan trips store `task_id = null`; the shipment's task must therefore be proven to belong to the trip's daily plan through `daily_work_plan_tasks` and the physical-stop association, not by comparing `trips.task_id`.
3. Lock and revalidate the trip and parent assignment in a documented global lock order shared with trip start/finish, shipment reassignment and delivery proof. Resolve the observed driver/plan/vehicle inversion before adding new locks.
4. Make non-trip completion a separate manager-only exception path requiring a reason, actor, timestamp, immutable audit event and explicit provenance; do not silently weaken the normal driver path.
5. Bind delivery-note issuance to the same verified execution or approved exception evidence, not merely a mutable stop status.
6. Add disposable PostgreSQL tests for no-trip rejection, wrong-driver/wrong-vehicle rejection, cross-fleet rejection, completed/closed-trip rejection, valid task-trip and daily-plan-trip completion, manager exception, idempotent retry, and concurrent reassignment/finish races.
7. Verify client call sites and legacy/import flows before changing the RPC contract.
8. Include the trigger and deferred-constraint lock graph in concurrency tests; RPC-only lock-order tests are insufficient.

## Safety

- Documentation-only review; no runtime fix or migration is included.
- Do not apply a hosted Test or Production migration based only on this note.
- Preserve current fail-closed trip-finish checks.
- Implementation requires a reviewed lock graph and regression suite first.
