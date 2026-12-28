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


## Fuel and trip-cost source-of-truth audit — Test project

The current implementation was checked against the Test schema and the actual fuel-entry UI/RPC contracts.

### Verified separation and current limitation

- `fuel_entries` records pump-side purchase data: vehicle, optional driver, occurrence time, odometer, quantity, unit price, computed total, energy type and full/partial tank classification.
- The fuel ledger uses ILS presentation and has a separate full-to-full efficiency read model. That model computes fuel consumption across a measured interval; it is not a trip-cost entry.
- `trip_cost_entries` records a separate trip expense with ILS currency, category, amount, vehicle/trip, audit event and idempotency key. Its category constraint currently permits `fuel`.
- `trip_cost_allocations` distributes a trip-cost entry to a customer; it has no foreign key to a `fuel_entries` row.
- There is currently no stable purchase-to-trip-cost reference, receipt fingerprint, fuel-card transaction ID, or documented rule that distinguishes a manual fuel expense from a pump entry.
- Therefore an automatic join or deduplication based on vehicle, date, amount or description would be unsafe. Two real fill-ups can share those values, and one purchase may cover fuel consumed over multiple trips.
- The current fuel UI displays the cost of pump entries and separately displays full-to-full fuel efficiency. The trip-cost ledger can also accept a manually entered fuel category. Until an explicit reconciliation relationship exists, the two totals must not be added together as if independent costs.

### Required accounting treatment

1. Treat pump entries as purchase/cash acquisition records and keep them out of trip-level contribution totals by default.
2. Treat full-to-full intervals as consumption evidence, not an additional purchase expense. Attribute consumed fuel cost once using a documented period/trip method, with an explicit uncertainty state when intervals span trips or vehicles have mixed energy types.
3. Do not allow the same fuel purchase to be independently entered as a trip expense and counted again as consumed fuel. A future reconciliation workflow must link or explicitly classify manual fuel expenses as non-duplicative adjustments.
4. Introduce immutable source references for fuel-card/pump records and trip-cost entries, with actor, reason, timestamp and reversal semantics. Do not use fuzzy matching as the accounting control.
5. Keep AdBlue, electricity and other energy units distinct from liquid-fuel liters; never aggregate unlike units into one consumption metric.
6. Show unreconciled, unclassified and unmatched fuel records as exceptions. Never silently discard them or convert unknown to zero.

### Test-project evidence and limits

At the time of this audit, the Test project returned zero rows in each of `fuel_entries`, `trip_cost_entries`, `trip_cost_allocations` and `vehicle_maintenance_financials`. The schemas, constraints, indexes, RLS policies and server-side allocation function contracts were inspected, but there is no populated Test dataset to validate real-world deduplication or reconciliation totals. This is a schema/code-contract review, not an end-to-end accounting acceptance test.

The Test schema enforces ILS for trip costs and maintenance financial rows. Fuel entries store a unit price and computed total but have no currency column; the UI labels the amount as ILS. This assumption should be made explicit in the database contract before enabling multi-currency fleet support.

### Access and integrity observations

- Fuel entries have authenticated read/insert policies restricted to finance-managing fleet roles; the UI also gates the screen to owner/fleet manager.
- Trip cost entries and allocations expose authenticated read policies to finance managers; creation and allocation are performed through server-side role-checked RPCs.
- Trip-cost creation validates category, amount precision, fleet/trip linkage and idempotency. The allocation RPC requires a completed linked distribution trip and completed customer stops, and blocks incomplete GPS/cargo/delivery evidence.
- No direct table trigger was found on these four financial tables in the Test schema; the reviewed invariants are primarily enforced through constraints, RLS and server RPCs.

### Implementation decision

Do not merge fuel purchase rows into the profitability read model as trip expenses. Phase A should initially include only explicitly allocated trip costs and a separately approved, non-duplicative fuel-consumption allocation source. Until the source-linkage and consumption-allocation contract is implemented and tested, show fuel purchase totals and consumption efficiency as separate operational indicators, not as combined customer margin.

## Shipment UI source-contract review — 28 December 2026

A focused review of the current `app/shipments/page.js` confirms the following client workflow:

