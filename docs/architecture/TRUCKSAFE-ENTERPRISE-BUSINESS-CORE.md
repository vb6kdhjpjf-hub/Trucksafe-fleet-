# TruckSafe Enterprise Business Core — Architecture RFC

**Status:** Customer master, multi-customer distribution and work-order spine implemented on the dedicated Test project; later finance phases remain design proposals  
**Branch:** `feature/multi-customer-route-foundation-2026-12` (stacked on the customer-master foundation)  
**Baseline:** `64bcbf6588f2216286e996c2fd3c0a6c0985927e`  
**Scope:** Tenant-safe commercial records and job-level profitability, layered onto existing fleet operations.

## 1. Product outcome

TruckSafe must connect commercial intent to operational execution and verified financial outcome:

Customer / contract → quote → accepted work order → existing shipment(s) and work plan(s) → delivery proof → attributed costs → invoice / payment → expected-versus-actual margin → explainable recommendation.

The system must not claim a job is profitable when revenue or material cost data is missing. Every result carries a completeness state, currency, calculation version, and traceable source records.

## 2. Existing model reuse — do not duplicate

The current schema already contains:

- `fleets`, `fleet_members`, `vehicles`, and `drivers` as the tenant and resource foundation.
- `shipments`, `shipment_lines`, `shipment_stops`, `shipment_stop_lines`, and `shipment_stop_events` for cargo and delivery execution.
- `daily_work_plans`, `daily_work_stops`, and `daily_load_events` for measured daily work, load control and the multi-customer distribution manifest.
- `daily_work_stop_shipment_stops` links one physical unload stop to several customer-specific shipment stops without merging customer cargo or delivery proofs.
- `trips.daily_work_plan_id` links the GPS-tracked trip to the daily distribution run; legacy task trips continue to use `task_id`.
- `delivery_proofs`, `delivery_notes`, and `delivery_note_adjustments` for proof and immutable delivery documents.
- `fuel_entries` for fuel transactions.
- `enterprise_import_*` tables for a test-only import foundation.

Do not create a second shipment, stop, driver, vehicle, fuel, or proof-of-delivery model. The commercial layer references existing records using fleet-scoped foreign keys.

As of this branch, `20261217050801_add_commercial_customer_master.sql` adds the canonical `customers`, `customer_sites`, `customer_external_refs`, and immutable `customer_audit_events` tables plus a nullable, fleet-scoped `shipments.customer_id`. The legacy `shipments.customer_name` remains an operational snapshot; no automatic identity backfill or merge by display-name equality is permitted. `20261217050810_add_shipment_customer_idempotency.sql` adds a customer-aware shipment creation wrapper that binds customer identity to the existing shipment idempotency key and preserves the original customer-name snapshot on retries. Extend these tables and functions; do not create a second customer master.

## 3. Proposed bounded contexts and tables

The customer master, customer-specific shipment link, multi-customer daily distribution run/GPS trip linkage, and Phase 1 work-order spine are implemented on the current development branch and dedicated Test project. Contracts, pricing, quotes, cost ledger, invoicing, payments and profitability remain proposals and require separate accounting, authorization and migration review.

### A. Customer and commercial master data

- `customers` (implemented): fleet-scoped customer code, display/legal names, contact name, phone, email, notes, active/archived status, timestamps.
- `customer_sites` (implemented): fleet-scoped delivery sites with address, city, postal code, contact details, delivery instructions, and an active flag.
- `customer_external_refs` (implemented): source system + external customer ID mapping, unique within fleet/source.
- `customer_audit_events` (implemented): append-only customer, site, and shipment-link audit trail; direct client writes are revoked.

Use composite unique keys `(fleet_id,id)` and composite foreign keys for tenant consistency. External identifiers are not globally unique across fleets.

### B. Agreements and pricing

- `customer_contracts`: customer, contract reference, valid-from/to, status, currency, payment terms, approval state, source document reference.
- `contract_rate_cards`: versioned rate rules (per stop, km, pallet, tonne, hour, waiting time, return, surcharge); explicit unit and effective period.
- `contract_rate_card_items`: typed, validated rate components; no arbitrary executable formulas from user input.

Rate changes are versioned. A quote/order snapshots the exact contract and rate-card revision used, so later price changes cannot rewrite historical expected revenue.

### C. Quotes and work orders

