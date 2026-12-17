# TruckSafe Multi-Customer Distribution and Work-Order Architecture

**Status:** Multi-customer run foundation implemented on a test branch; operational validation and review remain required.  
**Branch:** `feature/multi-customer-route-foundation-2026-12`  
**Supersedes:** The prior assumption that one truck trip is one customer shipment.

## 1. Confirmed operating requirement

One truck can leave on one distribution run and deliver goods to multiple different customers. Each customer retains separate cargo, delivery destination, proof of delivery, delivery note and commercial reporting.

Example: one daily run contains customer A at stop 1, customer B at stop 2 and customer C at stop 3. Each customer-specific shipment remains its own record.

## 2. Canonical model: reuse the existing daily run

Do not introduce a parallel `distribution_runs` table in this phase. The existing `daily_work_plans` already represent a planned truck/driver/day with ordered physical stops and a measured load ledger. Reuse that entity as the distribution run, while preserving its safety and measured-weight rules.

The model is:

`Daily Work Plan (one truck + one driver + one work date)`
→ `Daily Work Stops (physical stop sequence and measured kg)`
→ `Daily Work Stop ↔ Shipment Stop links`
→ `GPS Trip (one-to-one execution record for the daily run)`
→ `Customer-specific Shipment → Shipment Lines → Shipment Stops → Delivery Proof / Delivery Note`

A physical daily-work stop may link to several shipment stops from different customers when they refer to the same normalized address. Each shipment stop can be assigned to only one daily run at a time.

## 3. Separate operational and commercial records

- `customers` and `customer_sites`: canonical fleet-scoped customer and destination master.
- `shipments`: one customer-specific delivery record; `shipments.customer_id` remains a single customer reference.
- `shipment_lines`: the cargo lines for that one customer shipment.
- `shipment_stops` and `shipment_stop_lines`: customer-specific destinations and exact item/quantity allocations.
- `delivery_proofs`, `delivery_notes`, correction/cancellation events and private proof storage: remain specific to one customer shipment stop. No proof or note is issued for the entire multi-customer truck run.
- `daily_work_plans`: one operational run with one vehicle, one driver, a work date, verified vehicle weight limits and initial measured weight.
- `daily_work_stops`: physical ordered load/unload stops and measured weight changes.
- `daily_work_stop_shipment_stops`: additive join table connecting a physical unload stop to one or more customer-specific delivery stops.
- `daily_work_stop_shipment_events`: immutable audit ledger for attach/detach operations.
- `trips.daily_work_plan_id`: links the actual GPS-tracked trip to its daily multi-customer run. Legacy task trips continue to use `task_id`; a trip cannot reference both a task and a daily run.
- Existing `tasks` and task-linked trips remain unchanged. A daily run cannot activate while the same vehicle is reserved by a conflicting task or unrelated trip; its own GPS trip is explicitly allowed.

## 4. Implemented run-to-customer-stop rules

Migration `20261217050819_link_daily_work_stops_to_customer_shipments.sql` adds:

1. Tenant-scoped composite foreign keys from the join table to `daily_work_stops` and `shipment_stops`.
2. A unique fleet-scoped assignment for each shipment stop, preventing it from appearing in two runs simultaneously.
3. RLS enabled and forced; authenticated clients receive read-only access. All writes go through security-definer RPCs.
4. `attach_daily_work_stop_shipment_stops`:
   - owner/fleet_manager/dispatcher only;
   - locks the planned daily run and relevant stops/shipments;
   - accepts only pending physical unload stops and pending customer delivery stops;
   - requires a non-null customer master link;
   - requires the shipment's assigned driver and vehicle to match the run;
   - requires the normalized delivery address to match the physical run stop;
   - records an immutable audit event.
5. `detach_daily_work_stop_shipment_stop`:
   - before activation, or after the run is cancelled/completed for a stop that has not been delivered;
   - requires a meaningful reason;
   - records a separate immutable detach event.
6. Run activation now permits open shipments assigned to that same driver/vehicle only when they are attached to the run and every pending delivery stop of those shipments is attached to that run. Unlinked or partially linked open shipments remain a conflict.
7. While the run is active, attached shipments may progress through their normal delivery/proof lifecycle, but their driver/vehicle assignment cannot diverge from the run.
8. `trips.daily_work_plan_id` links the GPS-tracked trip to its daily run. `start_daily_work_plan_trip` requires the pre-trip checklist, valid driver licence, verified and current vehicle documents, and no open safety incident. It creates the GPS trip and a separate inspection record.
9. Existing GPS capture and trip completion are reused. `finish_trip` completes the GPS trip and closes its linked daily work plan. Undelivered customer stops remain auditable and may be released for rescheduling.

