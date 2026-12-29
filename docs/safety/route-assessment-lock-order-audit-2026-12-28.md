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


## Daily-load and shipment-stop mutation paths inventoried (28 December 2026)

Additional existing RPCs were read from their defining migrations:

- `record_daily_load_operation`: reads the candidate plan without a lock, locks its driver `FOR SHARE`, then locks daily plan `FOR UPDATE` -> vehicle `FOR UPDATE` -> physical daily stop; then appends the load event and increments `load_revision` in the plan transaction.
- `attach_daily_work_stop_shipment_stops`: locks daily plan -> physical daily stop -> shipment stop -> shipment. It only edits a planned run.
- `detach_daily_work_stop_shipment_stop`: locks daily plan -> mapping row -> physical daily stop -> shipment -> shipment stop. It only releases a pending/non-executing customer stop.
- `skip_daily_work_stop`: for a driver, takes a driver `FOR SHARE` lock before daily plan -> physical stop; a manager path uses daily plan -> physical stop. It rejects skipping a stop with recorded load events or customer deliveries already underway/completed.
- `start_daily_work_plan_trip`: driver -> plan -> vehicle. The plan row lock serializes it against the load, attach and detach RPCs above, all of which lock the same plan before changing their subordinate rows.
- `finish_trip`: for a standalone task trip, task -> driver -> vehicle; for a daily-plan trip (task_id is null), driver -> plan -> vehicle -> shipment rows -> shipment-stop rows -> attached task rows -> mappings/physical stops -> trip. The plan lock serializes completion against plan-scoped mutation RPCs, but the daily-plan finish order of shipment rows before attached task rows conflicts with task-linked shipment creation's task-before-shipment order.

The shared plan lock is an important serialization boundary for the daily route's own stop/load/mapping state. It does not by itself prove a global lock order for every external writer, especially shipment reassignment, task assignment, vehicle/trailer changes, or trigger-driven updates. The route-assessment transaction must be designed around these exact paths and tested with real two-session races; do not infer that the existence of a plan lock makes the entire cross-table lock graph deadlock-free.

### Assessment snapshot implications

The daily-plan assessment snapshot must be derived only after the plan lock is acquired and must include: the exact `load_revision`; all ordered physical stops including status, operation kind, address and quantities; all current shipment-stop mappings; the linked task/shipment identities and their assignments; and the latest verified gross/axle measurement evidence. A load operation changes the revision; attach/detach changes the mapped customer-stop set; stop skip/completion changes operational state. Any such mutation must make an earlier assessment unusable. A route assessment must not be considered approved merely because the daily plan's weighing checks pass.


## Dependency on the separate trailer lock-order hardening change

The current base of this route-clearance branch still contains the earlier trailer-count trigger behavior, so the trailer -> vehicle cycle described above remains a blocker in this branch's ancestry. A separate, still-open draft PR #94 (branch `fix/trailer-vehicle-lock-order-2026-12-28`, head `2851243016cb0f5961ebde29608f2637bd993eff`) contains a candidate resolution:

- `save_trailer` snapshots old/new parent IDs, locks all affected vehicle rows in sorted UUID order, then locks/revalidates the trailer row.
- The public RPC is SECURITY INVOKER and delegates to a private SECURITY DEFINER implementation; direct authenticated trailer INSERT/UPDATE is revoked.
- Trailer-count synchronization is limited to assignment changes, so compliance-date, note and trip-status changes no longer acquire a parent vehicle lock after taking a trailer lock.
- The trip-compliance gate locks the parent vehicle and then assigned trailers in stable ID order.

This is a separate draft and is not part of PR #96's current base. Treat it as a required dependency to reconcile before any route-assessment trip-start migration is authored or merged. Do not assume its protections are active in this branch until the exact migration set is integrated and verified. Its own CI and Test-schema verification remain separate evidence; it does not authorize Production changes.


## Test-schema functional conflict — task promotion versus open-shipment guard

A separate read-only inspection of the current TruckSafe Test database found a task trigger named `zz_tasks_reject_open_shipment_vehicle` on INSERT and UPDATE of `fleet_id`, `assigned_vehicle_id`, or `status`. Its trigger function `private.reject_task_vehicle_if_open_shipment()` returns early only when the new task has no vehicle or its status is outside `assigned`/`in_progress`; otherwise it locks the vehicle and raises if any shipment assigned to that vehicle has status `planned`, `assigned`, `in_transit`, `partially_delivered`, or `delivery_exception`. The inspected function contains no exemption for the task's own shipment or shipments attached to the same active daily plan.

Both trip-start RPCs promote task status to `in_progress`: `start_trip_with_inspection` updates its task, and `start_daily_work_plan_trip` updates every task attached to the plan. The daily-plan flow intentionally starts with open shipments assigned to the same driver/vehicle and attached to its physical stops. Therefore, on the inspected Test schema, the task-status trigger appears to reject the expected promotion and roll back daily-plan trip creation whenever those open shipments exist. This is a static control-flow conflict established from the live function/trigger definitions; no business rows were created or modified to reproduce it.

Before relying on daily-plan start or adding route-clearance consumption, locate the owning migration and redesign this guard so it permits only shipments explicitly belonging to the same task or the same active daily plan with matching fleet/driver/vehicle, while continuing to reject unrelated open shipments. Add rollback-only and two-session tests proving that valid single-task and multi-task daily runs can start, and that cross-plan/cross-driver/cross-vehicle shipment conflicts remain blocked. Do not remove the guard or broadly exempt all shipments on a vehicle.


## Candidate remediation sequence — withdrawn pending global lock-order redesign

The earlier candidate proposal to lock all plan task rows before acquiring the driver lock is withdrawn. The newly verified lock graph shows that this would conflict with existing writers:

- Task attachment currently locks plan -> task.
- Driver stop-skip currently locks driver -> plan.
- Trip completion currently locks task -> driver -> plan -> vehicle.
- In the current Test schema, direct task UPDATE locks the task row first and the only relevant BEFORE trigger then locks the assigned vehicle. The repository migration 20261118194500_guard_task_assignment_eligibility.sql would add a driver -> vehicle eligibility trigger, but its function and trigger are absent from the live Test catalog and its version is absent from Test migration history.
- Daily-plan trip start currently locks driver -> plan -> vehicle -> task UPDATE.

No single safe replacement order has yet been proven across these paths. In particular, simply moving task locks before driver/plan locks could create a plan/task cycle with attachment or completion; moving the plan lock before task rows could conflict with task-first completion; moving driver after plan could conflict with driver-first stop-skip.

Do not implement the earlier pre-lock proposal. First design one canonical order for task, driver, plan, vehicle and subordinate shipment/stop rows, then refactor every writer that participates in that graph. This may require replacing direct task-assignment writes with a controlled RPC that can acquire parent locks before the task row is changed, and changing task attachment/completion to the same order. Preserve all existing validation, authorization, audit and idempotency semantics.

Required two-session tests must cover at minimum: task reassignment vs daily start; task attachment vs activation/start; driver stop-skip vs start; load operation vs start; daily start vs finish; daily finish vs task status/assignment mutation; shipment reassignment and proof writes vs finish; and vehicle/trailer mutation vs start/finish. Each must assert no deadlock and correct final state (exactly one trip, no stale assignment, no omitted or duplicated stop, no unverified load or delivery evidence).