- Shipment creation submits a customer ID, optional task ID, driver/vehicle assignment, cargo-line descriptions/units/planned quantities, and stop-level planned allocations through `create_shipment_for_customer`. The browser payload does not itself submit a work-order line ID or a priced quantity allocation. A task may provide an indirect relationship, but that relationship must be proven in the server RPC/schema rather than inferred from the UI.
- Stop-result entry records delivered, accepted, damaged, rejected and returned quantities separately through `record_shipment_stop_result`. The UI rejects accepted + returned quantities above delivered and requires a reason for short, damaged, rejected or not-fully-accepted outcomes. These browser checks are useful usability guards, not a substitute for server-side constraints.
- Delivery proof is issued separately through `complete_delivery_document`, after stop completion. It captures recipient/signature or an authorized exception, pallet exchange, optional photos and device-reported GPS. The printed document explicitly says it is not a tax invoice.
- The delivery-note snapshot contains shipment/customer/stop/cargo/proof information and adjustments. The page presents cancellation/correction as append-only adjustment records; this is not an invoice/credit-note ledger.
- The stop-result UI creates a fresh event key on each submit attempt, unlike shipment creation's persisted idempotency attempt. Before relying on replay protection for revenue, verify the RPC's unique-event semantics and the behavior when a commit succeeds but the response is lost; the UI alone does not demonstrate safe retry identity.
- The current shipment form and displayed delivery note do not expose a customer price, VAT/currency snapshot, billable quantity policy, invoice identifier, credit-note identifier or settlement status. Do not calculate revenue from these screens or infer it from accepted quantities.

### Required next verification

Inspect the exact Test RPC and schema contracts for `create_shipment_for_customer`, `record_shipment_stop_result`, `complete_delivery_document`, work-order line allocation tables and their RLS/constraints. Establish whether a durable, quantity-bounded relation connects each accepted stop-line quantity to exactly one confirmed priced work-order line, including multi-stop and multi-shipment fulfillment. Add replay/lost-response, partial acceptance, return, damage, cancellation and cross-fleet negative tests before implementing a revenue projection.

This is a repository UI-contract review only. It does not establish the hosted Test RPC definitions or prove the end-to-end quantity/revenue linkage. No application code, database, customer data or deployment was changed.

## Test database verification of work-order fulfillment linkage — 28 December 2026

Read-only inspection of the hosted Test project `yxxrgblpqzhnnyojbwcr` adds important precision to the UI review above:

- The Test schema **does** contain `work_order_line_allocations`. It binds a confirmed `work_order_line_id` to a `shipment_line_id` and stores an allocated quantity, status, actor and release metadata. Its foreign keys enforce same-fleet work-order and shipment-line relationships.
- The `allocate_work_order_line_to_shipment_line` RPC requires an active fleet role, a confirmed work order, the same customer and fleet, matching units, item-code consistency (or a human review reason), and locks the order, order line, shipment and shipment line before checking that active allocations do not exceed either ordered or planned quantity. This is a sound allocation foundation.
- The allocation is at **shipment-line** level, not `shipment_stop_line` level. A shipment line can be split across multiple stops; stop outcomes live on `shipment_stop_lines`. The current schema therefore does not itself state which work-order allocation owns each accepted quantity at a particular stop. A future projection must use a deterministic, quantity-bounded allocation rule across all stops and all active work-order allocations, or add an explicit stop-line allocation relation. It must not multiply the full accepted shipment-line quantity by every linked work-order allocation.
- Test row counts at review time: `work_order_line_allocations = 0`, `shipment_lines = 3`, `shipment_stop_lines = 3`. The allocation contract can be reviewed, but no populated order-to-shipment allocation exists in Test to prove reconciliation.
- `record_shipment_stop_result` locks the shipment, stop and each stop line; validates every planned line is represented once; checks quantity precision and bounds; updates stop outcomes and writes a unique `shipment_stop_events(shipment_id,event_key)` event. A repeated event key currently raises `Duplicate shipment stop event` rather than returning the prior result. The UI generates a fresh event key for each submit. If the database commits but the response is lost, the stop is already completed and a retry cannot simply replay the original operation. This is an operational retry/recovery gap; it must be fixed and tested before relying on this workflow for high-volume enterprise delivery evidence.
- `complete_delivery_document` is different: it checks an existing proof event key and returns the original note only when the actor and submitted proof payload match. It locks the shipment and stop and snapshots the proof and cargo quantities. Its GPS classification remains `reported_unverified`; no independent presence verification is implied.
- The inspected write RPCs are `SECURITY DEFINER` with an empty search path and explicit `auth.uid()` plus fleet-role/member checks. This is the expected defense-in-depth shape for these privileged writes; it does not replace separate negative authorization tests.