## 5. UI implementation

The daily-work page now supports:
- viewing the customer-specific shipment stops attached to each physical run stop;
- attaching additional customer shipment stops to the same physical stop;
- showing customer name and delivery reference without merging customer shipments;
- detaching an assignment before activation, or releasing an undelivered stop from a cancelled/completed run, with a required reason;
- opening a GPS trip after the pre-trip checklist and using the existing GPS tracking workflow;
- marking an unresolved physical stop as skipped with a required reason and immutable audit record;
- retaining the existing weight measurement and stop-completion workflow.

Candidates are limited to pending delivery stops whose customer, driver, vehicle, scheduled Israel-local date and normalized address match the selected run stop. The database rechecks all of these conditions. The UI is a convenience; the database RPC remains authoritative.

## 6. Work orders and quantity allocation (Phase 1 implemented on Test)

### `work_orders` — implemented
- Exactly one `customer_id`; customer order reference, optional external ERP/TMS identity, requested delivery window, notes and audit metadata.
- Idempotency identity by fleet + request key, actor and exact request payload. Optional external source/order identity is unique within a fleet.
- Controlled lifecycle: draft → confirmed → cancelled. Cancellation is blocked while active shipment-line allocations remain. Fulfillment/POD state is not inferred from allocation in this phase.

### `work_order_lines` — implemented
- Work-order line number, item/product code, description, unit and ordered quantity (`numeric(14,3)`).
- Prefer item code + unit for matching. Description-only matching requires human review.

### `work_order_line_allocations` — implemented
- Explicitly maps a work-order line to an existing customer shipment line and quantity.
- A work order may be allocated across several shipments; a shipment line may receive allocations from several work orders only when the same customer, unit and remaining quantities validate.
- Allocation RPC locks the work order, work-order line, shipment and shipment line before checking aggregate active allocations. Release RPC follows the same work-order-first lock order before locking the allocation and shipment, avoiding release-vs-allocation deadlocks. This serializes competing changes and prevents over-allocation under concurrent requests.
- Active allocations cannot exceed either the ordered quantity or shipment-line planned quantity.
- Cross-customer, cross-fleet, mismatched-unit and mismatched item-code allocations fail at the database layer. Description-only matching requires a human review reason.
- Pre-execution release requires a reason, is blocked after shipment execution or run assignment, and leaves the original allocation/audit history intact.

### Implemented RPC surface
- `create_work_order`: role-checked, exact-payload idempotent creation of a customer-scoped order and its lines.
- `confirm_work_order`: confirms only a non-empty draft.
- `cancel_work_order`: owner/fleet-manager only, requires a reason and refuses cancellation while active allocations remain.
- `allocate_work_order_line_to_shipment_line`: dispatcher/manager/owner only; same customer/fleet, unit and item checks; bounded quantities and immutable audit.
- `release_work_order_line_allocation`: requires a reason and allows release only before shipment execution/run assignment.

All work-order tables have RLS enabled and forced. Browser clients have read-only grants for permitted commercial roles; all writes use narrowly scoped RPCs. Drivers cannot read work-order or allocation records. The idempotency binding table has no client access.

## 7. Required invariants

1. A customer shipment, shipment stop and delivery proof each resolve to exactly one customer.
2. A daily run has exactly one vehicle and one driver; it can contain shipment stops for many customers.
3. A physical run stop can group multiple customer shipment stops only at the same normalized address and run date.
4. A shipment stop belongs to at most one daily run at a time.
5. Every attached shipment belongs to the same fleet and is assigned to the run's driver and vehicle.
6. Every pending delivery stop of an open shipment attached to a run must be included before activation. A shipment is assigned to one run as a whole in this phase; if an order must be fulfilled across different days/runs, create separate customer shipments with explicit quantities and link them later through work-order line allocations.
7. Driver access is limited by existing assigned-driver RLS; commercial master and audit records remain role-restricted.
8. Delivery proof, recipient, signature, photos, GPS evidence, exceptions and delivery note remain specific to one customer stop.
9. Customer/site edits never rewrite historical dispatched/completed stop snapshots.
10. Every attach/detach action is authorized and audited; audit events are immutable.
11. No silent dispatch, route override or safety-critical automation. Human approval remains required.

