# TruckSafe — GPS and cargo-weighted trip cost allocation

## Purpose

Record a real operating expense against one completed distribution trip, then allocate that expense to the customers served on the trip using GPS distance and the remaining cargo weight carried during each route leg.

## Shipment weight evidence

- Shipment lines can store an optional unit_weight_kg value.
- kg and tonne units have a deterministic conversion (1 kg and 1,000 kg per unit).
- Other units require an explicitly captured per-unit weight before they can participate in automatic allocation.
- Each shipment-stop line snapshots its planned cargo weight as quantity multiplied by the shipment-line unit weight.
- Historical lines remain NULL/unknown. No weight is backfilled or inferred.

## Allocation model

1. A trip must be completed and linked to a completed daily work plan.
2. All physical stops must be completed delivery/unload stops with linked customer shipment stops. Mixed pickup/load or skipped-stop routes are intentionally blocked from this automatic method until their cargo lifecycle is modeled.
3. Every linked shipment stop must be completed and every cargo line must have a positive planned-weight snapshot.
4. GPS samples are divided into route legs using the completed physical-stop timestamps, plus the final return leg.
5. Each delivery leg is shared among customers whose cargo remains on the vehicle for that leg, in proportion to their remaining planned cargo weight.
6. The empty return leg is shared among all served customers in proportion to the total planned weight delivered to each.
7. The route-distance share is converted into a money allocation. The rounding remainder is applied to the largest customer share so allocations reconcile to the original expense amount exactly.

## Data quality and safety

- Every route leg needs GPS segments; gaps over ten minutes, missing trip-boundary coverage, or invalid timestamps block automatic allocation.
- Missing cargo weights block automatic allocation. The expense remains explicitly unallocated; no estimates are fabricated.
- Costs, allocations, and audit events are fleet-scoped. New public tables use forced RLS and are readable only by owners and fleet managers.
- Writes occur through authenticated, role-checked RPCs with a fixed empty search_path. Direct client table writes are revoked.
- Allocation is one-time and auditable. The cost entry changes to allocated only in the same transaction as the allocation rows and audit event.
- Corrections are not made by silently overwriting an allocated expense; a separate adjustment/reversal workflow is required.

## Scope boundary

This phase provides a trip expense ledger for fuel, tolls, parking, maintenance, driver and other trip expenses, plus GPS/weight-based allocation. It does not yet import vehicle fuel purchases or maintenance records automatically. A fuel purchase is not necessarily the fuel consumed on that trip; fuel consumption needs a separate full-to-full odometer cycle or validated vehicle cost-per-kilometre model. Maintenance and fixed vehicle overhead also need an explicit vehicle-kilometre amortization policy before being recognized as trip costs.

No invoice, revenue recognition, tax-document, or final realized-profit calculation is included in this phase.

## Direct shipment expenses

- A cost that is uniquely attributable to one shipment can be recorded and atomically assigned directly to that shipment's customer.
- The direct allocation records the shipment ID, customer ID, full expense amount, and a required reason; it does not invent a route-distance value.
- The database verifies that the shipment is actually linked to the selected trip's daily work plan.
- Shared costs continue to use the GPS/weight route allocation described above.
- Expense creation carries an actor-scoped idempotency key. A retry with the same key and same payload returns the original entry instead of creating a duplicate.

## Additional route integrity guards

- Every delivery stop on each shipment linked to the run must itself be linked to that same run.
- Shipment-stop completion timestamps must be within ten minutes of their physical daily-stop completion timestamps.