### Decision

The current design has a real work-order-to-shipment-line quantity allocation, so the gap is narrower than “no linkage.” The unresolved bridge is from that allocated shipment-line quantity to accepted quantities across its stop lines, especially where several work-order allocations share one shipment line or one shipment line is fulfilled at several stops. Keep revenue recognition blocked until that rule, idempotent stop-result replay, and populated Test reconciliation are implemented and tested. No Test rows were written or modified during this inspection.


## Shipment stop retry hardening follow-up — 28 December 2026

The retry gap identified above has since been addressed on the current feature branch and applied to the hosted Test project:

- The Test migration `20261228072810_idempotent_shipment_stop_result_replay` updates `record_shipment_stop_result` to check for an existing event before rejecting a terminal shipment. It returns the original result only when the same authenticated actor, stop, result payload and normalized exception reason are supplied with the same event key. Reuse of a key for a different actor, stop or payload remains an error.
- The shipment UI now persists one attempt per authenticated user, shipment and stop in session storage. Retries reuse the exact original event key, result payload and exception reason; the original quantities are restored to the visible form so the driver does not see editable values that differ from the payload being retried. The stored attempt is cleared only after the RPC reports success and only when the event key matches.
- The helper now fails closed when browser retry storage is missing or unavailable. A contract test was added for missing storage.
- The migration was applied to Test and the hosted function's security-definer status, empty search path, return type and existing grants were checked after application. No shipment/customer rows were intentionally changed.
- The current evidence is migration/code-contract verification. No real shipment was submitted twice to exercise a committed-response-lost scenario, because doing so would mutate Test operational data. Do not describe this as a completed end-to-end replay acceptance test.

The order-to-delivery attribution gap remains open. `work_order_line_allocations` references `shipment_line_id`, while accepted/damaged/rejected/returned outcomes are stored per `shipment_stop_line`. The schema does not yet provide a direct, quantity-bounded mapping from a work-order allocation to the stop-line quantity it fulfils. No revenue projection should be implemented until a deterministic allocation/reconciliation design is proven, including multiple work orders sharing a shipment line, multiple stops, partial deliveries, reversals and legacy unknown acceptance.

The latest CI run after the retry-storage hardening is pending at the time of this documentation update. This follow-up changes no production system and authorizes no merge or deployment.


### Schema verification detail — order allocation to stop outcomes

A read-only information-schema inspection of the Test schema confirms the current relationship:

- `work_order_line_allocations` contains `work_order_line_id`, `shipment_id`, `shipment_line_id` and `allocated_quantity`, plus lifecycle status/release metadata. It does not contain `shipment_stop_line_id` or a stop-level allocated quantity.
- `shipment_stop_lines` references `shipment_line_id` and `stop_id`, and records planned, delivered, damaged, rejected and returned quantities. `accepted_quantity` is nullable, so NULL must remain “unknown/not recorded”, not be coerced to zero.
- A shipment line can be represented at physical stops; the stop-line uniqueness is per `(stop_id, shipment_line_id)`, not per work-order allocation. Therefore joining allocations to stop lines only by `shipment_line_id` can multiply quantities and cannot safely decide which customer order's priced line earned each accepted unit.
- `work_order_lines` already has pricing status/source, currency, unit price, VAT basis, approval metadata and net/VAT/gross line totals. Those fields are not enough to attribute realized delivered revenue until the exact allocation-to-stop relationship and its quantity conservation rules are enforced.

No schema change was made. A future design must model the many-to-many relationship explicitly and enforce per-allocation and per-stop-line quantity ceilings, same-fleet/same-shipment consistency, allocation release/reversal semantics, and idempotent corrections under a canonical transaction lock order. It must also define whether damaged, rejected, returned and unaccepted quantities are billable, and how partial acceptance and later credit notes reverse prior recognized amounts.

## Follow-up: latest CI and accounting lifecycle inventory — 28 December 2026

### CI evidence for the current branch head