## 8. Compatibility and migration

- Existing single-customer shipments remain valid and readable.
- Legacy shipments without `customer_id` cannot be attached to the new customer distribution workflow until reviewed and linked to a customer.
- Existing `daily_work_plans` and their measured load events are reused; no duplicate route/load subsystem is created.
- Existing `shipments.customer_id` and `customer_name` snapshot are not removed or reinterpreted.
- A shipment assigned to a run must use the run's driver and vehicle. Vehicle/driver changes are blocked while linked to a run unless the run is edited through the controlled lifecycle.
- One shipment's pending delivery stops must stay on the same run in this phase. Split multi-day fulfilment into separate shipments; do not split one shipment across multiple runs by bypassing the database guard.
- No automatic backfill of historical assignments; ambiguous records require human review.

## 9. Security and authorization

- Commercial customer/work-order reads: owner, fleet_manager, dispatcher.
- Run planning and shipment assignment: owner, fleet_manager, dispatcher.
- Driver reads: only assigned run, its physical stops, assigned shipments and the necessary proof fields.
- RLS enabled and forced on new tenant tables; direct client writes revoked.
- Writes through narrowly scoped security-definer RPCs with fixed `search_path`, `auth.uid()`, fleet-role checks, same-fleet composite FKs and append-only audit events.
- Existing measured-weight validation remains authoritative; item counts never imply kilograms.

## 10. Financial and enterprise boundary

This phase captures order, run execution and delivery facts only. Daily-stop kilogram measurements are aggregate physical-stop measurements; they are not automatically allocated across the customer shipments at that address. Do not infer per-customer weight or cost from cartons/units. Customer-level weight and cost allocation requires verified item weights or explicit line-level weight allocation in a later phase. Do not invent prices, VAT, revenue recognition, costs or profit. Later financial layers must distinguish quote/contract value, earned revenue policy, invoicing, cash collection, currency/FX, tax basis and verified actual costs.

For large customers, integrate with existing ERP/TMS through external IDs, staged imports, reconciliation and controlled cutover. Do not require rip-and-replace.

## 11. Verification status

- The new migration was executed together with the customer master migrations inside a rollback-only transaction on the dedicated Supabase Test project.
- The rollback-only multi-customer SQL integration fixture passed eleven scenarios: multiple customers at one physical stop; activation gating for unassigned shipments/stops; schedule-date, address and duplicate-assignment rejection; driver authorization/RLS; GPS trip start after pre-trip inspection; driver delivery progression during the active GPS trip; trip completion closing the daily run after physical stops are resolved; GPS location capture on the daily-run trip; rejection of trip closure while stops are pending; validation of skip reasons; immutable shipment-link and skipped-stop audit histories; and releasing an undelivered stop from a completed run for rescheduling.
- Post-rollback verification confirmed the new join/audit tables, customer master table and shipment customer column were absent, and no synthetic test fleet persisted.
- GitHub Actions full unit/safety suite and production build remain the required branch checks before review; no schema was persistently applied.

## 12. Acceptance tests

- One daily run contains at least three shipment stops for three different customers.
- Two customer shipment stops can be grouped at one physical address without merging their cargo or proof records.
- A shipment stop cannot be attached to two runs.
- Cross-fleet links, customerless legacy shipments, wrong-address stops, wrong driver/vehicle assignments and non-delivery stops are rejected.
- A run cannot activate with an open shipment assigned to its vehicle that is not attached to the run.
- A run cannot activate while any pending delivery stop of an attached shipment remains outside that run.
- Attached shipments can progress to delivery while the run and its GPS trip are active; new/unlinked shipments cannot bypass the vehicle reservation.
- GPS trip can start only after pre-trip checklist and driver/vehicle compliance checks; finishing the trip closes the daily run only after each physical stop is completed or skipped with a reason.
- Driver cannot read commercial master, another fleet or an unassigned run.
- Detach is allowed before activation, or after a run is cancelled/completed for an undelivered stop; reason and immutable event are required.
- Historical snapshots remain unchanged after customer/site edits.
- All database integration tests run in rollback-only Test transactions before any persistent Test rollout.

## 13. Explicit non-goals

- No pricing, VAT, invoice issuance, payment collection or profit claims.
- No automatic dispatch or autonomous safety decisions.
- No production schema changes or deployment.
- No destructive rewrite of existing shipment, proof, trip or daily-load records.
