# TruckSafe Multi-Customer Distribution and Work-Order Architecture

**Status:** Architecture decision and implementation plan. No schema migration or production change in this commit.  
**Branch:** `feature/multi-customer-route-foundation-2026-12`  
**Supersedes:** The single-customer-per-shipment route assumption in the prior proposal.

## 1. Confirmed operating requirement

One truck can leave the depot on one distribution run and deliver goods to multiple different customers. Each customer must retain separate order, cargo, delivery evidence and commercial reporting. A single vehicle trip must not be represented as one customer-owned shipment.

Example: one distribution run contains customer A's delivery, customer B's delivery and customer C's delivery. Each destination has its own stop, allocated items/quantities and delivery proof.

## 2. Canonical domain separation

Keep three independent concepts:

1. **Customer order / work order** — belongs to exactly one customer. It is the commercial request and ordered quantities.
2. **Customer delivery / shipment** — belongs to exactly one customer. It carries that customer's goods and has one or more delivery stops/sites for that customer. Delivery notes and proofs remain customer-specific.
3. **Distribution run / truck trip** — belongs to one fleet, one vehicle and (when assigned) one driver for a scheduled operational run. It groups shipments for multiple customers and defines the actual stop sequence.

The intended relationship is:

`Customer → Work Order → Work-Order Lines → Customer Shipment → Shipment Lines / Customer Stops → Delivery Proof`

and separately:

`Distribution Run → Run Stops → Shipment Stops`

A distribution run may include many customer shipments. A customer shipment must never be relinked to a different customer merely to make consolidation possible. A shipment may be split over multiple distribution runs when operationally necessary, subject to explicit quantities and immutable events.

## 3. Reuse existing structures

- `customers` and `customer_sites` remain the canonical fleet-scoped customer and destination master.
- `work_orders` and `work_order_lines` represent the commercial order, not a vehicle trip.
- `shipments`, `shipment_lines`, `shipment_stops`, `shipment_stop_lines`, and `shipment_stop_events` remain the customer-specific delivery and execution model.
- `delivery_proofs`, `delivery_notes`, and their correction/cancellation records remain the evidence of delivery. Each proof/document is scoped to the customer shipment stop, never to the whole multi-customer trip.
- `daily_work_plans` remain the existing day-planning and load-safety workflow. They must not silently become customer orders or duplicate the shipment model. Evaluate whether a daily work plan should reference a distribution run in a later, explicit integration.
- Existing `shipments.customer_id` remains a single-customer reference. This is correct for a customer shipment, not for a distribution run.

## 4. Distribution-run model

Proposed additive entities (names are provisional until reconciled against all migrations and existing workflows):

### `distribution_runs`
- `id`, `fleet_id`, scheduled date/time, status, optional run code, notes, created/updated metadata.
- Assigned `vehicle_id` and `driver_id` belong here as the source of truth for the trip.
- Composite unique keys and foreign keys enforce same-fleet vehicle, driver and run references.
- Lifecycle should be explicit (draft, planned, dispatched, in_progress, completed, cancelled); state transitions go through audited RPCs.

### `distribution_run_shipments`
- Links one customer-specific shipment to a distribution run.
- Contains `fleet_id`, `distribution_run_id`, `shipment_id`, sequence/dispatch metadata and actor timestamps.
- Same-fleet composite foreign keys.
- Prevent duplicate active assignment of the same shipment to overlapping runs unless an explicit split-fulfilment allocation model is implemented.
- Do not duplicate shipment lines or customer details in this link.

### `distribution_run_stops`
- Defines the ordered stop list for the run and references existing `shipment_stops`.
- One run stop references one customer shipment stop, with a stable sequence number and optional operational ETA/window snapshot.
- A run may therefore contain stops belonging to different customers, while each stop retains its own shipment/customer identity.
- Enforce that the referenced shipment stop belongs to a shipment attached to the same run and fleet; use database constraints/RPC validation, not client-side assumptions.
- Preserve the stop address snapshot and historical delivery evidence. Editing a customer site later must not rewrite a dispatched/completed stop.

If the current schema's stop model cannot safely represent a one-customer delivery stop, extend it additively; do not create a parallel proof-of-delivery subsystem.

## 5. Work-order model and quantity allocation

### `work_orders`
- Exactly one `customer_id`; customer reference, external ERP/TMS identity, delivery window, priority, status, notes and audit metadata.
- Idempotency identity by fleet + source system + external order ID (plus request idempotency key for writes).
- Explicit lifecycle: draft, confirmed, partially_fulfilled, fulfilled, cancelled.

### `work_order_lines`
- Work-order line number, item/product code, description, unit and ordered quantity (`numeric(14,3)`).
- Prefer item code + unit for matching. Description-only matching requires human review.

