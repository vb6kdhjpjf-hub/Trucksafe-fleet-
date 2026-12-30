# Non-distribution vehicle mileage integrity review — 2026-12-30

## Scope and evidence

Read-only review of the Test project's current definitions of:

- `public.create_vehicle_non_distribution_usage(uuid,uuid,text,timestamptz,timestamptz,numeric,numeric,text,uuid)`
- `public.void_vehicle_non_distribution_usage(uuid,uuid,text)`
- `private.prevent_overlapping_non_distribution_odometer()`
- `public.vehicle_non_distribution_usage` constraints, grants, trigger and RLS policy.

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

An important additional control was confirmed in the trigger review: every INSERT or relevant UPDATE invokes `private.prevent_overlapping_non_distribution_odometer()`. It takes a transaction advisory lock keyed by vehicle ID and rejects overlapping odometer ranges among active non-distribution usage records. This provides a same-vehicle serialization guard for those records and must be preserved.

## Remaining data-integrity gap requiring design

The existing trigger protects odometer-range overlap between active non-distribution usage records. It does not, by itself, establish:

1. No timestamp overlap between non-distribution usage intervals for the same vehicle.
2. No timestamp overlap between a non-distribution usage interval and a planned/active/completed trip interval.
3. Full chronological consistency between non-distribution odometer ranges and trip odometer observations or other vehicle odometer writers.
4. A continuous chain between adjacent odometer readings; it only rejects overlapping ranges among the usage rows it queries.

The create RPC itself does not lock the vehicle row or query trip intervals. The current trigger's advisory lock is scoped to the non-distribution usage trigger path, so it does not prove serialization against trip start/finish or other odometer-writing paths.

This is a potential operational integrity gap, not evidence of cross-fleet data exposure. It should be resolved only after reviewing all trip, maintenance and odometer writers and their lock order.

## Recommended implementation

1. Preserve the existing advisory lock and overlap trigger; do not replace it with a weaker check.
2. Define one global per-vehicle serialization rule that covers non-distribution usage and every trip/odometer writer. Avoid introducing a lock-order cycle with driver/plan/vehicle operations.
3. Under that serialization, re-read relevant trip and usage intervals and reject incompatible timestamp overlap, with explicit treatment for cancelled/voided records and legitimate boundary timestamps.
4. Validate odometer continuity against nearest valid preceding/following observations, including trip readings. Do not silently rewrite historical readings; provide a documented manager correction workflow for gaps or verified meter replacement.
5. Insert the usage and audit event in the same transaction.

## Required regression tests

- Confirm overlapping active non-distribution odometer ranges are rejected, including concurrent inserts for one vehicle.
- Reject timestamp overlap with another active non-distribution usage record.
- Reject an interval conflicting with a planned or active trip.
- Reject inconsistent chronological odometer readings across usage and trip records.
- Allow a valid adjacent interval under an explicitly documented boundary rule.
- Confirm voided records do not incorrectly block legitimate future entries while preserving audit history.
- Verify fleet isolation, role denial and idempotent retry.
- Verify documented odometer reset / replacement exceptions without mutating prior history.

## Decision

Do not change production or hosted Test data as part of this review. The existing odometer-overlap trigger is a positive control. The remaining work is a cross-workflow timestamp/odometer consistency and concurrency review, not a request to replace that trigger.