- `commercial_quotes`: customer, quote number, state, validity, currency, revision, estimated revenue and assumptions.
- `commercial_quote_lines`: service, quantity, unit, unit price, tax treatment, discounts and line totals.
- `work_orders` (Phase 1 implemented): one customer, order reference, optional ERP/TMS source identity, requested service window, notes and controlled draft/confirmed/cancelled lifecycle. No pricing or revenue fields are populated in this phase.
- `work_order_lines` (Phase 1 implemented): explicit item code, description, unit and ordered quantity (`numeric(14,3)`).
- `work_order_line_allocations` (Phase 1 implemented): many-to-many quantity bridge between a work-order line and an existing shipment line. Every allocation is same-fleet, same-customer, unit-compatible and bounded by both source and destination quantities. Description-only matching requires a human review reason.
- `work_order_audit_events` (Phase 1 implemented): append-only lifecycle and allocation history.
- `work_order_request_bindings` (Phase 1 implemented): private idempotency binding; no client access.

A work order may be fulfilled operationally through multiple customer shipments. A shipment line may be allocated across work orders only when explicit quantities remain within both limits. Allocation is planning evidence, not proof of delivery or revenue recognition. No silent double counting.

### D. Cost ledger and allocation

- `cost_transactions`: append-only normalized expense fact; category, amount, currency, occurred_at, supplier, source type/reference, evidence reference, entered_by, verification state.
- `cost_allocations`: allocation of a cost transaction to a work order, shipment, vehicle, or period, with a single explicit allocation basis and amount/quantity.
- `cost_transaction_revisions` or immutable correction events: correction/reversal history; do not overwrite a posted financial fact.

Initial categories: fuel, AdBlue, driver labour, overtime, tolls, subcontracting, loading/unloading, maintenance, tyres, insurance allocation, depreciation/wear, parking, refrigeration/cold-chain, other. Avoid double counting: if a fuel transaction is already directly allocated, it must not also be counted through a vehicle-period allocation.

Existing `fuel_entries` remain the original operational evidence. A controlled adapter/ledger projection references the fuel entry ID and derives the financial amount from verified values; it must not copy and independently mutate the source transaction.

### E. Invoicing and collections

- `sales_invoices`: invoice header, customer, invoice number, issue/due dates, currency, tax summary, status, external accounting-system ID, immutable issued snapshot.
- `sales_invoice_lines`: invoice lines and optional work-order references.
- `payment_receipts`: received payment facts, amount/currency/date/method/reference, external source ID.
- `payment_allocations`: allocation of receipts to invoices; supports partial payments and reconciliation.
- `financial_document_adjustments`: append-only correction/credit/cancellation references.

Do not present a generated TruckSafe record as a legally compliant tax invoice until local legal/accounting requirements and approved invoicing integration are verified. Initial scope can reconcile external invoices and payments.

### F. Profitability facts and explainability

- `job_profitability_snapshots`: immutable calculation snapshot per work order/revision; expected revenue, actual invoiced revenue, recognized revenue policy, direct costs, allocated costs, gross contribution, completeness status, currency, calculation version, calculated_at.
- `job_profitability_components`: component-level evidence and source links used by a snapshot.
- `profitability_exceptions`: missing data, conflicting allocation, stale rate, unverified cost, currency mismatch, late proof, or reconciliation variance.

Use deterministic SQL/server-side calculation with explicit versioning. Store amounts as `numeric` with documented scale, never floating point. Separate quoted, accrued, invoiced, and collected revenue; do not conflate them. Tax is excluded from margin unless the accounting policy explicitly says otherwise. Currency conversion requires a dated, sourced FX rate and must preserve original currency amounts.

## 4. Tenant isolation and authorization

- Every business row includes `fleet_id`; every relationship between tenant-owned rows uses composite foreign keys `(fleet_id, id)`.
- Enable and force RLS where appropriate; deny by default. Policies must call the existing trusted fleet-role authorization helper after verifying its semantics in the target migration history.
- Do not use user-editable auth metadata for authorization.
- Use `TO authenticated` plus fleet membership/role predicates; authentication alone is not authorization.
- Finance read/write roles must be explicit and distinct from dispatcher/driver permissions. Drivers see only assigned operational data, never customer-wide financial ledgers or margin.
- Security-definer functions are avoided unless a reviewed, narrowly scoped requirement exists; any such function must have fixed search_path, explicit auth.uid checks, minimal grants, and adversarial tests.
- Views exposed through the Data API must use `security_invoker = true` where supported, or remain unexposed/revoked.
- No service-role or secret key in browser code.

## 5. Data integrity and audit