Until the global graph is resolved and those races pass, the task/driver/plan/vehicle lock protocol is not approved for live migration.


## Task assignment lock path and Test/repository divergence — 29 December 2026

A fresh read-only inspection of the confirmed Supabase project TruckSafe Fleet Test (yxxrgblpqzhnnyojbwcr) supersedes the earlier assumption that the repository's task-assignment eligibility trigger is installed there.

### What is actually installed in Test

The live public.tasks trigger catalog contains:
- guard_driver_task_update — driver field/status authorization guard.
- reject_demo_vehicle_task_assignment — rejects demo vehicles.
- set_updated_at.
- zz_tasks_reject_open_shipment_vehicle — calls private.reject_task_vehicle_if_open_shipment().

The Test catalog does not contain a trigger named validate_task_assignment_before_write, and does not contain private.validate_task_assignment() or private.assert_driver_assignment_eligible(). The live zz_tasks_reject_open_shipment_vehicle trigger locks the assigned vehicle FOR UPDATE for task INSERT/UPDATE when the new task has a vehicle and status assigned or in_progress; it then rejects if any open shipment is assigned to that vehicle.

The Test migration history also does not contain version 20261118194500 (guard_task_assignment_eligibility). It does contain later Test-alignment migrations, including 20261217091356 and 20261217091402, but the former defines shipment vehicle eligibility and the latter is an audited shipment-vehicle reassignment artifact; neither installs the missing task-assignment eligibility trigger. The repository migration file is not evidence that this trigger is installed in Test.

### Actual Test lock graph

- A direct task UPDATE obtains the task row lock before its row-level BEFORE triggers run.
- For relevant assignment/status changes, zz_tasks_reject_open_shipment_vehicle then locks the assigned vehicle. Therefore the current Test write path is task -> vehicle, not task -> driver -> vehicle.
- start_daily_work_plan_trip locks driver -> plan -> vehicle, then updates attached task statuses. Its task UPDATE obtains task row locks and fires the vehicle-locking task trigger.
- attach_daily_work_plan_tasks locks plan -> task rows in caller-supplied array order.

The three-transaction cycle remains possible:
1. T1 daily-plan start holds driver and vehicle, and waits for the plan held by T3.
2. T3 task attachment holds the plan and waits for a task row held by T2.
3. T2 direct task edit holds the task row and waits for the vehicle held by T1.

This is a source/catalog-derived wait-for cycle, not a reproduced runtime deadlock. The exact two-row edge is task -> vehicle versus vehicle -> task; the plan/task attachment path can form the three-transaction cycle.

### Missing eligibility enforcement in Test

The live Test tasks constraints enforce same-fleet foreign keys and a finite status/task-type set. The inspected constraints do not enforce a driver/vehicle pair check, active driver status, or a current licence expiry. The tasks_insert_managers and tasks_update_authorized RLS policies require a manager role and, when status is assigned, require both driver and vehicle IDs; they do not check driver active status or licence expiry.

Thus the repository migration 20261118194500_guard_task_assignment_eligibility.sql describes a desired database guard, but the currently inspected Test database does not have that guard. Direct PostgREST task writes remain available to authenticated managers. Do not claim assignment eligibility is DB-enforced in Test until a correctly designed replacement is installed and read-back verified.
### Implications

- Do not apply the old 20261118194500 migration as a quick fix: its row trigger runs after the task row is locked and then takes driver -> vehicle locks, which adds another task-first inversion rather than solving the current global cycle.
- Do not apply a trigger-only advisory lock; a row trigger cannot acquire the coordination lock before PostgreSQL has taken the task row lock.
- Move task create/edit/reassign/status writes behind controlled RPCs that lock required parent resources before task rows; only then revoke direct authenticated INSERT/UPDATE.
- Preserve manager authorization, same-fleet foreign keys, paired driver/vehicle assignment, active-driver and current-licence eligibility, demo/vehicle availability checks, task/plan membership, audit/idempotency behavior and trip uniqueness.
- Keep the live Test ownership-blind open-shipment guard as a separate behavioral defect: it can reject a valid task promotion when the vehicle's open shipment belongs to the same task/active daily plan. Do not remove it or broadly exempt all shipments.

No database schema, grants, RLS policies, triggers, functions or business rows were changed during this reinspection. No Production project was accessed or modified.

## Test-schema task/shipment guard source reconciliation — 29 December 2026

A follow-up read-only inspection confirmed the exact live Test binding:

- Trigger: `public.tasks.zz_tasks_reject_open_shipment_vehicle`, BEFORE INSERT OR UPDATE OF `fleet_id`, `assigned_vehicle_id`, `status`.
- Function: `private.reject_task_vehicle_if_open_shipment()`, SECURITY DEFINER, empty search_path.
- It locks the assigned vehicle and rejects if **any** open shipment is assigned to that vehicle. It does not inspect `shipments.task_id`, `daily_work_plan_tasks`, plan status, driver identity, or shipment-stop mapping.
- The current Test schema has the `daily_work_plan_tasks` association table. The current daily-plan start function updates all tasks attached to the active plan from `assigned` to `in_progress`, so this trigger can reject each legitimate task promotion even after the plan's own validation has established its shipments and physical stops.

The owning definition still cannot be located in the repository. Repository-wide GitHub code searches for the exact function and trigger names returned no source, and the checked branch trees contain no matching migration. The Test migration history contains the exact version `20261217091356` with name `enforce_shipment_vehicle_eligibility_test_alignment` (the corresponding test-alignment entry), but the repository does not contain a corresponding authoritative migration file that defines this task trigger. The tracked production migration with the similar name, `20261130150000_enforce_shipment_vehicle_eligibility.sql`, is a different implementation: it defines `private.validate_shipment_vehicle_eligibility()` on `public.shipments`, and does not create `public.tasks.zz_tasks_reject_open_shipment_vehicle`. The tracked `20261130150000_enforce_shipment_vehicle_eligibility.sql` migration defines a shipment-vehicle eligibility trigger, not this task-status guard. The tracked `20261217140000_allow_multi_customer_shipments_on_daily_run.sql` changes shipment/trip reservation guards but does not define the task trigger.

### Narrow remediation design to validate (not implemented)

The guard's business rule should be expressed in terms of work ownership, not a blanket vehicle-wide open-shipment prohibition:

1. For a standalone task transition, an open shipment can be exempted only when `shipment.task_id = NEW.id` and its fleet, assigned driver and assigned vehicle exactly match the task's fleet/driver/vehicle.
2. For a task attached to an active daily plan, an open shipment can be exempted only when its task is attached through `daily_work_plan_tasks` to that exact active plan, and the plan's fleet/driver/vehicle exactly match the task and shipment.
3. For the daily-plan case, every pending delivery stop for every exempted shipment must be mapped to a physical stop on that exact plan. A missing, duplicate, cross-plan or inconsistent mapping must fail closed.
4. All unrelated open shipments remain blockers, including same-vehicle shipments assigned to another driver, another task/plan, or no task.
5. Do not make this change until the current task/vehicle lock cycle is resolved. The trigger takes a vehicle lock after PostgreSQL has already locked the task row. Daily-plan start takes driver -> plan -> vehicle and later updates task rows; simply adding the ownership exemption does not remove the task -> vehicle versus vehicle -> task deadlock.
6. Recover or reconstruct the authoritative Test trigger migration into version control first, then add rollback-only SQL tests for standalone same-task allowance, active-plan multi-task allowance, unrelated-shipment rejection, wrong-driver/vehicle/fleet rejection, incomplete stop mapping rejection, and deterministic two-session assignment-vs-start races.