GitHub Actions run #1704 (52278685743) for commit a6290112e7234385fbdbab5161c1abc6ec7c396a completed successfully:

- unit-and-safety-tests: passed, including the complete CI test suite, dependency audit, isolated scanner protocol test and Next.js build.
- clamav-live-integration: passed. The job initialized its containers, started the authenticated scanner API and successfully tested actual clean-file and EICAR verdicts through the worker.
- This proves the integration path in the CI container environment. It does not provision or prove a continuously hosted private worker for Preview/Production, and does not authorize enabling the scanner feature flag or changing Storage RLS.

### Order-to-cash schema inventory

A fresh read-only inventory of the hosted Test schema confirms:

- Work-order commercial inputs remain in work_orders and work_order_lines; fulfillment allocation is stored in work_order_line_allocations; physical delivery outcomes and event history are stored in shipment stop tables.
- No public base table matching invoice, credit, payment, receipt, settlement, billing, ledger or tax-document lifecycle was found in this Test schema.
- The public work-order RPC inventory contains create, confirm, cancel, price refresh/override, allocation and allocation release operations. No invoice issuance, credit-note issuance or payment-settlement RPC was found in that inventory.
- Work-order line price snapshot triggers and a confirmation-pricing guard exist. They protect approved commercial terms, but do not create an invoice or establish a tax-document/payment state.
- Existing allocation RPCs serialize work-order and shipment-side allocation updates by locking the work order, order line, shipment and shipment line. Allocation release follows the same documented order-before-shipment pattern. This is useful for planning allocation integrity, but it does not solve stop-level accepted-quantity attribution or create an accounting lifecycle.

### Implementation consequence

Do not infer invoice, credit-note, receivable, paid or settled status from work-order confirmation, shipment completion, delivery-note proof or accepted quantities. The accounting lifecycle is not represented by the inspected Test schema. Before Phase A can claim realized revenue, TruckSafe needs a separately designed billable-event and invoice/credit-note/settlement model (or a verified external accounting integration), with immutable references, idempotency, reversal rules, tax/currency handling, authorization and reconciliation. Until then, the product can report operational fulfillment and priced order commitments separately, but must not label either as invoiced revenue or profit.

This follow-up is based on CI job results and read-only Test schema/function/trigger inventory. No Test business rows were modified. No application code, Production system, merge or deployment was changed or authorized.
## Follow-up: CI run 1705 and fulfillment integrity controls — 28 December 2026

### Latest CI rerun

After the audit documentation commit (25553acf2a2ea81c174e865bf58db474f5e083e3), GitHub Actions run #1705 (52279092556) completed successfully:

- unit-and-safety-tests: success; locked dependency installation, production dependency audit, complete CI test suite, isolated scanner protocol test and Next.js build all passed.
- clamav-live-integration: success; container initialization, FreshClam reload, authenticated scanner API startup and actual clean/EICAR verdict checks through the worker all passed.
- This remains CI-container evidence only. A privately hosted Preview/Production worker is still not provisioned; the feature flag must remain OFF and the final Storage RLS cutover must remain unapplied until hosting, legacy backfill and reconciliation gates are complete.

### Additional Test schema integrity checks

Read-only inspection of constraints and indexes confirms:

- Active work-order allocations are uniquely constrained per fleet, work-order line and shipment line. Separate indexes support active allocation sums by order line and shipment line.
- Allocation foreign keys bind the work-order line and shipment line to the same fleet and shipment identifiers; shipment line deletion is restricted while an allocation exists.
- The allocation RPC locks the work order, order line, shipment and shipment line before checking both order-side and shipment-side quantity ceilings. Release uses the work-order-first lock sequence and only permits release before shipment execution starts.
- Stop outcomes are constrained so accepted quantity cannot exceed delivered quantity and accepted plus returned cannot exceed delivered; delivered plus damaged plus rejected cannot exceed planned quantity. Accepted quantity remains nullable for legacy/unknown rows.
- Stop-line identity is unique per stop and shipment line, while the allocation identity is at shipment-line level. This confirms the missing bridge is not a missing uniqueness constraint: it is the absent explicit distribution of each work-order allocation across the shipment's stop-line outcomes.
- Stop-result events have a unique (shipment_id, event_key) key and a same-fleet/same-shipment/same-stop foreign-key relationship. The replay function verifies actor, stop, exact JSON results and normalized exception reason before returning a replay.
- The reviewed allocation and stop-result RPCs are executable by authenticated users but perform explicit fleet-role/assigned-driver checks inside SECURITY DEFINER functions with an empty search_path. The existence of EXECUTE permission is not itself a fleet authorization bypass; negative authorization tests remain required.

