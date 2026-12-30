# Non-distribution vehicle mileage integrity review — 2026-12-30

## Scope and evidence

Read-only review of the Test project's current definition of:

- `public.create_vehicle_non_distribution_usage(uuid,uuid,text,timestamptz,timestamptz,numeric,numeric,text,uuid)`
- `public.void_vehicle_non_distribution_usage(uuid,uuid,text)`
- `public.vehicle_non_distribution_usage` constraints, grants and RLS policy.

No SQL, migration, grant, policy, data, Auth setting or deployment was changed.

## Existing controls confirmed

The create RPC:

- Requires an authenticated actor with `owner` or `fleet_manager` role in the supplied fleet.
- Requires an idempotency key and serializes matching retries with a transaction advisory lock scoped to fleet, actor and key.
- Validates activity type, increasing time interval, non-negative/increasing odometer values, a maximum 100,000 km delta, precision and description length.
- Verifies that the vehicle belongs to the supplied fleet.
- Stores an audit event after insertion.

The void RPC requires an owner/fleet manager, a reason of 8–500 characters, locks the usage row, only voids an active record and appends an audit event.

The table has a unique fleet/actor/idempotency key, fleet-scoped vehicle foreign key, status and reason constraints. Authenticated users have SELECT only; writes are through the controlled RPC path. The inspected RLS policy limits reads to owner/fleet_manager.

## Data-integrity gap requiring design

The create RPC does not itself lock the vehicle row and does not check the proposed interval or odometer readings against:

1. Other active non-distribution usage records for the same vehicle.
2. The vehicle's trip history / planned or active trip intervals.
3. The nearest earlier and later odometer observations for that vehicle.

The table constraints inspected enforce only that each individual record has an increasing interval and odometer value; they do not enforce non-overlap or a continuous monotonic odometer sequence across records.

This is a potential operational integrity gap, not evidence of cross-fleet data exposure. The full set of triggers and any separate application-side guards should be rechecked before implementation; the current RPC and table constraints alone do not establish those protections.

## Recommended implementation

Before writing a new record, use one consistent vehicle-first serialization rule:

1. Validate active fleet membership and role.
2. Lock the target vehicle row.
3. Re-read relevant trip and non-distribution usage records for that vehicle.
4. Reject time overlap with incompatible planned/active/completed trip or usage intervals, while defining explicit treatment for cancelled/voided records and legitimate boundary timestamps.
5. Validate odometer continuity against nearest valid preceding/following readings. Do not silently rewrite historical readings; provide a documented manager correction workflow for gaps or verified meter replacement.
6. Insert the usage and audit event in the same transaction.

The lock order must be compared against trip start/finish, vehicle reassignment, maintenance and other odometer writers before implementation. If any path locks driver/plan before vehicle, avoid introducing a reverse-order cycle; document one global order and test it.

## Required regression tests

- Reject an overlapping usage interval for the same vehicle.
- Reject an interval conflicting with an active trip.
- Reject a decreasing or inconsistent odometer sequence, including concurrent submissions.
- Allow a valid adjacent interval under an explicitly documented boundary rule.
- Confirm voided records do not incorrectly block legitimate future entries while preserving audit history.
- Verify fleet isolation, role denial, idempotent retry and concurrent same-vehicle writes.
- Verify documented odometer reset / replacement exceptions without mutating prior history.

## Decision

Do not change production or hosted Test data as part of this review. Treat the gap as a data-integrity design item and implement only after the global vehicle/trip lock graph and existing trigger coverage have been verified.
