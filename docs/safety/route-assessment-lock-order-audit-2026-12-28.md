# Route-assessment lock-order audit — 28 December 2026

Status: read-only repository audit; no schema or application behavior changed.

## Corrections to the older contract inventory

The older contract text cites `20261114145000_lock_driver_before_trip_completion.sql` as the current completion lock sequence. That is superseded by `20261206140000_align_trip_lifecycle_vehicle_lock_order.sql`.

The current `finish_trip` implementation reads trip identifiers without locking the trip row, then locks:

1. task (when present),
2. driver,
3. vehicle,
4. trip row (then revalidates the parent identifiers).

This matches the parent-row order used by `start_trip_with_inspection` and is materially safer than the older task -> driver -> trip -> vehicle order. The older migration remains in history but must not be used as the current implementation specification.

## Additional trigger interactions verified

- `20261130220000_prevent_task_cancellation_during_trip.sql` serializes task cancellation and trip writes with a per-task advisory transaction lock. Trip insert/update takes that advisory lock and then reads the task `FOR KEY SHARE`.
- `20261201090000_guard_driver_deactivation_for_reserved_work.sql` locks the driver row when a task, trip, daily plan or shipment reserves the driver. Driver deactivation checks existing reservations.
- `20261130180000_prevent_vehicle_cross_workflow_conflicts.sql` makes trip/task/shipment/daily-plan reservation paths serialize through the vehicle row.
- `20261224130000_sync_vehicle_trailer_count.sql` updates the parent vehicle row from an AFTER trigger when a trailer is inserted, updated or deleted.
- The trailer lifecycle trigger installed by `20261224140000_enforce_verified_documents_for_active_trips.sql` changes trailer status when a trip becomes active or ceases to be active.

## Newly identified lock-order hazard — trailer rows

A trip-start transaction that locks the vehicle and then updates its assigned trailer rows can take locks in the order vehicle -> trailer. A concurrent trailer reassignment/edit can hold a trailer row and, through `sync_vehicle_trailer_count`, attempt to update and lock the same vehicle (trailer -> vehicle). This creates a potential lock-order cycle.

Therefore, do not implement the proposed vehicle -> trailer -> assessment locking sequence until this trigger interaction is resolved. Possible designs require a single canonical parent/child lock protocol across trailer mutation, trip start, trip finish and trailer-count synchronization; merely adding explicit trailer locks to the trip-start RPC is not sufficient. Any redesign must also account for the existing vehicle reservation triggers and deferred trip/vehicle consistency triggers.

## Implementation blockers before a safe migration

1. Inventory every trigger on `public.trailers`, `public.vehicles` and `public.trips`, including trigger timing/order and all nested functions, on the exact target branch and Test schema.
2. Build a lock graph for trailer create, reassignment, dimension/document edits, trip start, trip finish and vehicle maintenance/status changes.
3. Decide whether trailer-count synchronization should remain trigger-driven or be moved into a controlled RPC/transaction that acquires locks in the canonical order. Preserve same-fleet foreign keys and registration-review invalidation.
4. Add two-session deadlock/concurrency tests for trailer reassignment vs trip start/finish, in addition to existing task-cancel, driver-deactivation and vehicle-reservation races.
5. Only then design the private immutable route-assessment table and atomic consume path. Do not enable route approval while provider and restriction-coverage approvals remain closed.

## Safety boundary

This audit does not approve a route provider, certify restriction coverage, alter the current fail-closed gates, or authorize any hosted database mutation. No Test or Production database was changed for this review.


## Daily-plan route-start and completion lock paths verified (28 December 2026)

The multi-task daily-route migration adds a second trip-start path. Its current `public.start_daily_work_plan_trip(uuid,uuid,jsonb)` function explicitly acquires:

1. assigned driver row (`FOR UPDATE`),
2. daily work plan row (`FOR UPDATE`),
3. assigned vehicle row (`FOR UPDATE`),
4. then inserts the active trip and pre-trip inspection and updates assigned task statuses.

It does not accept a route-assessment ID, and it does not consume an assessment. The ordinary `start_trip_with_inspection` path instead follows task -> driver -> vehicle. Any assessment implementation must preserve both entry paths and must not assume one common prefix without a reviewed lock graph.

The current `finish_trip` replacement in `20261227101606_link_task_shipments_and_guard_trip_completion.sql` locks task (when present) -> driver -> daily plan (when present) -> vehicle -> linked shipments in stable ID order -> shipment stops in shipment/sequence order -> daily-plan shipment-stop mappings and physical daily-work stops -> trip row. It then updates trip, vehicle, daily plan and tasks. This path is materially broader than the earlier simple task -> driver -> vehicle -> trip summary.

The daily-plan route start checks the active plan, assignments, linked shipments and stop mappings after it locks driver -> plan -> vehicle, but its function signature contains no assessment ID. The separate daily-load freshness migration adds strict weighing evidence checks, but those checks are not route-clearance approval and do not prove provider/restriction coverage.

### Consequences

- Do not retrofit a single assessment-lock position based only on the ordinary task path. First map the daily-plan load mutation RPCs, shipment reassignment/proof writers, stop mapping writers, and their trigger-induced locks.
- Do not lock or consume an assessment before the path-specific parent locks and current-input revalidation; doing so without a global graph may create a cycle with finish, load mutation, shipment mutation, or trailer synchronization.
- The assessment must bind the complete ordered physical stop set, the complete mapped shipment-stop set, the exact linked task/shipment set, and the current load revision. A digest of only the first/last address is insufficient.
- The current route start functions remain ungated. No migration or client change in this branch should imply that the route has been checked or approved.