### Remaining engineering boundary

Do not add a guessed join from allocation rows to stop-line rows. A future stop-level allocation operation must define how quantities are assigned when multiple work orders share one shipment line, when one shipment line is split across several stops, and when partial/returned/damaged/rejected outcomes occur. It must lock the parent shipment and relevant allocation/stop rows in one documented order, enforce both sides' remaining quantity ceilings, and write immutable audit events. It must also define whether allocation changes are frozen once route execution starts and how later reversals affect billable quantity. No schema change was made during this follow-up.
## Follow-up: Test database advisor review — 28 December 2026

### Security advisor findings

A fresh Supabase security-advisor run on the Test project reported:

- Six INFO findings for RLS-enabled tables without policies: private idempotency/scan-job tables and three public internal binding/staging tables. A direct privilege inventory confirmed that these tables grant no table privileges to anon or authenticated; only postgres and service_role have explicit privileges. The RLS-without-policy state is therefore intentional deny-by-default for direct client access, but any future server API/RPC must continue to be the only controlled access path.
- 43 WARN findings for SECURITY DEFINER functions executable by authenticated. This is a broad API-surface warning, not proof of a bypass by itself. The reviewed allocation and stop-result RPCs explicitly authenticate the actor, check fleet role or assigned-driver membership, use an empty search_path, and scope rows by fleet. The remaining functions still need a systematic per-function authorization audit; do not blanket-revoke EXECUTE because intended client RPC workflows would break.
- One WARN for Supabase Auth leaked-password protection being disabled. This requires a deliberate Auth configuration decision and owner-level permission; it was not changed in this review.

### Performance advisor findings relevant to order fulfillment

- The advisor reports 50 unindexed foreign keys and 50 unused indexes across the Test schema. For work-order allocation tables it flags the composite same-fleet foreign keys and actor foreign keys; for stop and allocation tables it also marks some indexes unused.
- Existing indexes already support the active allocation aggregation paths by (fleet_id, work_order_line_id, status) and (fleet_id, shipment_line_id, status), and the shipment-line/stop-line lookup paths. The advisor's FK coverage warnings are distinct from those workload indexes.
- Test has very little or no representative allocation/event workload, so unused-index status is not evidence that an index is unnecessary. Do not drop indexes or add a large batch of indexes from lint output alone. Measure representative query plans and expected delete/update FK checks first, then add only targeted indexes in a separately tested migration.

### Security decision

No RLS policies, grants, Auth settings, indexes, functions or business data were changed in response to these advisories. The current internal-table grants were verified as not directly accessible to anon/authenticated. The 43 SECURITY DEFINER warnings remain an explicit audit backlog and must be triaged function-by-function before enterprise production readiness; the latest scanner CI success does not close this separate database authorization review.
## Follow-up: final CI verification and SECURITY DEFINER inventory — 28 December 2026

### Corrected CI status and latest successful run

- Correction to the earlier run-1705 note above: run #1705 (52279092556) did **not** complete successfully. Its unit-and-safety job passed, but its live ClamAV job was cancelled during the FreshClam reload step; scanner API startup and clean/EICAR worker checks were skipped. Logs show the ClamAV database update/reload was still progressing when the job received a cancellation signal. This was not a malware-verdict failure, but it is not a passing live-integration result.
- The subsequent run #1710 (52279419107) for commit 4e1cd2c83cc7f5c969f10be5136ee1430980ebe8 completed with overall conclusion SUCCESS. Both jobs passed: unit-and-safety-tests (locked install, dependency audit, complete test suite, isolated scanner protocol and Next.js build) and clamav-live-integration (container initialization, FreshClam reload, authenticated scanner API startup, and actual clean/EICAR verdicts through the worker).
- Run #1710 is the current verified CI evidence for this branch head. It proves the CI-container integration only, not a persistent private worker host for Preview/Production.

### Broad SECURITY DEFINER metadata inventory