### Evidence and non-actions

The Test database currently contains three shipment rows, four task rows, and zero daily work plans. These counts are only the current Test snapshot; no attempt was made to manufacture operational records or reproduce the conflict. The trigger/function/schema inspection was read-only. No task, shipment, plan, trigger, migration history, or Edge Function was changed. No Production access or write was performed.

### Trigger execution-surface verification — 29 December 2026

A second read-only catalog check verified the trigger's execution boundary:

- The trigger is enabled in ordinary mode (tgenabled = 'O').
- The trigger function is owned by postgres.
- Its explicit function ACL contains only the owner privilege; direct EXECUTE checks returned false for anon, authenticated, and service_role.
- These ACL findings do not disable the trigger: the function is still invoked by PostgreSQL as the installed trigger. They only confirm that the function is not exposed as a directly callable RPC to those roles.

This is a useful security property to preserve when the authoritative migration is recovered. Any reconstructed migration must retain the private schema, empty search path, owner-only direct execution, and the trigger's intended firing scope. The function's business predicate and lock order still require correction and concurrency testing; the current ACL does not resolve either issue.

The repository tree was checked again on main, release/review-candidate-2026-12, the route-clearance base branch, the scanner integration branch, and the trailer-lock branch. None contains a migration defining this trigger or the exact Test history version. No source was synthesized and no database state was changed.

### Historical source recovered from Test migration metadata — 29 December 2026

The earlier statement that the task-trigger source could not be recovered has now been superseded by a read-only inspection of the full Test migration metadata. The source was found in the recorded statements array for:

- Version: 20261217091402
- Name: add_audited_shipment_vehicle_reassignment_test_alignment
- statements array length: 1; original SQL length: 11,190 characters
- rollback field: NULL

That exact SQL defines the task trigger and two companion reservation triggers, along with the audited shipment-vehicle reassignment table and RPC. The task trigger definition matches the live Test catalog inspection. The similarly named 20261217091356 migration is a separate shipment-vehicle eligibility definition and does not contain this task trigger.

The exact recorded SQL has been preserved as an audit artifact at:
.github/tests/test-db-migrations/20261217091402_add_audited_shipment_vehicle_reassignment_test_alignment.sql

This file is intentionally outside supabase/migrations. It is not a new migration, has not been applied, and must not be moved to the production migration chain. The Test database, its migration history, triggers and business rows remain unchanged.

This recovery closes the source-provenance gap, but not the behavioral or concurrency blockers. The recovered task trigger still performs a vehicle-wide open-shipment check without task/plan ownership matching, and it takes the vehicle lock after the task row has already been locked by the triggering UPDATE. The next implementation work must therefore be based on this exact recovered source, with rollback-only SQL behavior tests and deterministic two-session races, before any live Test change is considered.


### Refined task/plan lock graph — corrected from live Test catalog (29 December 2026)

The current Test task UPDATE path is task row -> vehicle row, because PostgreSQL locks the task row before the BEFORE trigger and the installed trigger then locks the assigned vehicle. The separate repository migration 20261118194500_guard_task_assignment_eligibility.sql is not installed in Test; if applied unchanged, it would add a driver lock after the task row and must not be mistaken for the live behavior or used as the lock-order fix.

Daily-plan start is driver -> plan -> vehicle -> task UPDATE. This yields a direct two-transaction deadlock possibility:
- T1 daily-plan start holds the vehicle and later waits for a task row.
- T2 direct task edit holds that task row and waits for the vehicle through zz_tasks_reject_open_shipment_vehicle.

The multi-task attach RPC has a separate deterministic-order issue: it locks plan first, then task rows in the caller's p_task_ids order. Concurrent attaches to different plans with overlapping task sets supplied in opposite orders can deadlock task A vs task B. Canonical UUID ordering is a required independent improvement, but it does not resolve the task/vehicle cycle above.

The exact Test source for zz_tasks_reject_open_shipment_vehicle was recovered from Test migration metadata version 20261217091402 and preserved as an audit artifact outside supabase/migrations. It is the open-shipment vehicle guard, not the missing driver/license assignment eligibility guard. The Test catalog confirms the trigger is enabled and its function is not directly executable by anon, authenticated or service_role; trigger invocation remains active.

No two-session deadlock was run. No migration or database write was made. Keep the ownership-blind open-shipment behavior, missing driver/license enforcement, direct client task writes and task/vehicle lock inversion as separate findings; do not conflate them or patch one as if it resolves the others.


## Two-transaction daily-start deadlock cycle — corrected live Test graph (29 December 2026)

The current Test catalog confirms this possible wait-for cycle:

- T1 — daily-plan start: locks driver -> plan -> vehicle, then updates attached tasks to in_progress. The UPDATE must lock each task row and fires the vehicle-locking task trigger.
- T2 — direct task assignment/edit: the UPDATE locks the task row first; the live zz_tasks_reject_open_shipment_vehicle BEFORE trigger then tries to lock the assigned vehicle.

A possible cycle is:
1. T1 daily-plan start owns the vehicle and later waits for a task row.
2. T2 direct task edit owns that task row and waits for the vehicle held by T1.

Two additional inversions must be covered by the same redesign:
- Ordinary start_trip_with_inspection locks task -> driver -> vehicle, while daily-plan start locks driver -> plan -> vehicle -> task. If ordinary start owns the task and waits for the driver while daily-plan start owns the driver and waits for the task, they can deadlock.
- Task-linked create_shipment_for_customer locks task -> customer/idempotency bindings -> vehicle through shipment triggers. Daily-plan start owns the vehicle before it updates the task, so this is another task -> vehicle versus vehicle -> task inversion.

These are source/catalog-derived possible deadlocks, not reproduced runtime deadlocks. They are sufficient to block a partial lock migration. The current Test task trigger adds task -> vehicle. The repository-only migration 20261118194500_guard_task_assignment_eligibility.sql would add task -> driver -> vehicle if applied, but is not installed in the current Test project and must not be treated as live state. The code-only standalone-start membership guard added in this branch can prevent the ordinary start bypass for tasks already attached to a non-cancelled plan, but it does not fix direct task edits or task-linked shipment creation.

A separate attach-vs-attach hazard exists: attach_daily_work_plan_tasks locks plan -> task rows in caller-provided order. Concurrent attaches to different plans with overlapping task IDs in opposite array order can deadlock task A vs task B. Sorting IDs canonically can address that independent hazard but does not solve the task/vehicle cycle.

### Required remediation boundary

Move direct task writes to controlled RPCs that acquire the complete required parent-resource set before task rows, and align trip start/finish, task-linked shipment creation, plan membership/start/finish, shipment reassignment, stop-skip, load operations, proof writes, and trailer lifecycle to the agreed hierarchy. Then revoke direct authenticated task INSERT/UPDATE and verify the grants and RLS read-back.