- All external imports and write APIs accept an idempotency key scoped to fleet + source + operation.
- Unique constraints protect external references and invoice numbers within the appropriate tenant/legal scope.
- Monetary writes validate positive/negative semantics by transaction type, currency, decimal scale, and permitted state transition.
- Posted invoices, receipts, and cost transactions are immutable; corrections are new linked events.
- Every important transition records actor, timestamp, request/correlation ID, reason, and source.
- Source provenance fields distinguish manual, imported, integration, and system-derived data; include source record ID, observed time, import job, verification status, and confidence where relevant.
- Reconciliation compares imported counts/totals and destination totals before cutover; rejected/ambiguous records remain reviewable.
- Avoid broad cascade deletion for financial history. Prefer restrict and explicit cancellation/reversal.

## 6. Profit calculation contract

For each work order, show at least:

1. **Expected revenue** from the approved quote/contract snapshot.
2. **Actual invoiced revenue** from linked invoice lines.
3. **Collected cash** from payment allocations (cash-flow metric, not revenue).
4. **Direct actual costs** from verified transaction allocations.
5. **Allocated operating costs** with an explicit allocation method and no duplicate source.
6. **Contribution margin** = recognized revenue under the chosen policy minus included costs.
7. **Completeness/confidence** with a list of missing or unverified components.

A result is `incomplete` if required data is absent; `provisional` if data exists but is unverified; `verified` only after defined reconciliation rules pass. Do not replace missing cost with zero. Show both absolute amount and margin percentage, and clearly identify the calculation policy/version.

## 7. Enterprise integration and migration

The existing `enterprise_import_*` schema is a metadata/staging foundation only. It does not yet provide a complete upload, quarantine scanner, worker, commit transaction, reconciliation, or cutover workflow.

Implement in controlled steps:
1. source discovery and mapping preview;
2. file validation, MIME/content inspection, malware scanning and quarantine;
3. deterministic staging with checksums and idempotent chunks;
4. field-level validation and duplicate/identity review;
5. explicit owner approval tied to exact job revision and mapping/schema fingerprints;
6. transactional or resumable application with checkpoints;
7. count/amount reconciliation and delta sync;
8. owner-approved cutover with rollback plan.

Never claim “one-click migration” until these steps are implemented and tested against representative 200+ vehicle datasets.

## 8. Delivery sequence

### Phase 0 — schema and policy verification
- Inventory all migrations and constraints on the target base.
- Verify current role helper signatures, membership semantics, RLS, grants, and existing indexes.
- Verify migration ordering and clean local/Test replay.
- Agree accounting policy for revenue recognition, cost allocation, tax, FX, and margin.

### Phase 1 — customer master and work-order spine
- **Implemented in this branch:** customers, customer sites, external ERP references, immutable audit events, fleet-scoped shipment customer linkage, idempotent customer-aware shipment creation, multi-customer daily runs, customer-specific stop assignment, pre-trip validation and GPS trip linkage.
- **Next:** add quotes, work orders, lines, and work-order↔shipment allocation without duplicating the existing shipment execution model.
- Add RLS, grants, audit, constraints and rollback/forward-fix plan for each new commercial entity.
- Expand the UI only after each server contract is tested.

### Phase 2 — cost evidence
- Add append-only cost transactions and allocations.
- Add controlled fuel-entry projection and duplicate prevention.
- Add labour/overtime and other cost capture with source provenance.

### Phase 3 — invoice and payment reconciliation
- Import/record external invoice and payment references.
- Reconcile partial payments, credit notes and variances.
- Do not become a tax-invoice issuer in this phase.

### Phase 4 — profitability snapshots and owner dashboard
- Deterministic calculations, completeness labels and component drill-down.
- Compare planned vs actual and surface only evidence-backed exceptions.
- Test cross-tenant isolation and scale before pilot.

### Phase 5 — enterprise pilot
- Integrate with one customer's existing ERP/TMS/accounting system.
- Start read-only or shadow mode, reconcile totals, then expand after written sign-off.

## 9. Required tests before any migration is considered ready

- Clean database replay and upgrade from the supported baseline.
- Cross-fleet read/write attempts for every new table and RPC.
- Role matrix tests for owner, finance, fleet manager, dispatcher, safety manager, and driver.
- Duplicate idempotency key, duplicate external ID, duplicate invoice number, and replayed import chunk.
- Concurrent work-order allocation and invoice/payment allocation race tests.
- Decimal precision, tax rounding, FX rate date, negative adjustment, partial payment and reversal tests.
- Missing/stale/unverified fuel and expense evidence tests.
- Prevent double-counting when fuel is directly allocated and also eligible for vehicle-period allocation.
- Immutable posted financial record tests.
- Query plans and pagination tests on large tenants.
- Data API exposure and view security review.
- No Production database access or deployment as part of this RFC.

## 10. Explicit non-goals for this change