A read-only metadata/definition inventory of the 43 public SECURITY DEFINER functions executable by authenticated on the Test project found:

- 43/43 are not executable by anon.
- 43/43 set an empty search_path.
- 43/43 reference auth.uid() and include a fleet guard reference (has_fleet_role or is_fleet_member).
- 43/43 reference the supplied fleet identifier in their definitions.
- 36/43 contain explicit row-locking clauses; 39/43 contain INSERT statements, 29/43 UPDATE statements, one contains DELETE, 23/43 reference audit-related objects and 13/43 reference idempotency-related logic.

These are useful broad structural indicators and reduce concern that the advisor warnings represent unprotected anonymous entry points. They are **not** a semantic proof of authorization: a textual guard reference does not prove every branch and every referenced row is scoped correctly, nor that each role is appropriate for the action. The 43 functions remain to be reviewed in smaller groups by function purpose, input-controlled object IDs, fleet/customer/driver scope, row-lock order, state transition, audit trail, idempotency and negative cross-fleet/role tests. No blanket privilege revocation is appropriate based on the advisor warning alone.

### Current decision

No database grants, function definitions, RLS policies, Auth settings or business rows were changed. The Test Auth leaked-password setting remains unchanged pending authorized owner-level configuration. The scanner feature flag remains OFF; no private worker host or final Storage RLS cutover has been provisioned. PR #89 remains open and draft; no merge to main or Production deployment was performed.
### Focused overload review: customer shipment creation

The metadata inventory surfaced two authenticated overloads of `create_shipment_for_customer` (11-argument and 12-argument signatures). Both are SECURITY DEFINER, use an empty search_path, reject anon execution, require auth.uid() and an owner/fleet_manager/dispatcher fleet-role check.

- The current shipment UI sends `p_task_id` explicitly (including null), so its RPC call targets the 12-argument overload. When a task ID is supplied, that overload locks and validates the task, checks driver/vehicle assignment and delivery stop types, and only permits a retry after task start/completion when the exact idempotent shipment is already linked to that task.
- The 11-argument overload remains a callable path for creating customer shipments without task linkage. It performs its own customer/fleet/actor idempotency checks and is not, by itself, a proven authorization bypass; taskless shipments may be a supported workflow. However, its continued public RPC exposure should be explicitly classified as intentional compatibility or deprecated surface. Do not revoke it until all client/integration call sites and intended taskless-shipment workflows are inventoried.
- No change was made to either overload. The review did not find a basis for declaring this a vulnerability; it is a compatibility and API-surface item for the remaining semantic audit.
### Additional concurrency finding: customer archive versus site creation

A focused review of `archive_customer`, `create_customer_site` and `create_customer_site_idempotent` identified a potential concurrent state-integrity race:

- `archive_customer` currently checks for active customer sites and only afterwards updates the customer status to archived. It does not first lock the parent customer row.
- `create_customer_site` checks that the customer is active using an unlocked EXISTS query, then inserts the site. The idempotent wrapper delegates to this function.
- Under READ COMMITTED, a create-site transaction can verify the customer as active, pause before inserting; an archive transaction can observe no active sites and archive the customer; then the create transaction can insert an active site based on its earlier check. This can leave an archived customer with an active site. This is a code-path concurrency analysis, not an observed production incident or a reproduced two-session test.

Recommended fix, pending a dedicated migration and concurrency tests:

1. In `create_customer_site`, select and lock the same-fleet active customer row `FOR SHARE` before inserting the site. This allows concurrent site creations while serializing them against customer archival.
2. In `archive_customer`, lock the same-fleet customer row `FOR UPDATE` first, validate it is active, then check for active sites while holding that lock, and finally archive it. The lock must precede the active-site check; adding a lock only at the final UPDATE would not close the race.
3. Keep both direct and idempotent site creation paths routed through the locked function. Preserve fleet-role checks, same-fleet predicates, audit events and existing return/error contracts.
4. Add deterministic two-session tests for both interleavings: site creation wins and archival is rejected; archival wins and site creation is rejected. Also test retry behavior and cross-fleet IDs.

No function or database change was made in this review. This is a targeted integrity issue to address before enterprise production readiness, and should be implemented on a dedicated feature branch rather than bundled into the scanner PR.
### Customer-site/archive race remediation status