No database or application behavior was changed. Do not apply a partial lock migration until deterministic two-session tests reproduce and eliminate the task/vehicle and attach-vs-attach races and prove authorization, eligibility, plan membership, audit, idempotency and trip uniqueness.

## Client task-write boundary verification — 29 December 2026

A targeted source review of the current route-clearance branch confirms that the task lock graph is not yet protected by a complete server-controlled write boundary:

- `app/tasks/page.js` creates tasks with a direct authenticated PostgREST `INSERT` into `public.tasks`.
- The edit flow directly updates task attributes, including `assigned_driver_id`, `assigned_vehicle_id`, and `status`, through PostgREST `UPDATE`. It performs a prior read of task/trip state, but that read is not an atomic serialization boundary and cannot prevent the later update from racing with plan start.
- The manual status flow directly updates `status` through PostgREST after a separate trip lookup. The pre-read does not close the race with trip/plan activation.
- The inspected `app/daily-work/page.js` routes plan creation, task attachment, start, skip, activation, load recording, and shipment-stop mapping through database RPCs. This is a useful existing boundary, but task creation/edit/status remains outside it.
- Test schema grants `authenticated` SELECT/INSERT/UPDATE/DELETE on `public.tasks`. RLS policies allow manager INSERT and manager UPDATE for the allowed statuses. No DELETE policy was present in the inspected policy set. Therefore direct INSERT/UPDATE are real supported database paths, not just unused frontend code.

### Consequence

A new trigger that waits on a fleet/operation advisory lock cannot safely retrofit the lock before the task row is acquired: PostgreSQL takes the UPDATE row lock before firing a row-level BEFORE trigger. If a plan-start transaction already owns the advisory/parent lock and later needs the task row, the direct UPDATE can own the task row while waiting for that same advisory/parent lock, recreating the cycle.

### Required cutover sequence

1. Introduce authenticated, narrowly scoped task mutation RPCs for create, edit/reassign, and permitted manual status transitions. Each RPC must authenticate the actor, resolve fleet membership from trusted DB state, preserve role restrictions, enforce task/driver/vehicle eligibility, preserve existing return/error semantics, and append required audit events.
2. Route every task INSERT/UPDATE path in the client through those RPCs. Search all app, API, server-action, and background paths; do not rely on the currently inspected pages alone.
3. Only after all supported callers are migrated, revoke direct authenticated INSERT/UPDATE on `public.tasks` and retain SELECT according to the existing role/assignment policy. Keep any privileged service path explicit and audited.
4. Define one lock protocol shared by task mutation, task attachment, plan activation/start/finish, driver stop-skip, shipment reassignment/proof, and vehicle/trailer lifecycle. A fleet-wide transaction advisory lock is a possible serialization primitive but is not approved by this audit: it would serialize all operational writes within a fleet and still must be acquired before any conflicting row lock on every participating path.
5. Preserve the current business invariants: a task must have driver and vehicle together; assigned driver must be active with a current recorded licence; vehicle must belong to the fleet, be non-demo and eligible; started/completed tasks cannot be reassigned; only allowed roles may create/edit/cancel; a task cannot be cancelled while planned/active trip exists; task-plan membership and one-trip uniqueness remain enforced.
6. Add deterministic multi-session tests for direct API bypass denial, task create/edit/status authorization, reassignment-vs-start, attachment-vs-start, finish-vs-edit, and retry/error behavior before applying a Test migration.

No client code, grants, RLS policies, triggers, or database functions were changed during this read-only verification. The Test database was inspected only. The task write cutover and global lock redesign remain unimplemented; route assessment must remain ungated and fail closed until this is resolved.


## Candidate resource-scoped lock hierarchy — design only, not approved (29 December 2026)

A further Test-schema read confirmed two useful existing patterns and one structural limitation:

- `public.reassign_shipment_vehicle` locks the replacement vehicle before locking the shipment row. Its vehicle eligibility trigger re-locks the same vehicle in the same transaction; this is safe re-entrant locking and preserves parent-before-child ordering for that path.
- Deferred trip/vehicle consistency triggers call `private.assert_driver_trip_status` and `private.assert_vehicle_trip_status`, which lock the driver or vehicle row at constraint-check time. Any redesigned trip path must account for these deferred locks and ensure it already owns the same parent row.
- `daily_work_plan_tasks_unique_task` is unique only on `(fleet_id, plan_id, task_id)`; it does not enforce one open plan per task by itself. The RPC's cross-plan check plus task-row lock is currently responsible for rejecting a second open-plan attachment. Keep that check after the task lock and preserve its current semantics.

### Preferred direction for enterprise scale

A fleet-wide advisory mutex would be simpler to reason about, but it would serialize unrelated operations across every truck in a large fleet. It is therefore not the preferred default for TruckSafe's 200+ vehicle target.

A candidate resource-scoped hierarchy to validate is:

1. Active customer parent rows, sorted by UUID, when the operation creates or links customer-owned resources.
2. Request/idempotency binding rows in a fixed table order (customer-shipment binding before generic create-request binding), then by stable key.
3. Driver parent rows, sorted by UUID.
4. Vehicle parent rows, sorted by UUID.
5. Daily-plan parent rows, sorted by UUID.
6. Task rows, sorted by UUID.
7. Shipment rows, sorted by UUID.
8. Shipment-stop rows, sorted by shipment ID then sequence/UUID.
9. Daily physical-stop and mapping rows in a documented stable order.
10. Trip rows, only after all parent/operational rows needed by the operation are locked and the original trip identifiers are revalidated. Trailer rows remain children of vehicle locks and must be locked in sorted UUID order before any path releases the vehicle parent lock.
This is a candidate hierarchy, not a migration instruction. Each operation may lock a subset, but must not acquire a later class and then subsequently request an earlier class. The task-linked create_shipment_for_customer overload must be refactored to reserve/validate its customer and idempotency bindings before driver/vehicle parents, then lock/revalidate the task, then create/link the shipment; calling the current nested idempotent create path only after taking the task lock is not compatible with this order. For any multi-resource task reassignment, the RPC must first read the old assignment without locking, lock the union of old/new driver IDs in sorted order, then the union of old/new vehicle IDs in sorted order, then lock the task and revalidate the assignment snapshot. If the snapshot changed while waiting, abort with a retryable conflict rather than taking newly discovered parent locks out of order.

### Required path conversions before adoption

- Ordinary trip start: replace task -> driver -> vehicle with driver -> vehicle -> task; read candidate IDs first, lock parents, then lock/revalidate the task.
- Daily-plan activation/start: use driver -> vehicle -> plan -> tasks; the activation and start paths must agree, and attached task IDs must be locked in sorted UUID order.
- Task create/edit/reassign/status: route through authenticated RPCs that acquire parent locks before task row locks. Remove the direct authenticated PostgREST INSERT/UPDATE path only after all callers have moved and read-back proves the replacement grants/RPCs.
- Daily load/stop skip: preserve the driver-before-plan relationship; add/retain the vehicle parent lock only where required by the chosen hierarchy, then lock plan and subordinate stop rows.
- Daily task attachment: resolve plan's driver/vehicle, lock those parents, then plan, then task rows sorted by UUID; revalidate plan status and assignments.
- Trip finish: read trip identifiers without locking, then lock driver -> vehicle -> plan -> task -> shipments/stops in the agreed order; lock and revalidate the trip row last. This requires a carefully tested rewrite because the current implementation is task -> driver -> plan -> vehicle.
- Shipment vehicle reassignment: preserve vehicle-before-shipment; if driver assignment participates in validation, lock driver before vehicle and revalidate shipment assignment before updating. Existing RPC already locks the candidate vehicle before shipment.
- Delivery proof: shipment -> shipment-stop is a child-only path and may remain a subset only if it never requests driver, vehicle, plan or task locks later in the same transaction.
- Trailer lifecycle: preserve vehicle -> trailer; trip triggers that change trailer status must be proven compatible with the parent lock already held by the trip path.

