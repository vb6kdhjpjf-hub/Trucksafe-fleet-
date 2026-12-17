# TruckSafe Work-Order Spine — Architecture Proposal

**Status:** Proposal only; no database migration or UI changes in this document.  
**Branch:** \`feature/enterprise-business-core-design-2026-12\`  
**Depends on:** \`20261217100000_add_commercial_customer_master.sql\` and \`20261217120000_add_shipment_customer_idempotency.sql\`.

## 1. Purpose

Connect a customer's commercial order to the existing shipment execution records without creating a second shipment model:

Customer → work order → work-order lines → shipment(s) → shipment lines → delivery proof.

This is the operational spine required before contracts, quotes, costs, invoices, payments, and job profitability can be connected safely.

## 2. Existing structures to reuse

- \`customers\`, \`customer_sites\`, \`customer_external_refs\`, and immutable \`customer_audit_events\` are the canonical commercial customer master.
- \`shipments\`, \`shipment_lines\`, \`shipment_stops\`, \`shipment_stop_lines\`, and \`shipment_stop_events\` are the delivery execution model.
- \`delivery_proofs\` and delivery-note correction events remain the evidence of delivery.
- \`daily_work_plans\`, \`daily_work_stops\`, and \`daily_load_events\` represent a vehicle/day's route and measured load-safety workflow. They are not commercial orders and should not be repurposed as work orders.
- \`shipments.customer_id\` is a single nullable customer reference. New shipment creation now requires an active customer through \`create_shipment_for_customer\`; legacy shipment names remain snapshots.

Do not create a second shipment, shipment-line, stop, driver, vehicle, customer, or proof-of-delivery table.

## 3. Proposed entities

Names and constraints below are a proposal and must be reconciled against the full migration history before implementation.

### A. Work orders

\`work_orders\`
- Fleet-scoped customer commitment.
- \`customer_id\`, customer order/reference number, internal order number.
- Source system and external order ID for ERP/TMS imports.
- Requested delivery window, priority, status, notes, creator and timestamps.
- Status lifecycle: \`draft → confirmed → partially_fulfilled → fulfilled\`, with explicit \`cancelled\` and correction events.
- Unique external identity within \`fleet_id + source_system\`; retries must be idempotent.

\`work_order_lines\`
- Work-order line number, item/product code, description, unit and ordered quantity.
- Quantity uses \`numeric(14,3)\`, matching the existing shipment-line precision.
- Item code and unit are the primary matching keys. Description-only matching must require human review; do not silently match similar text.

### B. Work-order to shipment relationship

\`work_order_shipments\`
- Links a work order to one or more existing shipments.
- A work order may be fulfilled across multiple shipments.
- A shipment may fulfil multiple work orders only when they belong to the same customer and each line allocation is explicit.
- Carry \`fleet_id\` and \`customer_id\` in the link row and use composite foreign keys to both the work order and shipment. This makes cross-fleet and cross-customer linking impossible at the database layer.

\`work_order_line_allocations\`
- Maps a work-order line to an existing \`shipment_lines\` row.
- Stores allocated quantity, unit, actor, timestamp and allocation source.
- A transaction/RPC locks both source lines, verifies matching item code and unit, and checks remaining quantities before inserting.
- Sum of allocations for a work-order line must never exceed ordered quantity.
- Sum of allocations for a shipment line must never exceed planned shipment quantity.
- Concurrent allocation attempts must be serialized with row locks and a deterministic lock order.

### C. Immutable work-order history

\`work_order_events\`
- Append-only events for creation, confirmation, revision, allocation, unallocation, cancellation and fulfilment.
- Store actor, timestamp, request/correlation ID, reason, revision, and field names or source references.
- No browser-originated direct writes. Corrections are new events, not updates to historical events.

## 4. Customer and shipment invariants

1. A work order belongs to exactly one active customer.
2. Every linked shipment must have the same \`fleet_id\` and \`customer_id\` as the work order.
3. A shipment with no normalized customer cannot be allocated until it has been linked through the existing audited linkage RPC.
4. A shipment already linked to another customer cannot be silently relinked.
5. Multiple work orders may be consolidated into a shipment only for the same customer, and only through explicit line-level allocations.
6. Shipment stop addresses and delivered quantities remain operational snapshots. Later edits to customer sites or work-order lines must not rewrite completed delivery evidence.
7. Imported duplicates are identified by source system + external order ID + idempotency key, not by matching customer names or descriptions.

## 5. Authorization model

- Read work orders: \`owner\`, \`fleet_manager\`, and \`dispatcher\`.
- Create and edit drafts: \`owner\`, \`fleet_manager\`, and \`dispatcher\`.
- Confirm, cancel, or override an allocation: \`owner\` or \`fleet_manager\`, with reason and audit event.
- Drivers do not receive work-order or commercial-master access. They continue to see only their assigned operational shipments and stops.
- No new global fleet role is required for this phase.
- RLS is enabled and forced; direct client table mutations are revoked. All writes use narrowly scoped RPCs with fixed \`search_path\`, \`auth.uid()\`, and \`private.has_fleet_role\`.

## 6. Pricing and financial boundary

This phase should capture the order and fulfilment facts only. It must not invent profitability or treat missing prices as zero.

Do not add VAT calculations, revenue recognition, cost allocations, invoice issuance, or margin snapshots until the accounting policy is agreed. The later financial layer should distinguish:
- quoted/contracted amount;
- accrued or earned revenue under the chosen policy;
- invoiced amount;
- cash collected;
- original currency and dated FX conversion;
- VAT/tax basis and tax amount;
- verified actual costs versus estimates.

For ERP/TMS customers, prefer importing and reconciling external order/invoice references rather than replacing their accounting system.

## 7. Required tests before implementation is accepted

- Cross-fleet and cross-customer work-order/shipment links are rejected by composite foreign keys.
- A work order can be partially fulfilled across multiple shipments.
- Multiple work orders for the same customer can be consolidated into one shipment only with explicit line allocations.
- Cross-customer consolidation is rejected.
- Order-line and shipment-line allocation totals cannot be exceeded, including concurrent attempts.
- Replaying an import chunk or create request does not duplicate orders or allocations.
- Revisions and cancellations create immutable events.
- Drivers cannot read commercial work orders or pricing.
- Legacy shipments with no customer link cannot be allocated until an audited link is created.
- All integration tests run in a rollback-only Test transaction before any persistent Test rollout.

## 8. Key business assumption requiring confirmation

The existing shipment model has one \`customer_id\` per shipment. This proposal therefore assumes that a shipment is a delivery to one customer; a route carrying goods for several customers is represented by several shipments grouped into a daily work plan.

If a single shipment record must contain multiple customers, the current customer link is too narrow and the model must be redesigned before implementing work orders. Do not work around this with a free-text customer list or duplicate customer links.