The targeted remediation is now implemented in draft PR #92 on branch `fix/customer-site-archive-serialization-2026-12-28` and applied to the hosted Test project:

- `create_customer_site` now takes `FOR SHARE` on the same-fleet active customer row before inserting a site.
- `archive_customer` now takes `FOR UPDATE` on the same-fleet active customer row before checking for active sites and changing the customer status.
- The existing idempotent site-creation wrapper continues to delegate to the locked function, so both direct internal and idempotent creation paths use the same serialization point.
- The Test migration is recorded as version `20261228105316` and the repository migration filename was aligned to that exact version.
- Read-back verified SECURITY DEFINER, empty search_path, and preserved grants: `archive_customer` remains authenticated-executable and anon-inaccessible; `create_customer_site` remains unavailable for direct authenticated execution, as before.
- A static lock-order contract test was added to `test:commercial`. A deterministic two-session concurrency integration test and PR #92 CI run remain pending; do not claim the race is fully end-to-end verified yet.

No Production schema or data was changed. PR #92 remains a draft and has not been merged.
### Customer lifecycle adjacent-path review

After applying the serialization migration, the related Test RPCs were re-read:

- `create_customer_site_idempotent` remains the authenticated entry point and calls `public.create_customer_site(...)` after actor, fleet-role and idempotency-payload checks. The underlying creation function is not directly executable by authenticated or anon; its existing restricted grant was preserved. The shared parent-row lock therefore also protects the idempotent API path.
- `update_customer` updates only an active customer row. PostgreSQL's UPDATE row lock serializes it with `archive_customer`; it does not provide a path to reactivate an archived customer.
- `update_customer_site` updates only already-active site rows and does not change `is_active`, so it cannot reactivate an archived site or create a new active site.
- `archive_customer_site` only transitions an active site to inactive. If it races with customer archival, the customer archive either sees the site as active and safely rejects, or sees the committed inactive state and may proceed. No parent-row lock was added to this path.
- Security Advisor still reports the same baseline categories: six RLS-enabled/no-policy informational findings, 43 authenticated-executable SECURITY DEFINER warnings, and one leaked-password-protection warning. These findings do not show a new advisor category from this migration. The three customer RPC definitions retain empty search_path and anon denial; direct create_customer_site authenticated execution remains denied.

The new lock contract test intentionally checks the two critical lock-order guarantees only. It does not claim a deterministic two-session runtime test. That concurrency integration remains a validation gap before the PR is considered fully verified.
### Follow-up: all customer-active write paths and retry preservation

A second pass over the Test SECURITY DEFINER definitions found three additional operations that accepted an active-customer ID without locking the parent customer row: `create_work_order`, `create_price_list` for customer-specific lists, and `link_shipment_customer`. The customer-based shipment creation path already uses `FOR SHARE`; `assign_customer_price_list` already uses `FOR UPDATE`.

Two additional Test migrations were applied and included in PR #92:

- `20261228121500_serialize_customer_references_against_archive`: `create_work_order` and customer-specific `create_price_list` now take `FOR SHARE` on the same-fleet active customer before creating their resources. `link_shipment_customer` now locks the active customer `FOR SHARE` before locking the shipment `FOR UPDATE`, matching the customer-before-shipment order used by `create_shipment_for_customer` and avoiding an inverse lock-order cycle.
- `20261228124500_preserve_work_order_replay_after_customer_archive`: refined the work-order lock position. An already committed, exact idempotent retry returns its original work-order ID **before** requiring the customer to remain active; a new work order must still lock and validate the active customer before inserting. This preserves retry safety after a later customer archive.

Read-back verified all three functions remain SECURITY DEFINER with empty search_path, anon execution denied and authenticated execution preserved. The final `create_work_order` definition has the idempotent replay branch before its customer `FOR SHARE` lock, and the lock before inserting a new work order. No customer, work-order, price-list or shipment rows were changed by these migrations.

The contract test now covers customer-site/archive lock order, customer price-list locking, work-order lock placement after idempotent replay, shipment/customer lock order, and authorization/audit/security-definer invariants. It is included in `test:commercial`. PR #92 is still draft; its own CI has not run yet, and the deterministic two-session concurrency integration test remains outstanding. CI #1716 is a separate successful run for the scanner branch, not evidence for PR #92.