### Rejection criteria

Do not adopt this hierarchy unless source inventory proves every direct SQL, PostgREST, RPC, trigger, deferred constraint, Edge Function, scheduled job and service-role path either follows the same hierarchy or is a child-only path that never waits for a parent. Add deterministic two-/three-session tests for every race listed above, including opposite UUID order and stale pre-read/revalidation. Test must also prove no duplicate plan membership, no lost assignment, no duplicate trip, no missing delivery evidence, no privilege escalation, and preserved audit/idempotency behavior.

No code, grants, RLS, triggers, migrations, or business rows were changed for this design note. The proposed hierarchy is not yet implemented or approved.


## Additional shipment creation and stop-result participants — Test schema read-only (29 December 2026)

The function-definition inventory was expanded to include shipment creation and stop completion. It found another task-first path that must be included in any global lock redesign:

- The task-linked overload `public.create_shipment_for_customer(..., p_task_id uuid)` locks the task row `FOR UPDATE` first. It then calls the customer/idempotent shipment-creation path, which locks the active customer, the customer-shipment idempotency binding, and the generic create-request idempotency binding before shipment INSERT triggers lock the assigned vehicle. Its effective order therefore includes task -> customer -> idempotency -> vehicle -> shipment.
- This is incompatible with the candidate hierarchy. If a reassignment or trip-start transaction holds the vehicle and waits for the task while task-linked shipment creation holds the task and waits for the vehicle, a two-transaction cycle is possible. The task-linked shipment RPC must reserve/validate customer and idempotency rows first, pre-read the task assignment, lock required driver/vehicle parents, then lock/revalidate the task before creating/linking the shipment.
- The non-task `create_shipment` implementation checks driver status with an ordinary SELECT (no row lock) before inserting. The inspected shipment trigger set locks the vehicle but did not show a corresponding driver row lock. This should be reviewed against the driver-deactivation guard: shipment creation should not be able to commit an assignment to a driver concurrently being deactivated. Add a driver parent lock and post-lock status revalidation if the broader source/trigger inventory confirms no equivalent lock already exists.
- The task-linked overload must preserve the exact idempotent retry rule: a committed request may be replayed after the task later starts only when that same idempotency key already created the same task-linked shipment. A new shipment must remain prohibited for a started/completed task.
- `public.record_shipment_stop_result` locks shipment -> stop -> stop-line rows, then updates the stop and shipment. This is a child-only completion path; it can remain a subset of the proposed hierarchy only if it never later requests driver, vehicle, plan or task locks. The trip-finish path must continue to lock shipment and stop rows in a stable matching order.
- `public.create_shipment_for_customer` without a task ID locks the active customer, then customer-shipment idempotency binding, then generic create-request idempotency binding before shipment creation/vehicle trigger work. `public.link_shipment_customer` locks customer -> shipment. Preserve customer/idempotency-before-parent-resource ordering when refactoring task-linked creation.

This read-only function inventory found the following database function writers among the operational tables: `activate_daily_work_plan`, `attach_daily_work_plan_tasks`, `create_daily_work_plan`, `create_shipment`, both `create_shipment_for_customer` overloads, `finish_trip`, `link_shipment_customer`, `reassign_shipment_vehicle`, `record_daily_load_operation`, `record_shipment_stop_result`, `start_daily_work_plan_trip`, `start_trip_with_inspection`, plus trailer and compliance trigger helpers. It does not include direct PostgREST writes or every trigger side effect, so it is not a complete inventory by itself.

No SQL function, trigger, grant, RLS policy, or business row was changed. These findings add a required participant to the design and further confirm that no partial lock migration is safe.


## Ordinary task-start bypass of active daily-plan controls — Test schema read-only (29 December 2026)

The current Test definition of public.start_trip_with_inspection was checked against public.start_daily_work_plan_trip:

- start_daily_work_plan_trip requires the daily plan to be active, verifies current weighing evidence (timestamp, source, reference), validates gross/axle limits against the reviewed vehicle profile, checks shipment/task/physical-stop mappings, and then creates a trip with daily_work_plan_id.
- start_trip_with_inspection locks only the task, driver and vehicle. It does not reference daily_work_plan_tasks or daily_work_plan_id, and it does not check whether the task belongs to a planned/active daily plan.
- The ordinary task-start RPC does not require the daily-plan weighing evidence or ordered physical-stop mapping checks.

Therefore, during the interval after plan activation and before the daily-plan trip has promoted its tasks, a manager/driver can potentially start an attached task through the ordinary RPC instead of the daily-plan path. That ordinary path may bypass the daily-plan-specific weighing and route-stop preconditions. This is a source-level gap; no business rows were created and no runtime start was attempted.

This also creates a separate lock inversion:
- Ordinary start_trip_with_inspection locks task -> driver -> vehicle.
- Daily-plan start locks driver -> plan -> vehicle -> task UPDATE.
If ordinary start holds the task while waiting for the driver, and daily-plan start holds the driver while later waiting for the same task, the transactions can deadlock. The ordinary start RPC must be included in the same controlled parent-before-task protocol; a simple extra membership SELECT without serialization would leave a race.

Required behavior to implement and test:
1. A task attached to an active/planned daily plan cannot start through the standalone task RPC; it must start through the plan RPC that validates the complete route/load/stop evidence.
2. The membership/status check must be atomic with trip creation and task state transition, under the canonical lock protocol.
3. Both trip-start RPCs must eventually require and consume the same server-authoritative route assessment contract, with plan ID/load revision/ordered stops bound where applicable. No route provider approval is implied by this audit.
4. Concurrent standalone start vs daily-plan start must produce exactly one valid outcome, no deadlock, no duplicate trip, and no bypass of weighing evidence.

No function, trigger, grant, policy, or business row was changed. This is an additional blocker before route-clearance enforcement can be considered complete.

## Task-write boundary: live Test privilege and trigger read-back — 29 December 2026

A fresh read-only catalog check of the Test project `yxxrgblpqzhnnyojbwcr` confirms the task-write cutover is not present:

