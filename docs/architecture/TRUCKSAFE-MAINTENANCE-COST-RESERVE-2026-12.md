# TruckSafe – Maintenance cost and planned reserve model

## Accounting policy
- A planned maintenance reserve is an estimate, not an expense, payment, invoice, or customer charge.
- A planned service requires an explicitly entered estimated amount, basis odometer, and target service odometer. No manufacturer interval or default cost is inferred.
- Cost per kilometre is `planned amount / (target odometer - basis odometer)`.
- Accrued reserve is the rate multiplied by odometer kilometres elapsed since the basis, capped at the planned amount. If the vehicle odometer is missing or below the basis, the estimate is marked unavailable for review rather than shown as zero.
- Actual completed service costs are recorded separately as actual expenses.
- Repairs and breakdowns are direct expenses and are never spread over future kilometres.
- Legacy costs are preserved as `historical_unclassified`; the system does not guess whether they were a planned service, completed maintenance, or a repair.

## Data protection
- Financial amounts and reserve plans live in `vehicle_maintenance_financials`, separate from driver-visible maintenance records.
- Existing `maintenance_records.cost` values are moved transactionally into the financial ledger as historical/unclassified facts, then the legacy field is cleared and constrained to remain NULL.
- A trigger also clears any future attempt to write a value into the legacy cost field.
- Financial and audit tables use forced RLS. Only fleet owners and fleet managers can read them.
- Authenticated users receive SELECT only; writes and voids are performed through role-checked RPCs. Voids require a reason and append an audit event.
- Public RPC endpoints are SECURITY INVOKER wrappers. Their guarded SECURITY DEFINER implementations are in the non-exposed `private` schema, use an empty search_path, and check `auth.uid()` plus fleet role.
- The reserve view is SECURITY INVOKER and reads the manager-protected financial table under its RLS policy.

## User experience
- The maintenance screen continues to show operational service schedules to authorized drivers, without financial values.
- Owners and fleet managers can record a planned reserve, actual completed service cost, or direct repair cost.
- The manager view separates accrued planned reserve from actual expense reporting and historical unclassified amounts.
- Export is manager-only. The UI provides reasoned cancellation for financial entries and a retry path for a transient failure after the maintenance record has been saved.

## Validation and boundaries
- The Test project has no vehicle or maintenance fixtures. The migration was applied there; schema, RLS, grants, RPC security attributes, and view definition were inspected. No synthetic production-like rows were retained.
- A deterministic SQL calculation checks the rate and capped accrual formula.
- This feature does not post planned reserve or maintenance expense to customer shipments or distribution trips.
- Production has not been accessed or changed. No PR merge or deployment is authorized by this work.