### `work_order_line_allocations`
- Explicitly maps a work-order line to a customer shipment line and quantity.
- A work order may be fulfilled over several customer shipments and several distribution runs.
- A shipment can contain multiple work orders only when they belong to the same customer and line-level allocations are explicit.
- Lock both source rows in a deterministic order; validate matching item/unit and remaining quantities.
- Never allow aggregate allocation to exceed either the ordered quantity or the shipment-line planned quantity, including concurrent requests.
- Cross-customer work-order/shipment allocations must fail at the database layer.

## 6. Required invariants

1. A customer order, customer shipment, shipment stop and delivery proof each resolve to exactly one customer.
2. A distribution run may include shipments/stops from multiple customers.
3. Every shipment in a run belongs to the same fleet as the run.
4. A run stop references a real shipment stop already attached to a shipment in that same run.
5. The driver sees only the assigned run and its operational stops/cargo; commercial customer master and prices remain role-restricted.
6. Delivery proof, recipient, signature, photos, GPS evidence, exceptions and delivery note remain specific to one customer stop.
7. Customer/site/order edits never mutate historical dispatched or completed delivery snapshots.
8. A customer shipment cannot be assigned to two active runs without explicit split quantities.
9. A shipment cannot be relinked across customers after it has operational or proof history.
10. Every create/assign/resequence/dispatch/cancel action is authorized, idempotent where retryable, and audited.

## 7. Migration and compatibility plan

The current feature branch contains an early customer-aware shipment UI/RPC that requires one customer at shipment creation. That implementation is **not sufficient for the confirmed multi-customer-trip requirement** and must not be merged or deployed as the final route model.

Implementation must be staged:

1. Inventory all migrations, RPCs, RLS policies, driver screens, route planning, stop results, delivery proof/document snapshots, vehicle reassignment, and import workflows that read/write `shipments.customer_id`, shipment driver/vehicle assignments, or `shipment_stops`.
2. Add distribution-run schema and audited RPCs without deleting or rewriting existing customer shipment/proof history.
3. Build run planning UI: choose a vehicle/driver, add multiple customer shipments, order the stops, and validate load/capacity/time constraints.
4. Update driver experience to show one run with customer-separated stops and cargo, while keeping customer-facing proof isolated by stop.
5. Add migration/backfill only where historical data is unambiguous. Ambiguous legacy records require review; never guess a customer or rewrite snapshots.
6. Introduce a compatibility period for existing single-customer shipment creation. New trip planning must create/attach customer shipments to a distribution run; legacy shipment screens must not be presented as multi-customer runs.
7. Test all RPC/RLS behavior in rollback-only Test transactions. Production migration requires separate explicit approval.

Do not drop `shipments.customer_id` or its audited RPCs merely because trips are multi-customer. The customer link is still required on each individual customer shipment.

## 8. Security and authorization

- Commercial work-order and customer master reads: owner, fleet_manager, dispatcher.
- Work-order draft create/edit: owner, fleet_manager, dispatcher.
- Run planning and shipment assignment: owner, fleet_manager, dispatcher, with role-specific transition restrictions.
- Driver access: only assigned run, its ordered stops, and necessary cargo/proof fields. No direct commercial master or pricing access.
- RLS enabled and forced on new tenant tables; direct client writes revoked.
- Writes through narrowly scoped security-definer RPCs with fixed `search_path`, `auth.uid()`, fleet-role checks, same-fleet composite FKs, idempotency and append-only audit events.
- No silent dispatch, route override or safety-critical automation. Human approval required.

## 9. Financial and enterprise boundary

This phase captures orders, run execution and delivery facts only. Do not invent prices, VAT, revenue recognition, costs or profit. Later financial layers must distinguish quote/contract value, earned revenue policy, invoicing, cash collection, currency/FX, tax basis, and verified actual costs.

For large customers, integrate with existing ERP/TMS through external IDs, staged imports, reconciliation and controlled cutover. Do not require rip-and-replace.

## 10. Acceptance tests

- One distribution run contains at least three shipments for three different customers.
- Driver receives one run with ordered stops, but each stop exposes only its own customer's cargo and proof context.
- A run cannot include a shipment from another fleet.
- A run stop cannot reference a stop from a shipment not attached to that run.
- Delivery proof/document for customer A cannot contain customer B's items, recipient, signature, photos or stop.
- Work-order allocation across several shipments/runs works with exact quantity accounting.
- Cross-customer work-order/shipment allocation is rejected.
- Concurrent allocation cannot oversubscribe ordered or shipment quantities.
- Duplicate requests do not create duplicate runs, links, shipments or proofs.
- Driver cannot read commercial master, other fleets, or unassigned runs.
- Historical snapshots remain unchanged after customer/site edits.
- Legacy single-customer shipments remain readable and are not silently converted to runs.
- All database integration tests run in rollback-only Test transactions before any persistent Test rollout.

## 11. Explicit non-goals for this phase

- No pricing, VAT, invoice issuance, payment collection or profit claims.
- No automatic dispatch or autonomous safety decisions.
- No production schema changes or deployment.
- No destructive rewrite of the existing shipment/proof model.