- `authenticated` has table-level SELECT, INSERT, UPDATE and DELETE privileges on `public.tasks`. RLS currently provides manager/dispatcher INSERT and UPDATE policies, with status and assignment-pair conditions; the SELECT policy includes managers, safety managers and active assigned drivers.
- No DELETE policy was returned by `pg_policies`. The DELETE table grant therefore does not by itself establish that authenticated users can delete rows under RLS; retain the distinction between SQL privilege and effective row policy.
- The live task triggers are `guard_driver_task_update`, `reject_demo_vehicle_task_assignment`, `set_updated_at`, and `zz_tasks_reject_open_shipment_vehicle`. The last trigger locks the assigned vehicle from a BEFORE INSERT/UPDATE trigger, after PostgreSQL has already acquired the task row lock.
- The repository migration `20261118194500_guard_task_assignment_eligibility.sql` is not represented in the live Test trigger catalog: `validate_task_assignment_before_write` is absent. Its assignment-pair CHECK constraints are also absent from the live Test constraint catalog. Do not treat the repository migration as installed Test behavior.
- The current task UI still writes directly through PostgREST: task INSERT, task UPDATE/reassignment, and manual status UPDATE. Its prior reads are not atomic with the writes. The reviewed task, daily-work, shipment and driver pages show no other direct task INSERT/UPDATE path in those four screens; this is not a complete inventory of every API, Edge Function, SQL, or service-role caller.
- No task-specific audit-event table exists in the live `public`/ `private` table inventory. A controlled mutation RPC design must define append-only audit coverage rather than silently losing change history.

This evidence reinforces that direct task writes cannot simply be revoked as an isolated fix: first implement and verify authenticated create/edit/reassign/status RPCs, migrate every supported caller, preserve existing RLS read scope and role rules, add database-side assignment-pair and driver/vehicle eligibility enforcement, define task audit events, and test the complete lock hierarchy. Only then may direct authenticated INSERT/UPDATE be revoked. No Test schema, data, grants, policies, triggers, or functions were changed by this inspection.


## Standalone task-start membership guard — code-only remediation (29 December 2026)

A fail-closed migration has been added to this branch:

- Migration: 20261229100000_block_standalone_start_for_daily_plan_tasks.sql.
- It patches the existing start_trip_with_inspection definition only if the exact expected status guard occurs exactly once and no prior daily_work_plan_tasks membership check exists. It fails closed on an unexpected function definition.
- After the task row is already locked and its status is validated, it checks membership using a plain MVCC SELECT (no FOR UPDATE/FOR SHARE). A task associated with any non-cancelled daily plan must be started through the daily-plan RPC.
- The guard deliberately does not take a plan or membership row lock after the task lock; that would add another lock-order edge.
- Static contract coverage was added to route-assessment-lock-order-contract.test.mjs.

Validation: product-branch push run #1865 passed the complete unit/safety CI job. The live ClamAV integration job was skipped because the private scanner worker is not provisioned.

This migration has **not** been applied to Supabase Test. The current Test daily-plan start still conflicts with the ownership-blind task open-shipment trigger, and the broader task/vehicle lock inversion is unresolved. Applying only the standalone-start guard would remove an unsafe bypass without restoring a working daily-plan start path; wait until the task/vehicle trigger and controlled write protocol are corrected together. No Test or Production database function, schema, grant, policy or business row was changed.

## Direct task mutation boundary — exact UI write inventory (29 December 2026)

A focused source read of `app/tasks/page.js` confirms three authenticated-browser write paths remain:

1. **Create:** direct `tasks.insert(payload)`. The payload includes fleet ID, title, task type, description, pickup/delivery addresses, scheduled time, assigned driver, assigned vehicle, derived pending/assigned status, and a client-supplied `created_by`.
2. **Edit/reassign:** direct `tasks.update(...)` of title/type/description/addresses/schedule/driver/vehicle/status, with a client-side pre-read of task status and linked trip, followed by a status-filtered UPDATE. The pre-read is not atomic with the UPDATE. The task BEFORE trigger can acquire a vehicle lock after PostgreSQL has locked the task row.
3. **Manual status/cancel:** direct `tasks.update({status})`. Cancellation first checks for planned/active trips in a separate query, then writes status in a separate request; that check is therefore raceable and must move into the same database transaction as the status change.

The UI's local validation of driver activity, licence expiry, vehicle availability, and same-fleet membership is useful feedback only; it cannot be the authorization or integrity boundary. Database-side mutation must re-resolve the authenticated actor and fleet role, derive `created_by` from `auth.uid()`, validate driver/vehicle pair completeness and same-fleet ownership, check active driver/licence and vehicle eligibility using the eventual canonical lock protocol, reject edits after trip creation/start, and enforce cancellation eligibility atomically.

### Required controlled-write contract before revoking direct writes

- Provide authenticated create, edit/reassign, and status-transition operations (separate RPCs or one strictly typed operation RPC). No browser-supplied actor ID, role, or trusted fleet identity.
- Every operation must validate allowed status transitions and all referenced rows inside one transaction, with a stable, reviewed lock order shared with plan start/finish, task-linked shipment creation, vehicle/trailer lifecycle, and shipment writers. Do not invent a task-first or driver-first prefix before the global wait-for graph is resolved.
- Use an expected task revision (or equivalent compare-and-swap token) for edits so stale forms cannot overwrite newer operator changes. The database must return an explicit conflict when the revision/status changed.
- Append an immutable task audit event in the same transaction for create, edit, reassignment, cancellation, and other allowed transitions. Record actor, fleet, task, operation, before/after values or canonical safe diff, request/idempotency key, and timestamp; do not store credentials or unnecessary personal data.
- Make cancellation's no-planned/no-active-trip rule transactional. Reconcile task membership in planned/active/completed daily plans before permitting cancellation or reassignment; do not silently detach or strand a task.
- Preserve existing role-scoped SELECT access. After all callers (web UI, API routes, Edge Functions, service-role jobs and any integrations) are inventoried and migrated, revoke direct authenticated INSERT/UPDATE and prove the RPC grants/policies cannot be bypassed.
- Add deterministic database concurrency tests for edit/reassign vs ordinary start, edit/reassign vs daily-plan start, cancellation vs plan activation/start, task-linked shipment creation vs start/finish, and concurrent attachment of overlapping task IDs in different input orders. Assert both no deadlock and correct final membership/assignment/trip/audit state.

No task mutation RPC, grant change, policy change, or migration was made as part of this contract documentation. The global lock-order blocker remains open; canonical sorting of one input array alone is not a sufficient remediation.


## Driver deactivation and active-driver reservation enforcement — Test divergence (29 December 2026)

A fresh catalog comparison found that Test also lacks the repository's driver reservation guard migration 20261201090000_guard_driver_deactivation_for_reserved_work.sql:

- The migration version is not recorded in Test history.
- private.prevent_driver_deactivation_with_reserved_work() and private.require_active_driver_for_reserved_work() are absent.
- No BEFORE UPDATE OF status trigger named prevent_driver_deactivation_with_reserved_work exists on public.drivers.
- No active-driver reservation triggers exist on public.tasks or public.shipments.
- The only live drivers triggers are set_updated_at and the deferred drivers_active_trip_state_consistency trigger. The latter checks active trips and active daily plans after a driver status update; it does not check assigned/in-progress tasks, planned daily plans, or open shipments.

The app/drivers/page.js currently pre-reads planned/active trips, assigned/in-progress tasks, planned/active daily plans and open shipments, then directly updates public.drivers.status. Those separate reads are not atomic with the status UPDATE. A concurrent reservation can therefore race the UI checks. The UI is not a database security boundary.

