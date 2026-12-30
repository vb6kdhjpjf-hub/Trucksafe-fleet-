# Shipment stop completion — trip binding review (2026-12-30)

## Scope and evidence

Read-only review of the hosted Supabase Test definitions for:

- `public.record_shipment_stop_result(uuid,uuid,uuid,uuid,jsonb,text)`
- `public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)`
- `public.finish_trip(uuid,uuid)`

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

## Required design before implementation

1. Decide which shipment workflows legitimately allow stop completion without a trip (e.g. manual office corrections, legacy imports, or exceptional off-system deliveries).
2. For normal driver execution, bind the stop-result write to exactly one active trip whose fleet, assigned driver, vehicle, shipment/task and (when applicable) daily plan all match.
3. Lock and revalidate the trip and parent assignment in a documented global lock order shared with trip finish, shipment reassignment and delivery proof.
4. Make non-trip completion a separate manager-only exception path requiring a reason, actor, timestamp, immutable audit event and explicit provenance; do not silently weaken the normal driver path.
5. Bind delivery-note issuance to the same verified execution or approved exception evidence, not merely a mutable stop status.
6. Add disposable PostgreSQL tests for no-trip rejection, wrong-driver/wrong-vehicle rejection, cross-fleet rejection, completed/closed-trip rejection, valid active-trip completion, manager exception, idempotent retry, and concurrent reassignment/finish races.
7. Verify client call sites and legacy/import flows before changing the RPC contract.

## Safety

- Documentation-only review; no runtime fix or migration is included.
- Do not apply a hosted Test or Production migration based only on this note.
- Preserve current fail-closed trip-finish checks.
- Implementation requires a reviewed lock graph and regression suite first.