- No Production schema changes or data access.
- No production deploy.
- No merge to Main or PR30.
- No live accounting/tax-invoice issuance.
- No autonomous dispatch, route changes, payment approval, or safety-critical AI action.
- No claim that competitors lack similar features; differentiation must be proven in customer pilots.

## 11. Exit criteria for implementation

The first implementation PR is ready for review only when the customer/work-order schema, tenant-safe shipment linkage, role matrix, deterministic migration tests, and a thin end-to-end test are complete. Financial dashboards must wait until cost and revenue provenance are implemented; no fabricated margin tiles.


## 12. Repository verification findings (2026-12-17)

The following details were checked against the current product branch's migration files, application authorization helpers, and tests. They are implementation constraints, not assumptions:

- `shipments` already has tenant-scoped composite keys for its child records and same-fleet references to drivers and vehicles. The commercial layer should add a customer reference without removing the existing `customer_name` snapshot.
- `shipments` currently has read policies for authorized fleet roles and assigned drivers; direct authenticated table mutations are revoked, with controlled RPCs used for writes. New commercial mutations should follow this controlled-write pattern rather than granting broad browser table writes.
- The observed fleet-wide operational roles include `owner`, `fleet_manager`, `dispatcher`, and `safety_manager`; drivers receive assignment-scoped access in relevant workflows. Do not assume a `finance` or `accountant` role already exists. A finance-role proposal must be checked against the authoritative membership schema, app role validators, and all authorization tests before it is introduced.
- The fuel ledger migration explicitly labels itself isolated-Test-only. Its original policies allow owner/fleet_manager access; a later migration revokes update/delete and leaves select/insert. Do not treat this as a verified Production capability or build a Production dependency on it until environment rollout is independently confirmed.
- The enterprise import migration is also explicitly Test-only. The reference proposal and tests deliberately keep staging payloads inaccessible to authenticated clients and withhold client write grants. Preserve that posture.
- The import authorization tests currently authorize enterprise migration for fleet owners only and explicitly reject fleet_manager. Keep owner approval as the baseline until a separately reviewed role/approval policy changes it.
- Existing delivery proofs and delivery notes use immutable records with append-only correction/cancellation events. Financial posting should follow the same append-only principle.
- The current repository contains a tested import schema contract and tests for fail-closed authorization; extend those tests for commercial data rather than replacing their security approach.

### Open decisions before the first SQL migration

1. Confirm the authoritative fleet membership role constraint/type and every application role validator. Decide whether finance is a new role or a permission capability; do not add a role by guesswork.
2. Confirm whether the fuel ledger exists only in isolated Test or has a separately approved rollout. The migration itself is not evidence of Production availability.
3. Decide whether a commercial work order maps to one shipment or many. The proposal supports many-to-many only with explicit allocation controls; implementation must enforce allocation totals transactionally.
4. Decide revenue recognition and cost inclusion policy with real accounting examples. Invoiced, accrued, collected and quoted values remain separate.
5. Decide whether customer sites are first-class delivery addresses or whether the existing shipment stop address snapshot remains the execution source. Prefer a site reference plus immutable address snapshot.

No schema changes should begin until these five decisions are resolved against the authoritative schema and a representative pilot workflow.


### Role validator confirmation

The application source `lib/fleet-membership.mjs` explicitly defines the supported roles as `owner`, `fleet_manager`, `dispatcher`, `safety_manager`, and `driver`. There is no `finance` or `accountant` role in that authoritative application allow-list. Therefore the first commercial release must not introduce policies that assume such a role exists. Before adding one, update the central role contract, database constraints/types (once located and verified), UI visibility, API authorization, and tests together. A permission capability may be safer than expanding the global role list, but this requires a deliberate authorization design.


## 13. Current implementation status — 2026-12-17

The development branch now contains the existing commercial customer-master migration plus a follow-on extension for idempotent customer-linked shipment creation. A responsive customer/site workspace is wired to the existing RPCs, and the shipment creation form now requires an active customer and calls the customer-aware wrapper. The legacy shipment name remains unchanged as a snapshot.

The SQL integration suite was executed against the isolated Supabase Test project inside an explicit transaction and rolled back. All 15 scenarios passed, including tenant isolation, driver access denial, audit immutability, case-insensitive customer-code uniqueness, shipment linkage, idempotent retry after a customer rename, and rejection of customer/payload changes under a reused key. No Production database was accessed or changed.

Not yet implemented: quotes, contracts, work orders, cost ledger, invoices, payments, profitability snapshots, ERP import commit workflow, or any Production rollout. The current PR remains Draft and unmerged.
