# Fuel ledger commercial-readiness audit — 28 December 2026

Status: repository inspection only. No fuel records, schema, or hosted database were changed.

## Current verified capability

- The fuel page is available to owner and fleet-manager roles and resolves the active fleet before loading.
- Reads and inserts are fleet-scoped; browser code contains no service-role credential.
- New entries capture vehicle, optional driver, event time, odometer, liters, unit price, fuel type, station and notes. The database calculates total amount.
- Diesel/gasoline entries require explicit full/partial tank classification.
- Submission uses a stable UUID and session-persisted retry identity to reduce duplicate writes after timeouts/refreshes.
- Ledger is append-only for authenticated users: Test migration removes UPDATE/DELETE grants and policies. UI exposes no edit/delete or receipt upload.
- History is paginated; the efficiency model calculates full-to-full consumption and fuel cost per km, and flags unclassified fills and odometer anomalies rather than treating them as verified.
- Historical efficiency uses a bounded deterministic query and refuses to present a partial dataset as complete.

## Gaps before this becomes a fleet-wide fuel cost and savings product

1. **Evidence:** `receipt_path` exists in schema but there is no receipt upload/read workflow. Do not attach receipts until the private malware scanner is hosted, backfill reconciled and Storage RLS cutover safely applied.
2. **Corrections:** append-only ledger currently has no correction/void workflow. Preserve immutable source entries; add a reasoned reversal/correction event with actor, timestamp, original-entry reference and audit history rather than enabling destructive edits/deletes.
3. **Data quality:** validate odometer chronology and plausibility server-side, detect duplicate station receipts/transaction references, and separate manual entries from provider/imported transactions. UI validation alone is bypassable.
4. **Commercial terms:** no supplier contract, station discount, fleet rebate, card/provider settlement, AdBlue policy or negotiated price schedule is represented yet.
5. **Profit accounting:** reconcile fuel transactions with trips, vehicles, customer/job allocation and invoice/cost reports. Distinguish actual pump cost, discounts/rebates, VAT treatment and allocated cost; do not infer customer profitability from fuel-only data.
6. **Driver workflow:** no role-scoped driver fuel submission with manager approval exists. If added, drivers must only submit for assigned vehicles and the server must verify the assignment and timestamp.
7. **Enterprise import:** fuel_transactions is listed in the manifest policy, but the import service is not implemented end-to-end; imported fuel must go through the same validation, idempotency, audit and reconciliation pipeline.

## Recommended safe order

- First complete secure enterprise import server path and scanner rollout gates.
- Add immutable fuel correction/void RPC and audit trail with negative tests for cross-fleet and unauthorized roles.
- Add server-side odometer/duplicate checks and reconciliation to trip-cost allocation.
- Only then add receipt attachments and fuel supplier/discount agreements, with explicit financial reporting and tenant-scoped permissions.

## Release boundary

Do not loosen append-only grants, add receipt upload to unscanned storage, or claim negotiated savings/profitability until the corresponding integrations and reconciliation are implemented and tested. This audit authorizes no hosted migration or Production change.