The repository migration 20261201090000 would add a BEFORE driver-deactivation guard, but it also adds child-table triggers that lock the driver row from task/trip/plan/shipment BEFORE triggers. On UPDATE, PostgreSQL has already locked the child row before those triggers run. Applying that migration unchanged would introduce more child -> driver edges:
- task -> driver on task assignment/status reservation;
- shipment -> driver on shipment assignment/status reservation;
- trip -> driver on trip status reservation.

Those edges conflict with the parent-first resource hierarchy and can deadlock against trip finish, daily-plan finish, or other operations that lock driver before task/shipment rows. Do not apply the old migration unchanged.

Required replacement:
1. Make task assignment/status, trip start/finish, shipment creation/reassignment/stop-result and driver deactivation use a shared parent-first protocol, locking the driver row before child task/trip/shipment rows.
2. Add a driver BEFORE status-change guard that runs while the driver row is already locked and rejects off_duty while planned/active trips, assigned/in-progress tasks, planned/active daily plans, or open shipments remain.
3. Ensure shipment status-only transitions that do not change the assigned driver do not acquire a late driver lock after the shipment row; if driver eligibility must be rechecked, lock the driver before shipment in the RPC.
4. Preserve active-driver and licence-expiry checks for new reservations, same-fleet checks, manager authorization and all existing UI feedback.
5. Add deterministic races for driver deactivation vs task assignment, shipment creation, shipment stop-result/partial delivery, trip start and plan activation.

No driver/task/shipment function, trigger, grant, policy, or business row was changed. This is a Test-only schema finding; no Production project was accessed or modified.


### Driver licence expiry coverage in the current Test RPCs

A direct function-definition scan found:
- start_trip_with_inspection checks license_expires_at before trip start.
- start_daily_work_plan_trip checks license_expires_at before daily-plan trip start.
- activate_daily_work_plan does not check license_expires_at before changing the plan to active.
- create_shipment and both create_shipment_for_customer overloads do not check license_expires_at when reserving a driver for shipment work.
- No live task-assignment trigger checks active driver status or licence expiry; task assignment can therefore persist an expired/inactive driver reference even though later trip start rejects it.

This is a consistency/UX gap as well as a security boundary issue. The final parent-first reservation RPC/trigger design must reject inactive or expired drivers at assignment and plan activation, while keeping the final trip-start checks as a second fail-closed gate. The current code-only standalone-plan membership guard does not address licence eligibility.


## Direct driver-status and task-cancellation write boundary — fresh Test verification (29 December 2026)

A further read-only Test catalog check confirms the live driver state guard is narrower than the UI's deactivation preflight:

- `authenticated` has table-level SELECT, INSERT, UPDATE and DELETE grants on both `public.drivers` and `public.tasks`. Effective row access remains subject to RLS.
- Driver INSERT/UPDATE/DELETE RLS policies are limited to owner/fleet_manager. Driver SELECT additionally permits dispatchers/safety managers and the assigned driver.
- Task INSERT/UPDATE policies permit owner/fleet_manager/dispatcher, with status and assignment-pair constraints. Task UPDATE's WITH CHECK rejects a row only when an active trip exists for that task; it does not atomically reject a planned trip, a daily-plan reservation, or all linked shipment reservation states.
- Live `drivers_active_trip_state_consistency` is a DEFERRABLE INITIALLY DEFERRED constraint trigger after driver status updates. Its function checks only active trips and active daily work plans. It does not check planned trips, assigned/in-progress tasks, planned plans, or open shipments.
- The driver page separately pre-reads planned/active trips, assigned/in-progress tasks, planned/active daily plans, and open shipments, then directly updates `drivers.status`. These checks and the UPDATE are separate requests and can race.
- The task page separately pre-reads task status and linked trips before direct UPDATE; cancellation separately checks planned/active trips before a direct status update. These checks are not atomic with the write.
- The current Test `guard_driver_task_update` trigger is a driver self-service guard; it does not implement manager-side active/licence reservation validation. The current open-shipment vehicle trigger locks the vehicle after the task row has already been locked.

The correct next implementation unit is not an isolated driver trigger. Driver deactivation, task create/edit/reassign/cancel, shipment assignment/status transitions, daily-plan activation/attachment, and trip start/finish must share one parent-first reservation protocol. In particular:
1. Acquire affected driver and vehicle parent locks in a globally agreed order before task, plan, shipment, stop, or trip child-row locks.
2. Validate driver active status and licence expiry inside the same transaction for every new reservation and plan activation; keep trip-start checks as a second fail-closed gate.
3. Reject driver deactivation transactionally while any planned/active trip, assigned/in-progress task, planned/active daily plan, or open shipment remains.
4. Make cancellation and reassignment compare the expected task revision and validate trip/plan/shipment membership atomically; append an audit event in the same transaction.
5. Migrate every browser caller to the controlled RPC boundary before revoking direct authenticated INSERT/UPDATE; preserve manager role scope and driver self-service status transitions.
6. Add deterministic concurrent-session tests for deactivation vs each reservation path, cancellation vs trip/plan activation, and assignment changes vs trip start/finish.

No database functions, triggers, grants, RLS policies, migration history, or business rows were changed by this inspection. This is documentation of the confirmed Test state, not a claim that the write-boundary fix has been implemented.

## Corrected operational lock sequence — fresh Test function-definition read (29 December 2026)

This section supersedes earlier lock-order summaries wherever they conflict with the current live Test definitions read on 29 December. In particular, the prior description of `finish_trip` as task -> driver -> plan -> vehicle is stale, and the earlier description of task-linked shipment creation as task-first is reversed. Definitions were read directly from `pg_get_functiondef` in Test project `yxxrgblpqzhnnyojbwcr`.

### Current confirmed sequences

- `finish_trip`: reads candidate trip identifiers without locking the trip; locks driver -> vehicle -> daily plan (when present) -> task (when present) -> linked shipments in stable ID order -> shipment stops in shipment/sequence order. For a daily-plan trip (whose trip `task_id` is null), it then locks attached tasks in task-ID order -> linked shipments in shipment-ID order -> shipment stops -> delivery proofs -> delivery notes -> physical daily-work stops in sequence/ID order -> trip row. It then updates trip, vehicle, plan and task statuses. This is parent-first and materially differs from the stale task-first summary above.
- `create_shipment_for_customer(..., p_task_id)`: reads task assignment without a lock, invokes the base customer/idempotency shipment-creation path first, then locks and revalidates the task, and finally updates the already-created shipment to link it to that task. Its order is customer/idempotency and shipment-creation/vehicle-trigger work -> task lock -> shipment link update; it is not task -> customer. This still conflicts with finish paths that lock task before linked shipment rows, so a two-transaction cycle remains possible: task-linked creation can hold shipment/vehicle-side resources while waiting for task; finish can hold task while waiting for shipment. The wrapper must be redesigned so all required resources are locked in one agreed order before mutation, preserving exact idempotent replay semantics.
- `record_shipment_stop_result`: snapshots assignment, locks driver -> vehicle -> shipment -> existing stop-event idempotency row (if any) -> shipment stop -> each shipment-stop-line row, then updates lines, stop, event and shipment. It explicitly takes both driver and vehicle parents before shipment; it does not lock daily plan or task rows.
- `reassign_shipment_vehicle`: snapshots shipment assignment, locks assigned driver (when present) -> old/new vehicle parents in sorted UUID order -> shipment, then validates reservation state and writes the reassignment event. It does not lock task or daily-plan rows; task-linked shipments are rejected after the shipment row is locked. Plan/task reservation checks are reads, so concurrency with attachment or assignment changes still requires a shared serialization design.
- `activate_daily_work_plan`: locks assigned driver -> plan -> vehicle, then rechecks active status and licence expiry before activation. The live Test definition does check licence expiry; the earlier statement that activation lacks this check is stale.
- Non-idempotent `create_daily_work_plan`: locks driver -> vehicle before creating the plan. Its idempotent overload first claims/locks its request-idempotency row and then delegates to the resource-locking implementation.
- `attach_daily_work_stop_shipment_stops`: locks plan -> physical daily stop -> shipment stop -> shipment. `detach_daily_work_stop_shipment_stop` uses plan -> mapping -> physical stop -> shipment -> shipment stop. Same-plan mutations serialize on the plan row; cross-plan overlap and interactions with stop-result/finish still require deterministic race tests.
- `attach_daily_work_plan_tasks`: locks plan -> task rows in caller-supplied array order. It remains vulnerable to opposite-order task locking for overlapping attachments across different plans; canonical ordering is needed, but is not a global lock-order fix by itself.

