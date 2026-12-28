# Profitability engine readiness audit — 28 December 2026

Branch: `security/clamav-ui-cutover-live-2026-12-28`

Status: repository inspection and documentation only. No application code, database, customer data or deployment was changed.

## Existing building blocks

### Commercial revenue inputs
- Fleet-scoped customer master and customer sites exist.
- Commercial items and effective-dated base/customer price lists exist.
- Customer-specific price list takes precedence over the active default base list.
- Work-order lines have pricing source/status, VAT treatment, generated net/VAT/gross totals, and price snapshots.
- Price overrides require owner/fleet-manager authority, a reason and an audit event.
- Confirmed work-order line price snapshots are protected from later mutation.
- Shipment/cargo records and multi-customer distribution-run linkage exist.

These are important prerequisites for revenue measurement, but a price list is not revenue and a draft work order is not earned revenue.

### Direct operating costs
- Trip expenses are recorded through server RPCs with idempotency keys and audit events.
- Shared trip expenses can be allocated using GPS segments, customer stop timing and planned remaining cargo weight.
- Direct shipment expenses require a reason and exact shipment/run linkage.
- Automatic allocation fails closed when GPS coverage, cargo weights or delivery evidence are incomplete, or a partial delivery makes remaining cargo uncertain.
- Allocation uses cent-level reconciliation so allocated totals match the source expense.
- Fuel entries and full-to-full efficiency metrics exist separately.
- Maintenance and safety/incident data are separately reportable.

## Confirmed product gap

The current `app/trip-costs/page.js` is an expense register and allocation screen. It reports total recorded trip expenses and unallocated amounts. It does not calculate customer revenue, gross margin, contribution margin, net profit, cost per delivered unit, or profit by vehicle/driver/route.

The current `app/reports/page.js` is a trip/driver/vehicle/maintenance/incident operations report. It does not present customer revenue or profitability.

No verified end-to-end accounting projection currently joins:
- confirmed/priced work-order lines;
- actual delivered quantities and accepted proof;
- credit/reversal/partial-delivery adjustments;
- customer-specific price/VAT snapshots;
- direct and shared trip cost allocations;
- fuel and AdBlue consumption without double-counting pump purchases;
- maintenance, tolls, wages/benefits and other attributable operating costs;
- invoice/credit-note/settlement state.

Therefore TruckSafe must not yet claim to calculate a company's actual profit or customer margin. Current data supports parts of a future operational contribution model only.

## Critical accounting rules before implementation

1. **Revenue recognition basis:** distinguish quoted, ordered, dispatched, delivered, accepted, invoiced, credited and paid amounts. Never count a draft or undelivered order as earned revenue. Define the selected business policy and make it visible in each report.
2. **Delivered quantity:** use verified delivery acceptance and actual accepted quantities, not only planned shipment quantity. Partial delivery must leave the undelivered balance out of recognized revenue until later accepted or explicitly cancelled.
3. **Price snapshot:** use immutable work-order line price/VAT/currency snapshots applicable to the order. Do not reprice historical work using today's price list.
4. **VAT and currency:** calculate net revenue, VAT and gross totals separately. Do not mix VAT-inclusive and VAT-exclusive costs or aggregate unlike currencies. FX needs a dated, sourced rate and explicit reporting currency.
5. **Fuel accounting:** a fuel purchase is a cash/stock acquisition, not necessarily fuel consumed on that trip or period. Use full-to-full consumption intervals and a documented allocation policy; prevent counting both pump purchase and allocated consumption as separate expense.
6. **Shared trip costs:** preserve current audited GPS/weight allocation and its uncertainty labels. Do not silently distribute blocked or unallocated expenses.
7. **Fixed and indirect costs:** driver wages, insurance, leasing/depreciation, permits, dispatch overhead, warehouse/yard, financing and tax are not fully represented by trip expenses. Separate direct contribution margin from fully loaded profitability.
8. **Corrections:** append immutable credit, reversal and adjustment events with actor, reason, original reference and audit timestamp. Never rewrite confirmed historical financial snapshots.
9. **Reconciliation:** every report must show source counts, missing/unpriced/undelivered/unallocated items, stale inputs, and a reconciliation total. Unknown must remain unknown, not zero.
10. **Permissions:** owner/fleet manager and finance roles only for financial totals; dispatcher/driver views must not expose company-wide margin or other customers' commercial terms. Enforce in database/RPC and report queries, not only UI.

