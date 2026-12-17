# TruckSafe Work-Order Spine — Implementation Record

**Status:** Implemented on `feature/work-order-commercial-spine-2026-12`; migration applied to the dedicated TruckSafe Fleet Test project only. Draft PR; no merge or deployment.

## Scope

Phase 1 connects one customer's commercial work commitment to existing customer-specific shipment lines. It does not replace shipments, daily distribution runs, GPS trips or proof of delivery.

## Data model

- `work_orders`: one fleet and one customer per order; optional customer order reference and external ERP/TMS identity; requested delivery window; notes; draft/confirmed/cancelled state.
- `work_order_lines`: explicit item code, description, unit and ordered quantity using `numeric(14,3)`.
- `work_order_line_allocations`: explicit quantity allocations between one work-order line and one existing shipment line; status active/released; release metadata.
- `work_order_audit_events`: append-only audit of creation, confirmation, cancellation, allocation and release.
- `work_order_request_bindings`: private idempotency table binding fleet, actor, customer, exact payload and resulting order. No client access.

No price, tax, revenue, cost, invoice, payment or profit field is introduced.

## Database API

- `create_work_order`: validates customer, external identity, date window, line count, units and decimal precision. Replaying the same idempotency key with the same actor/customer/payload returns the original order. A changed payload or identity is rejected.
- `confirm_work_order`: confirms a non-empty draft.
- `cancel_work_order`: owner/fleet-manager only; requires a meaningful reason; refuses cancellation while active allocations exist. Draft and confirmed cancellation both retain valid metadata.
- `allocate_work_order_line_to_shipment_line`: requires a confirmed work order; locks order, order line, shipment and shipment line; release follows the same order-first lock sequence to avoid allocation/release deadlocks; enforces same fleet/customer, compatible unit, matching item code when both are present, and aggregate allocation bounds on both order and shipment lines. Description-only matches require a human review reason. Shipment must be planned/assigned and not already attached to a distribution run.
- `release_work_order_line_allocation`: requires a reason and allows release only before shipment execution and route assignment; retains the released allocation and audit history.

## Security

- RLS enabled and forced on all five tables.
- Work orders, lines and allocations are readable only by owner, fleet manager and dispatcher roles.
- Audit events are readable only by owner and fleet manager.
- Drivers receive no commercial work-order reads.
- No authenticated direct table writes; writes use scoped SECURITY DEFINER RPCs with fixed empty search_path, `auth.uid()`, and fleet-role checks.
- Public/anon execute is revoked on all write RPCs.
- Audit events are immutable.
- Tenant-scoped composite foreign keys protect customer, work order, work-order line and shipment-line relationships.

## User interface

The new Hebrew RTL `/work-orders` workspace supports draft creation, line entry, confirmation, customer-filtered shipment allocation, allocation history and reasoned release. It uses the verified fleet workspace and hides the commercial route from drivers. Creation retries use the shared SHA-256 fingerprint/local-storage idempotency helper, scoped by fleet and signed-in user, so a lost response can be safely retried after a page reload. The main navigation, customer page and shipment page link to the work-order workspace.

## Validation

- Both migrations applied successfully to Test; migration history versions `20261217054156` (work-order spine) and `20261217054605` (allocation release lock-order hardening) match the branch filenames exactly.
- A rollback-only Test SQL exercise passed: create customer and shipments, create/replay work order, split one line across two shipments, reject cross-customer allocation, reject over-allocation, block cancellation with active allocations, release allocations and cancel a confirmed order, and cancel a draft order.
- Catalog inspection confirmed RLS enabled and forced on all five tables; anon has no SELECT and authenticated has no INSERT/UPDATE; the private idempotency table has no client access. The five new write RPCs are SECURITY DEFINER with fixed empty search_path, deny anon execution and grant authenticated execution only; the live catalog confirms these grants.
- Supabase issue checks: zero critical findings and zero performance/health warnings. Generic security warnings remain for authenticated SECURITY DEFINER RPCs (including these five intentionally role-guarded API functions) and the Test project's pre-existing disabled leaked-password protection setting. Enable leaked-password protection before any Production rollout.
- The dedicated SQL integration fixture `.github/tests/work-order-commercial-e2e.sql` is registered with the rollback SQL test runner.
- Node contract tests cover database and UI authorization, lifecycle, idempotency, allocation and navigation. Latest CI result is pending until the branch's workflow run completes.

## Deliberate limitations / next phase

- Work-order allocation is a planning relationship; it is not proof that the goods were delivered.
- A work order can be allocated across multiple shipments; no fulfillment state is inferred from allocation. Delivery-proof integration will be a later phase.
- There is no work-order editing after creation in this phase; create, confirm, cancel and allocate are supported.
- Description-only item matching requires explicit human review.
- Financial values, VAT, revenue recognition, costs, invoicing, payments and profit remain out of scope until the source evidence and accounting policy are defined.
- No automatic dispatch or safety-critical decision-making.