### Revised graph and remaining blockers

1. Current `finish_trip` parent prefix is driver -> vehicle, then plan/task children. Do not rely on older task -> driver -> vehicle notes when designing new writers.
2. Task-linked shipment creation's shipment-before-task order remains incompatible with finish's task-before-shipment order. This is a confirmed reverse edge and requires coordinated redesign, not a local lock reorder.
3. Stop-result and shipment-reassignment writers already acquire driver/vehicle parents before shipment rows. Preserve that property; do not add late driver/vehicle locks from shipment or stop triggers.
4. Plan attachment and detachment share a plan-first serialization boundary, but their subordinate row order differs. Prove cross-plan and finish interactions before treating the hierarchy as safe.
5. The task open-shipment trigger and direct browser task writes remain separate hazards. A row trigger cannot acquire a parent coordination lock before PostgreSQL has already locked the task row.
6. The earlier licence-gap statement for `activate_daily_work_plan` is corrected: current live Test checks active status and non-null, non-expired `license_expires_at` after locking the driver. Task assignment and shipment creation still need a verified reservation-time active/licence gate; this correction does not close those gaps.

### Required next tests before schema changes

- Task-linked shipment creation vs standalone and daily-plan `finish_trip`, asserting no deadlock and exactly one correct task/shipment association.
- Shipment stop-result vs trip finish and shipment reassignment, including same shipment and different stops.
- Plan attach/detach vs stop-result and daily-plan finish, including overlapping shipment-stop identities across different plans.
- Concurrent task attachments with reversed input UUID order across two plans.
- Plan activation vs driver deactivation and task/shipment reservation, asserting licence and active status at commit.
- Daily-plan creation vs vehicle/driver reservation and trip start.
- Each race must assert both absence of deadlock and final business invariants; static source ordering alone is insufficient.

This is a read-only correction to the audit. No SQL function, trigger, grant, RLS policy, migration history, or business row was changed. No Test or Production schema was modified.


## Concurrency-test execution capability check — Test and CI (29 December 2026)

A read-only capability check was performed before attempting any operational race test:

- The confirmed Test database is PostgreSQL 17.11.
- The `dblink` and `pg_background` extensions are not installed.
- Two simultaneous, read-only SQL requests returned distinct backend PIDs (`1419732` and `1419734`), confirming that the SQL connector can obtain separate database sessions. This probe used only `pg_backend_pid()` and `pg_sleep(1)`; it did not acquire application row locks or change schema/business data.
- The current `.github/workflows/product-branch-tests.yml` job has no PostgreSQL service/container and the repository's `test:ci` suite is Node-based/static for these lock contracts. It therefore does not currently provision an isolated, disposable database seeded with the relevant operational schema and migration state.
- A valid deterministic concurrency suite must execute the real function definitions against an isolated database, hold transactions at explicit barriers, and assert final rows plus deadlock/serialization outcomes. A static regex test or an advisory-lock-only demonstration is not equivalent.
- Do not enable extensions, create helper objects, change production/Test schemas, or invoke business RPCs with fabricated operational rows merely to claim a race test. First establish an isolated CI database fixture and reproducible migration baseline; then implement the controlled-write protocol and execute the full race matrix there before any Test migration is considered.

This check narrows the blocker: independent sessions are available, but a safe, repeatable fixture/harness for exercising the actual business transactions has not yet been established. No extension, schema, function, trigger, grant, RLS policy, migration-history entry, or business row was changed.


## Controlled-write caller and isolated PostgreSQL harness source check — 29 December 2026

A further source-level check was completed against the current PR branch:

- `app/tasks/page.js` (609 lines) still contains direct task writes: edit/reassignment via `tasks.update` at lines 307–327, creation via `tasks.insert` at line 328, and manual status/cancellation via `tasks.update` at line 358. The page also starts trips through `start_trip_with_inspection` at line 428. These are distinct call paths and must be migrated together before direct authenticated task writes can safely be revoked.
- `app/drivers/page.js` contains direct driver edit/create at lines 148–149 and direct status update at line 230. Reservation preflight reads begin around line 198 and are not transactionally bound to the status update.
- The old repository migration `20261118194500_guard_driver_task_assignment_eligibility.sql` is absent from this PR branch; it must not be assumed to exist in the current deployable migration chain. The live Test catalog/history remains the authority for the Test state.
- The current standalone-start guard migration `20261229100000_block_standalone_start_for_daily_plan_tasks.sql` is present in the repository but remains unapplied to live Test. Its membership query is deliberately read-only after the task lock; adding row locks to that membership check would introduce another lock edge.
- `package-lock.json` contains Supabase JS and the Supabase CLI but no direct PostgreSQL Node client dependency. `supabase/config.toml` specifies a local PostgreSQL 17 database port of 55432, but the current product-branch workflow does not start a local Supabase stack or PostgreSQL service.

### Safe implementation order

1. Add an isolated PostgreSQL 17 service/job to CI and choose an explicit client/driver strategy; do not silently depend on a developer-local database or the hosted Test project.
2. Establish a reproducible schema fixture from the authoritative migration chain plus explicitly labelled Test-only alignment artifacts. Fail the job if required migrations are missing or the fixture differs from the expected version.
3. Implement the parent-first resource reservation protocol in SQL, with authenticated wrappers deriving actor/fleet/role from the session; include task create/edit/reassign/cancel, driver deactivation, task-linked shipment creation, plan membership/activation, and trip start/finish.
4. Migrate every browser/API caller and add expected-revision checks plus append-only audit events in the same transaction.
5. Add multi-connection tests using explicit barriers for the race matrix already listed above. Assert no deadlock, no duplicate reservation, correct ownership, correct task/plan/shipment association, and rollback of all partial effects.
6. Only after the isolated tests pass, review the migration for Test application. Do not modify live Test as a substitute for CI fixture development.

No SQL migration, extension, schema object, privilege, RLS policy, hosted database row, or business workflow was changed by this source check.