## Recommended architecture

### Phase A — trustworthy operational contribution
Build a server-side, fleet-scoped read model/RPC that aggregates by completed distribution trip and customer:
- accepted delivered net revenue from immutable work-order price snapshots;
- directly allocated shipment expenses;
- GPS/weight shared trip-cost allocations;
- verified fuel consumption cost under one explicit allocation method;
- data-quality flags and unallocated amounts.

Return separate values for revenue, direct costs, contribution amount, contribution percentage and confidence/completeness. Require exact currency and reporting period. Include only explicitly supported cost categories and label excluded costs.

### Phase B — fleet economics
Add vehicle and route economics: cost per km, cost per delivered pallet/kg/unit, empty/return distance, utilization, fuel efficiency and maintenance downtime. Keep operational metrics separate from accounting profit.

### Phase C — full company profitability
Integrate wages, insurance, lease/depreciation, permits, external accounting/invoice data and payment settlements. Add period close, reconciliation and immutable adjustments. Only then offer fully loaded profit or forecasted cash flow.

## Tests required before any customer-facing profitability claim

- Delivered vs partially delivered vs rejected vs cancelled revenue recognition.
- Customer-specific and base price-list snapshot precedence.
- VAT-inclusive/exclusive calculations and cent reconciliation.
- Historical report stability after price-list changes.
- Credit note/reversal and adjustment auditability.
- Currency isolation and dated FX conversion if multi-currency is enabled.
- Fuel purchase vs consumed-fuel no-double-counting.
- Direct and shared expense allocation totals reconcile exactly.
- Missing GPS/cargo/price/proof stays explicitly incomplete, never zero.
- Cross-fleet, dispatcher, driver and finance-role negative authorization tests.
- Large-period query performance and deterministic report pagination.

## Release boundary

Do not label the current trip-cost page a profit dashboard. Do not show estimated profit as actual profit. Build Phase A only after confirming the actual delivery-acceptance and work-order completion contracts and the Test migration state. This audit authorizes no hosted schema changes, paid services, Production changes, PR merge or deployment.


## Source-contract verification added after the initial audit

A follow-up inspection of the exact work-order and delivery-acceptance contracts confirms a critical boundary:

- A work-order line can be priced and confirmed, and quantities can be allocated to one or more shipment lines. This is a planning/fulfillment relationship only; allocation does not mean delivered or accepted.
- The delivery-acceptance workflow records delivered, accepted, damaged, rejected and returned quantities separately, in one transaction with stop state and immutable stop event.
- Historical acceptance was not explicitly captured; those rows remain NULL/unknown and the UI labels them as not recorded. Do not reinterpret historical NULL as accepted quantity zero or as fully accepted.
- The documented delivery-acceptance contract explicitly says it is operational proof, not an invoice, tax document, payment, revenue-recognition or profit calculation.
- Work-order confirmation requires approved prices, but confirmation still does not recognize revenue.

This means Phase A must join the active work-order-to-shipment-line allocation with the matching shipment stop-line outcomes, while preserving historical unknowns. A line-level quantity allocation is not enough: the model must establish which stop-line quantities correspond to which allocated order quantity, and prevent counting the same accepted quantity twice across multiple shipments.

### Additional acceptance/revenue gates

Before a revenue projection can be implemented, define and test:
1. A stable relationship from each allocated work-order quantity to the exact shipment stop line(s) that fulfill it.
2. A quantity reconciliation rule for accepted, returned, damaged, rejected and still-undelivered balances across partial and multiple shipments.
3. A policy for when accepted quantities become billable, and a distinct invoice/credit-note lifecycle; do not infer invoice issuance from acceptance.
4. A safe treatment for historical NULL acceptance and legacy shipment records without a work order.
5. Idempotent event sourcing and reversal semantics so replayed delivery events cannot duplicate recognized revenue.

The existing immutable price snapshot is the source for price terms; current price lists must never rewrite historical order values.
