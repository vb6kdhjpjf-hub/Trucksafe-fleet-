# Client idempotency persistence audit — 2026-12-30

## Scope

Read-only review of the current client callsites for write RPCs and existing UI contract tests in the TruckSafe repository. Reviewed:
- `app/daily-work/page.js` — `record_daily_load_operation`
- `app/vehicle-usage/page.js` — `create_vehicle_non_distribution_usage`
- `app/trip-costs/page.js` — `create_trip_cost_entry` and `create_direct_trip_cost_entry`
- `app/fuel/page.js` — direct `fuel_entries` insert with stable row UUID
- `app/shipments/page.js` — `record_shipment_stop_result` with the shipment-stop attempt helper

No runtime code, database objects, grants, policies, data, Auth settings, or deployments were changed.

## Findings

### 1. Daily load: new key for every invocation

`completeStop` generates `crypto.randomUUID()` inline for every call. The event key is not retained in a ref or persistent storage. The server rejects a repeated key rather than replaying the previous result. This is recorded in PR #112 and requires a server + client fix.

### 2. Non-distribution mileage: idempotency key is component-memory only

The vehicle-usage page stores `{fingerprint,key}` in `requestKeyRef` and reuses it for repeated submissions while the component remains mounted. It clears the ref after a successful RPC. It does not persist the attempt across refresh/remount. The server RPC supports same-key replay and rejects changed payloads, but a refresh after a committed request with a lost response loses the key; submitting again creates a new idempotency identity and can create a second mileage record.

### 3. Trip costs: idempotency key is component-memory only

The trip-costs page similarly retains `{payload,key}` in `requestKeyRef`, reuses it while mounted, and clears it after success. It does not persist the pending attempt across page refresh/remount. Both cost RPCs support same-key replay, but a reload after a committed request with a lost response can cause a new key and a duplicate expense. The direct-to-shipment wrapper also accepts the reason as part of the request, so retry payload identity should include and verify the reason as well as shipment, category, amount and description.

### 4. Fuel ledger: stronger persistence pattern already exists

The fuel page stores the attempt ID and canonical payload in sessionStorage, verifies an existing row by full payload after a unique-key conflict, and retains the same attempt through timeouts. This is a useful existing pattern to generalize. Its table is append-only for authenticated clients (SELECT/INSERT only, RLS forced).

### 5. Shipment stop result: persistence pattern already exists

The shipment page restores a pending attempt and resubmits the same event key/payload after detecting a prior unacknowledged request. Existing contract tests cover the persistence/replay helper. This is another reference pattern, subject to preserving server-side actor and payload matching.

## Recommended standard

Create a shared, typed client helper for critical write attempts:
1. Scope keys by operation name, fleet ID, authenticated user ID, and parent resource (plan/trip/vehicle/shipment).
2. Persist a canonical payload fingerprint and stable request/event key before sending.
3. Reuse the same key after timeout, connection loss, refresh, remount, and ambiguous server response.
4. Never reuse a key for a changed payload; first reconcile whether the prior attempt committed.
5. Clear only after a definitive success or a verified terminal rejection. Do not clear on timeout or transport failure.
6. Apply a bounded expiry and explicit recovery UI; expired ambiguous attempts must be reconciled against the server before a new operation is allowed.
7. Add tests for reload after commit-before-response, exact retry, changed payload, account switch, fleet switch, and concurrent duplicate submissions.
8. Ensure server RPCs return the committed result for exact retries and reject actor/payload mismatch. Client persistence alone is not an authorization or correctness boundary.

## Priority

- P0 reliability: daily-load event key generation and server duplicate replay (PR #112).
- P1 data integrity: persist vehicle-usage and trip-cost attempts across refresh/remount.
- Preserve the existing fuel and shipment-stop patterns; avoid introducing a second bespoke implementation.

## Release status

Documentation-only audit. No runtime fix is included. No database, Test, Production, or infrastructure changes were made.
