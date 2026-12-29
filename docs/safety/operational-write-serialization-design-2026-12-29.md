# TruckSafe operational write serialization design — 29 December 2026

## Status and scope

Design artifact only. This document does not implement an RPC, alter a migration, change a hosted database, or authorize a Test/Production write. It is based on the current source audit recorded in `route-assessment-lock-order-audit-2026-12-28.md` and must be reconciled against fresh catalog read-backs before implementation.

The immediate objective is to replace raceable browser preflight + direct PostgREST writes for task and driver lifecycle operations with authenticated transactional write boundaries, while preserving the existing trip, daily-plan, shipment, load, delivery-evidence, authorization, audit, and idempotency rules.

## Corrected facts and important non-claims

- Current repository callers in `app/tasks/page.js` still perform task creation, edit/reassignment, and manual status/cancellation as direct table writes. Their separate preflight reads are not atomic with the subsequent write.
- Current repository callers in `app/drivers/page.js` still perform driver create/edit/status writes directly. The driver deactivation preflight reads reservations separately from the status update.
- The current Test catalog and repository migration history are not identical. In particular, the repository's historical task-assignment eligibility migration is not installed in the inspected Test schema. Do not infer live Test behavior from a repository migration filename.
- The Test task trigger `zz_tasks_reject_open_shipment_vehicle` locks the assigned vehicle after PostgreSQL has already locked the task row. Its current predicate is ownership-blind and may reject a legitimate task promotion when the open shipment belongs to that same task/active plan. This is a separate correctness defect from deadlock prevention.
- Fresh exact read-back of the live Test function bodies confirms that `record_daily_load_operation` skips the driver-row lock for fleet managers, then locks the daily plan `FOR UPDATE` and then the vehicle `FOR UPDATE`. `finish_trip` locks the driver, then vehicle, then daily plan. This creates a concrete possible wait-for cycle for a manager load operation racing with trip finish: load holds plan and waits for vehicle; finish holds vehicle and waits for plan. This is a source-level lock cycle; deterministic two-session PostgreSQL reproduction is still required before claiming an observed deadlock.
- Existing static lock-order assertions are not multi-session database race tests. A successful unit/build run is not evidence that the cross-table wait-for graph is deadlock-free.
- No full canonical order has yet been proven. The design below is a protocol to validate, not a claim that current writers already comply.

## Required invariants

1. Every mutation derives actor identity from `auth.uid()`; fleet and role membership are checked inside the transaction, not trusted from the browser.
2. Driver assignment requires a same-fleet driver and vehicle pair, active driver status, current licence eligibility, and a vehicle that is eligible and available under the authoritative database state.
3. A driver cannot be deactivated, made ineligible, or have licence eligibility invalidated while reserved work exists, unless a separately authorized transactional operation first releases/cancels that work with an immutable audit trail.
4. Task create/edit/reassign/status/cancel validates current trip, plan membership, shipment ownership, and vehicle/driver reservations atomically with the write.
5. Daily-plan membership and start/finish semantics remain authoritative. A task attached to a planned/active plan cannot use standalone trip start.
6. An open shipment may be exempted from a vehicle conflict only when its exact task or exact active plan ownership, fleet, driver, vehicle, and required stop mappings all match. Unrelated, ambiguous, incomplete, or cross-assigned shipments remain blockers.
7. Every successful state change and its append-only audit event commit in the same transaction. Replays are idempotent; stale revisions fail with a conflict and do not partially write.
8. No client can bypass the controlled write boundary through direct table INSERT/UPDATE/DELETE grants.

## Proposed canonical resource protocol

Do not select a lock order by intuition or patch only one RPC. First build a complete directed lock graph from live function definitions, triggers, FK effects, and all browser/API callers. Then choose one canonical order and refactor **every** writer that can touch the same resources.

Candidate resource classes to include in the graph (not an approved order): fleet-scoped driver, vehicle, daily plan, task, shipment, shipment stop, physical daily stop/mapping, trailer, and trip. For multiple rows in a class, acquire locks in stable UUID order; for ordered stop collections, use a documented stable key. Re-read and revalidate assignment snapshots after acquiring all required locks.

Every operation must declare:
- the exact resource classes and rows it may lock;
- the lock order, including trigger-induced locks;
- the preconditions rechecked after locks;
- the tables it writes;
- the audit/idempotency record written in the same transaction;
- the error code for stale or conflicting state.

A writer must never acquire a lower-ranked parent lock after taking a higher-ranked child lock. If a legacy trigger makes that impossible, replace or redesign the trigger as part of the same controlled protocol; do not add an advisory lock in a row trigger after the task row is already locked.

## Controlled RPC boundaries

### Task write boundary

Introduce one authenticated transactional RPC for task create/edit/reassign/status/cancel (or a small set with one shared internal lock/validation helper). The browser sends the intended change, expected task revision, and stable request UUID. It does not send trusted actor/role claims or authoritative eligibility facts.

The RPC must:
- resolve and authorize the fleet actor;
- acquire the proven canonical parent/resource locks;
- load and revalidate the current task and assignment snapshot;
- reject changes to tasks with active trips or incompatible daily-plan membership;
- validate driver/vehicle pair, driver status/licence, vehicle availability, and exact shipment ownership/mapping;
- enforce status transition rules and cancellation preconditions inside the same transaction;
- write the task and increment its revision exactly once;
- insert an immutable audit event and idempotency record transactionally;
- return the committed task and revision.

Do not revoke direct task write grants until every repository caller, API route, server action, background job, import path, and test fixture has been inventoried and migrated.

### Driver lifecycle boundary

Introduce authenticated transactional RPCs for driver creation/edit and status/licence lifecycle changes, using the same shared resource protocol as task writes and trip/plan writers.

Deactivation or licence-expiry changes must lock and revalidate all affected reservations before changing driver eligibility. If reserved work exists, fail closed with a clear conflict unless the request explicitly performs a separately authorized, fully audited release/cancellation workflow. A browser preflight is advisory UX only, never the enforcement boundary.

Do not install the old child-row trigger migration unchanged: its trigger timing and child-to-parent lock acquisition do not solve the verified global lock-order problem.

## Required migration and deployment sequence

1. Recover the exact currently installed Test definitions and migration provenance for every relevant trigger/function. Keep historical Test-only source artifacts outside `supabase/migrations`.
2. Inventory every writer and trigger for task, driver, plan, vehicle, shipment, shipment-stop, mapping, trailer, and trip resources.
3. Draw and review the full lock graph, including multi-row ordering and trigger-induced locks. Mark every edge with its source definition.
4. Design the canonical order and refactor all participating writers as one coherent set. Include a safe ownership-aware replacement for the open-shipment task trigger.
5. Build disposable PostgreSQL fixtures using the actual proposed migration SQL and actual RPC bodies. Avoid simplified stubs for the functions whose lock behavior is being claimed.
6. Add deterministic two- and three-session tests with barriers that prove the relevant lock has been acquired before releasing the competing transaction. Assert both no deadlock and correct final state.
7. Convert all application callers to the RPCs and verify authorization and error handling.
8. Only after source tests pass, request explicit authorization for a Test-only migration. Apply to Test only, then read back function definitions, trigger definitions, grants, RLS, and migration history.
9. Run Test-only integration races against the hosted Test database. Do not claim Production readiness from disposable fixtures alone.
10. Keep Production, main-branch merge, deployment, and paid infrastructure outside scope unless separately authorized.

## Minimum deterministic concurrency matrix

- Task edit/reassignment vs daily-plan start.
- Task attachment vs plan activation and start.
- Driver deactivation vs task assignment and shipment creation.
- Licence expiry/update vs reservation and trip start.
- Driver stop-skip vs plan start and finish.
- Daily load operation vs plan start and finish.
- Daily-plan start vs finish.
- Task-linked shipment creation vs trip finish.
- Shipment vehicle reassignment vs finish and stop-result write.
- Delivery proof/stop-result write vs finish.
- Plan attach/detach vs finish.
- Two plans attaching overlapping tasks in opposite caller order.
- Task cancellation vs shipment creation and trip start.
- Vehicle/trailer reassignment and compliance update vs trip start/finish.

For each race, assert: no deadlock; one valid winner or a documented serialization conflict; no duplicate trip/shipment/audit event; no lost update; no stale driver/vehicle/plan assignment; no missing or duplicate physical/customer stop; no bypass of delivery, weighing, or route-safety evidence.

## Evidence required before declaring completion

- All actual RPC bodies and relevant triggers are exercised by the PostgreSQL fixture, not approximated with lock-only stand-ins.
- Every concurrency test is deterministic and repeatable; both transaction orderings are exercised where relevant.
- Application callers no longer write protected tables directly.
- Database grants and RLS confirm that authenticated clients cannot bypass the RPC boundary.
- Security-definer functions use an empty search_path, explicit actor/role checks, and least-privilege grants.
- Audit and idempotency behavior is verified under success, replay, stale revision, authorization failure, and transaction rollback.
- Test hosted schema read-back matches the reviewed migration; no Production mutation is implied.

## Explicit non-actions

This design does not approve a route provider or certify Israeli road-restriction coverage. It does not enable route clearance, remove any safety guard, apply a Supabase migration, change business data, deploy an Edge Function, merge a PR, deploy Production, or provision paid infrastructure.

## Fresh live Test lock-cycle finding — 29 December 2026

A fresh read-only catalog query retrieved the exact current definitions of `record_daily_load_operation`, `finish_trip`, `activate_daily_work_plan`, `start_daily_work_plan_trip`, and `skip_daily_work_stop`.

### Confirmed lock sequence

- Manager path in `record_daily_load_operation`: read candidate driver assignment without locking the driver; lock `daily_work_plans` row `FOR UPDATE`; then lock `vehicles` row `FOR UPDATE`; later lock the physical stop.
- `finish_trip`: lock driver `FOR UPDATE`; then vehicle `FOR UPDATE`; then daily plan `FOR UPDATE` (if present); then task/shipment/stop evidence and trip.
- Therefore, when a manager load operation and trip finish target the same active plan and vehicle, the possible cycle is:
  - load operation holds plan and waits for vehicle;
  - finish operation holds vehicle and waits for plan.
- This is a proven inconsistent lock-order cycle in the current function source, not yet a reproduced runtime deadlock. The next required artifact is a deterministic two-session PostgreSQL test that runs the actual function bodies or a faithful database fixture with the actual lock paths and a controlled barrier. Do not report the race as fixed until that test passes after a coherent change.
- Driver stop-skip currently locks the plan before the stop (and only locks driver for non-manager callers); plan activation and daily-plan trip start use driver -> plan -> vehicle. These paths must be included in the same lock graph.
- The manager load path also writes plan load revision, load event and physical stop state; any correction must preserve optimistic revision, duplicate event rejection, gross/axle validation, evidence source/reference/time validation, and transactional stop completion.
- No Test or Production database objects or business rows were changed by this read-only inspection.

### Security grant read-back

The same read-only Test catalog query confirmed that the inspected `record_daily_load_operation`, `finish_trip`, `activate_daily_work_plan`, `start_daily_work_plan_trip`, and `skip_daily_work_stop` functions are owned by `postgres`, are `SECURITY DEFINER`, have an empty `search_path`, grant EXECUTE to `authenticated` and `service_role`, and deny EXECUTE to `anon`. This is a positive grant boundary but does not eliminate the need to inspect each function's internal actor/role checks and all trigger paths. No grants were changed.

### Candidate correction for the confirmed load/finish inversion (design only)

For `record_daily_load_operation`, the candidate sequence to validate is: read an unlocked assignment snapshot (driver and vehicle IDs only); lock the driver row `FOR UPDATE`; lock the vehicle row `FOR UPDATE`; lock the daily plan row `FOR UPDATE`; revalidate that the plan still has the snapshotted driver and vehicle and is active; then lock the physical stop and perform the existing revision, idempotency, weight and measurement checks/writes. The manager and driver paths must share the same parent-lock order; manager authorization must not bypass resource serialization.

This sequence matches the parent prefix of `finish_trip` (driver -> vehicle -> plan) and prevents the demonstrated plan -> vehicle / vehicle -> plan cycle if every other writer that touches those parents follows the same protocol. It is not yet an approved migration: first check every function and trigger that mutates driver, vehicle, plan, stop, shipment and trip resources, and add a two-session regression test that proves the corrected RPC bodies do not deadlock and preserve all business invariants.

The exact Test read-back also confirms:
- `activate_daily_work_plan`: driver -> plan -> vehicle.
- `start_daily_work_plan_trip`: driver -> plan -> vehicle.
- `skip_daily_work_stop`: driver lock for non-manager callers only, then plan -> physical stop.
- `detach_daily_work_stop_shipment_stop`: plan -> mapping -> physical stop -> shipment -> shipment stop.
- `attach_daily_work_stop_shipment_stops`: plan first, then mapping/physical-stop and shipment/stop resources in its loop. Its per-assignment resource sequence and multi-assignment caller order need a separate deterministic race audit.

### Additional parent/child inversion: daily-plan activation

The exact Test function and trigger read-back found a second writer with the same inversion. `activate_daily_work_plan` locks the plan row before it locks the vehicle. Its BEFORE UPDATE trigger `z_daily_work_plans_reject_other_work_active` also locks the vehicle while the plan row is already being updated. `finish_trip` locks the vehicle before the plan. Therefore activation vs finish can form the same plan -> vehicle / vehicle -> plan wait cycle, independently of the manager load path.

The corrected protocol must include activation, not only load recording: take an unlocked snapshot of plan driver/vehicle IDs, lock driver then vehicle, lock plan, revalidate snapshot and status, then perform activation. Because the trigger executes during the plan UPDATE, it will find the vehicle already held by the same transaction. Do not change this trigger in isolation; review other trigger paths and preserve the activation checks for open shipments, attached tasks, trips, driver licence, and vehicle eligibility.

The same Test read-back shows `start_daily_work_plan_trip` currently locks driver -> plan -> vehicle, so it also needs reordering to driver -> vehicle -> plan. `skip_daily_work_stop` takes driver only for non-manager callers, then plan -> physical stop; manager and driver paths must use a consistent parent lock sequence. These are source-level ordering findings. Only the load/finish pair is currently covered by the protocol fixture; separate actual-RPC tests are still required for activation, start, skip, attach and detach.

### Trigger inventory — exact current Test catalog

The inspected public tables have these non-internal trigger groups:
- `daily_work_plans`: completion guard and `z_daily_work_plans_reject_other_work_active`; the latter takes a vehicle `FOR UPDATE` during plan INSERT/UPDATE, after the target plan row is already locked by the statement.
- `shipments`: vehicle eligibility, active-daily-plan consistency, and other-workflow vehicle guard. The latter two take the assigned vehicle `FOR UPDATE` from shipment BEFORE triggers; a shipment row update is already in progress. Shipment writers therefore need parent vehicle locking before shipment row mutation.
- `tasks`: driver authorization, demo-vehicle guard, updated-at, and `zz_tasks_reject_open_shipment_vehicle`; the last trigger takes a vehicle `FOR UPDATE` from a task BEFORE trigger. Task writers must take parent vehicle locks before task row mutation. The ownership-blind shipment predicate remains a separate correctness issue.
- `trips`: compliance-document enforcement (locks vehicle and assigned trailers when starting an active trip), demo vehicle guard, trailer status synchronization, driver/vehicle deferred consistency checks, delivery-evidence completion guard, and open-shipment vehicle guard. Trip creation/update callers must hold parent vehicle and trailer locks before trip row mutation where those trigger paths apply.
- No non-internal triggers were returned for `daily_work_stops`, `daily_work_stop_shipment_stops`, or `shipment_stops` in this exact query.

This confirms why a complete protocol must include trigger-induced locks, not just explicit `FOR UPDATE` statements in RPC bodies. In particular, plan activation's plan-row-first trigger is a parent/child inversion against finish-trip's vehicle-first order. Shipment/task/trip BEFORE triggers also make direct child-first writes unsafe unless callers pre-lock parent resources or direct writes are removed.

The trigger inventory is scoped to the listed tables and the inspected Test project. It is not a complete repository-wide inventory of every function, Edge Function, scheduled job, import, or service-role writer.

### CI result for deterministic lock-cycle fixture — 29 December 2026

PR CI run #2148 (run ID `52579055518`) passed on code head `2a16d97bd9bedb96a551298235da25c986d4e49d`:
- deterministic PostgreSQL 16 inverted-order deadlock reproduction: PASS;
- canonical driver -> vehicle -> plan two-session commit check: PASS;
- complete unit/safety suite: PASS;
- production dependency audit: PASS;
- isolated ClamAV protocol tests: PASS;
- Next.js build: PASS.
- Live ClamAV integration: skipped because the private scanner worker host is not provisioned.

The initial CI attempt failed because the workflow's static secret-pattern guard treated the local fixture environment variable name `DATABASE_URL` as a credential. The fixture connection variable was renamed to `PGURL`; no secret or hosted database URL was introduced. The subsequent PR CI run passed.

This validates only the minimal lock-protocol fixture. It does not execute the production RPC bodies. The current Test function definitions still require coordinated parent-first refactoring and actual-RPC concurrency fixtures. No hosted Test or Production schema/data changes were made.

### Supabase Test security/performance advisor read-back — 29 December 2026

Read-only Supabase advisors were run against the confirmed Test project. Findings were triaged rather than blindly auto-fixed:

**Security**
- 44 public SECURITY DEFINER functions are executable by `authenticated`; the advisor flags this as WARN. The targeted catalog read found all 44 deny `anon` EXECUTE and all 44 contain an `auth.uid()` check and a `private.has_fleet_role(...)` check. This is not a blanket authorization proof: each function's role list, fleet scoping, object ownership and mutation semantics still need review. Do not revoke all authenticated EXECUTE grants; these are intended RPC entry points.
- Six RLS-enabled tables have no policies: three private internal tables (`create_request_idempotency`, `customer_write_idempotency`, `file_scan_jobs`) and three public-schema binding/staging tables (`enterprise_import_staging`, `shipment_customer_request_bindings`, `work_order_request_bindings`). Catalog read-back confirmed `anon` and `authenticated` have no SELECT/INSERT/UPDATE table privileges on these six tables. The three public tables are therefore not exposed through direct authenticated table access in the current Test grants; their intended RPC/service-role pathways still require review.
- Supabase Auth advisor reports leaked-password protection is not enabled. This is an account-level Auth configuration item; no setting was changed. Enabling it requires dashboard-level configuration/permissions and should be included in the final security readiness checklist.

**Performance**
- Advisor reported 50 foreign keys without covering indexes and 47 unused indexes. These are informational and workload-dependent. No index was added or removed: unused-index telemetry may reflect the Test environment's limited workload, while adding indexes without checking write cost and query plans could harm ingestion throughput.
- Prioritize FK coverage review for high-write/high-cardinality operational tables (daily plan tasks, shipments, trips, task assignments, delivery evidence, audit rows) and verify with EXPLAIN (ANALYZE, BUFFERS) on representative queries before proposing migrations.

**Boundary**
- All advisor and catalog calls were read-only. No Test or Production table, policy, grant, function, trigger, Auth setting, migration history or business row was modified.

### Exact daily-operation lock sequence correction — 29 December 2026

A second focused read of the complete current Test function bodies refined the earlier shorthand:
- Manager path in record_daily_load_operation currently snapshots only driver_id, skips the driver lock, locks the plan, then locks the vehicle, then the physical stop: plan -> vehicle -> stop.
- Driver path in the same RPC locks driver -> plan -> vehicle -> physical stop.
- activate_daily_work_plan snapshots driver_id, locks driver -> plan -> vehicle. Its plan UPDATE fires the vehicle-locking BEFORE trigger while the plan row is already held; because activation has not pre-locked the vehicle, this is still plan -> vehicle from the trigger's perspective.
- start_daily_work_plan_trip snapshots driver_id and vehicle_id, then locks driver -> plan -> vehicle. It needs vehicle before plan.
- skip_daily_work_stop snapshots driver_id; manager path locks plan -> physical stop, while driver path locks driver -> plan -> physical stop. It currently does not lock the vehicle, so the driver/vehicle/plan/stop prefix is not shared with finish_trip.

The candidate parent-first contract is therefore more precise:
1. Read an unlocked candidate snapshot containing both driver_id and vehicle_id from the plan.
2. Lock driver FOR UPDATE.
3. Lock vehicle FOR UPDATE.
4. Lock daily plan FOR UPDATE.
5. Revalidate both driver_id and vehicle_id against the snapshot, along with fleet, plan status and role/assignment checks.
6. Lock physical stops in deterministic (sequence_no, id) order.
7. Perform writes; any plan UPDATE trigger that locks vehicle now finds the parent vehicle already held by this transaction.

Manager and driver branches must both use the same parent prefix. The plan must never be locked before vehicle, including through BEFORE triggers. For skip, the additional vehicle lock is intentional coordination with finish-trip and plan lifecycle writers, not because skip mutates vehicle data.

This is still a proposed protocol, not an applied fix. It must be reconciled with plan creation/reassignment, vehicle reassignment, task/shipment/trip triggers, and all other callers before writing a migration. Existing load measurement, event idempotency, expected-revision CAS, stop state, weight and axle validations must remain unchanged.

### Current Test direct-table privilege and RLS correction — 29 December 2026

A fresh catalog read-back of authenticated table privileges and current RLS policies corrects earlier repository/source assumptions:
- tasks: authenticated SELECT privilege only; INSERT/UPDATE/DELETE table privileges are false. RLS has manager INSERT and manager UPDATE policies, but without table grants those policies do not make direct writes executable. Current Test direct PostgREST task writes are blocked at the SQL privilege layer. Task creation/edit/cancel should still be migrated to controlled RPCs, but do not describe the current Test as granting direct task writes.
- daily_work_plans, daily_work_stops, daily_work_plan_tasks, daily_work_stop_shipment_stops, shipments and shipment_stops: authenticated SELECT only; direct mutation privileges false. Their operational writes are expected to pass through RPCs.
- drivers: authenticated INSERT/UPDATE/DELETE grants exist, with RLS restricting mutations to owner/fleet_manager; select additionally supports dispatcher/safety_manager and the active assigned driver.
- vehicles: authenticated INSERT/UPDATE/DELETE grants exist, with RLS restricting mutations to owner/fleet_manager.
- trips: authenticated INSERT/UPDATE/DELETE table grants exist, but the only current RLS policy returned is SELECT. With RLS enabled and no mutation policies, direct authenticated trip mutations are blocked; start/finish should use the controlled RPCs.

Implication: the current direct-write privilege boundary is narrower than some older source notes implied. Driver and vehicle management remain direct authenticated mutation surfaces and must be included in parent-first serialization and server-side validation work. Do not revoke driver/vehicle grants or change policies until all UI callers have been moved to controlled RPCs and acceptance tests are ready. No grants, policies, functions or data were changed by this inspection.

### Driver and trailer trigger lock audit — 29 December 2026

Fresh Test catalog and function-definition read-back found:
- Driver BEFORE UPDATE guards for status deactivation and licence expiry scan trips, tasks, daily plans and shipments. They do not explicitly lock child rows; the driver row is already held by the UPDATE statement. To make the checks race-safe, every writer that creates/reassigns reserved work for a driver must acquire that driver parent lock before mutating child task/shipment/trip/plan rows. Otherwise a child-first writer can race the driver's reservation scan.
- The deferred driver consistency trigger checks only that an inactive driver has no active trip or active daily plan; the BEFORE guards additionally check planned trips, pending/assigned/in-progress tasks, planned/active plans, and reserved shipment statuses. Preserve both layers.
- Trailer trigger sync_vehicle_trailer_count runs AFTER trailer insert/delete/reassignment and updates the old/new vehicle row. This is a child-trailer -> parent-vehicle lock path. Any trip/vehicle writer that locks vehicle then trailer (including the trailer/vehicle protocol tracked separately in PR #94) can deadlock unless trailer mutation paths pre-lock affected vehicle parents in canonical order before changing trailer rows.
- Vehicle BEFORE triggers enforce driver status transitions and trusted registration evidence; a deferred vehicle consistency trigger calls private.assert_vehicle_trip_status. These checks must remain intact when moving vehicle edits behind controlled RPCs.
- This expands the serialization graph beyond daily plan rows: driver parent -> task/shipment/plan/trip child; vehicle parent -> trailer/trip/shipment/task child; and multi-parent reassignment must acquire all affected parent rows in a stable order before child writes.
- No triggers or functions were modified. No Test or Production schema changes were made.

### Shipment-stop attachment versus finish-trip lock inversion — 29 December 2026

Full current Test definitions expose a concrete multi-row inversion that the parent-prefix proposal alone does not solve:

- finish_trip, after locking driver -> vehicle -> plan -> primary task, locks all linked shipments ordered by shipment id, then shipment_stops ordered by shipment id/sequence, then (for a daily plan) additional plan tasks, shipments, shipment stops, delivery_proofs, delivery_notes, and finally physical daily_work_stops ordered by sequence_no,id. It later locks the trip row and performs status updates.
- attach_daily_work_stop_shipment_stops currently locks plan -> daily_work_stop -> shipment_stop -> shipment for each JSON assignment, then inserts mapping and event rows. This reverses finish_trip's shipment -> shipment_stop order and daily_work_stop-last ordering. It can deadlock with finish_trip even though the plan row serializes many paths, because the two transactions can already hold different subordinate rows.
- detach_daily_work_stop_shipment_stop currently locks plan -> assignment mapping -> daily_work_stop -> shipment -> shipment_stop. It reverses finish_trip's shipment/shipment_stop-before-daily-stop sequence and can deadlock with completion.
- Both attach and detach must be refactored as whole-batch operations, not one assignment at a time. Proposed order after the common driver -> vehicle -> plan prefix: snapshot all assignment identifiers; lock all referenced task rows (if needed) by UUID; lock all shipments by UUID; lock all shipment_stops by (shipment_id, sequence_no, id); lock delivery proof/note rows if touched; lock all daily_work_stops by (sequence_no,id); finally lock mapping rows by UUID. Revalidate all relationships/statuses and assignment uniqueness after locks, then write mapping/events. No loop may acquire a lower-ranked resource after a higher-ranked one.
- For detach, snapshot mapping -> shipment/stop/daily-stop IDs without FOR UPDATE, then acquire shipment -> shipment_stop -> daily_work_stop -> mapping in the same global order as finish_trip. Do not lock the mapping first.
- finish_trip currently holds plan and evidence rows before the trip row, which is an intentional documented order; preserve its validation and evidence checks. The actual lock graph should be tested with concurrent execution of these exact function bodies and the real triggers before changing production functions.

This is a concrete, reproducible candidate deadlock path from current Test definitions, not a proven occurrence in production. No function was changed and no migration was applied.

### Delivery evidence and shipment RPC audit — 29 December 2026

Additional Test function-body and ACL read-back:
- record_shipment_stop_result already uses the intended parent-first prefix for its assigned resources: snapshot assignment -> driver -> vehicle -> shipment -> shipment_stop -> shipment_stop_lines. It revalidates the driver/vehicle assignment after locking the shipment. Keep this ordering as the baseline for stop-result writes.
- complete_delivery_document (current 16-argument overload) locks shipment -> shipment_stop -> delivery-note settings, then inserts proof and note rows. Its lock prefix is compatible with finish_trip's shipment -> shipment_stop -> proof/note order; it does not lock driver/vehicle. The legacy 14-argument wrapper and legacy 10-argument create_shipment overloads are SECURITY DEFINER but EXECUTE is denied to authenticated and anon in Test; preserve those revocations.
- create_shipment (current idempotent overload) locks assigned driver before assigned vehicle before inserting shipment. The current create_shipment_for_customer overloads must be reviewed as composed transactions because one wrapper delegates into create_shipment and the task-linked overload subsequently locks task after shipment; the source comments explicitly describe this as customer/idempotency/driver/vehicle/shipment before task. Do not reorder that task lock without comparing finish_trip and customer shipment link operations.
- link_shipment_customer locks customer SHARE -> shipment UPDATE, consistent with customer-first shipment creation. reassign_shipment_vehicle is tracked separately in PR #99 and already locks driver, old/new vehicles in UUID order, then shipment.
- The current complete_delivery_document and record_shipment_stop_result ACL read-back confirms only the latest intended signatures are executable by authenticated; old overloads remain denied. All checked functions deny anon EXECUTE.
- Trigger-based compliance expiry synchronization is another indirect write path: when a compliance document becomes verified, its AFTER/trigger function updates vehicle, driver or trailer expiry columns. This path begins from the compliance-document row and then locks the target parent, so compliance review/update writers must be checked against parent-first trip and driver/vehicle updates. Do not change this trigger in isolation; design a parent-locking RPC that resolves and locks the affected entity before changing the document status, or prove the trigger cannot overlap with the relevant operational writers.
- The catalog inventory is a triage index, not a complete call graph: helper functions, trigger side effects, aliases and dynamic SQL can evade simple text matching. Each candidate still requires full-body and trigger review.

No live functions, grants, triggers or data were changed by this audit.

### Correction: daily shipment-stop attachment lock graph re-evaluation — 29 December 2026

A subsequent complete lock-prefix comparison corrects the preceding candidate-inversion note. The different subordinate lock order by itself does NOT establish a deadlock between the current attachment RPC and finish_trip:
- The 20261229240000 attachment migration first locks the plan's assigned driver, then its assigned vehicle, then the plan, and only then enters the physical-stop/shipment-stop loop.
- finish_trip snapshots the same trip assignment and locks driver -> vehicle -> daily plan before locking tasks, shipments, shipment_stops, delivery evidence and physical daily stops.
- The attachment RPC requires each shipment's assigned_driver_id and assigned_vehicle_id to equal the plan's locked driver and vehicle. Thus finish_trip and attachment share the same driver and vehicle parent locks, and also the same plan lock. They serialize before reaching the different child-row orders.
- record_shipment_stop_result also snapshots and locks the shipment's driver -> vehicle before shipment -> shipment_stop. For a shipment eligible for attachment, those are the same plan driver/vehicle, so the common parent locks serialize the conflicting write before the shipment child locks.
- detach_daily_work_stop_shipment_stop locks the same plan row as finish_trip before its assignment/stop/shipment child rows. It does not lock driver/vehicle, but it cannot hold the plan while finish_trip holds it; record_shipment_stop_result does not wait on the plan or physical daily stop, so the observed child order alone does not create a cycle with detach.

Accordingly, the 20261229240000 migration's driver -> vehicle -> plan prefix is the material deadlock-prevention boundary. The existing fixture verifies that prefix and reproduces the legacy attachment-vs-stop-result deadlock before checking the fixed common-parent prefix. It is still a representative disposable PostgreSQL fixture, not execution of the full production finish_trip body; keep the full-RPC caveat, but do not describe a proven attachment-vs-finish_trip deadlock.

The previous section titled "Shipment-stop attachment versus finish-trip lock inversion" should be read as superseded by this correction. No code or hosted database was changed during this re-evaluation.

### Stacked migration-version compatibility — 29 December 2026

The Test migration ledger shows version 20261229055052 (parent_first_daily_plan_reservations) is already applied. The stacked PR history also carried an identical copy under version 20261229180000, later renamed to 20261229055052 on the higher branch. Both copies were compared byte-for-byte before idempotency hardening. Without a safe repeat path, applying the later version after the earlier one could try to replace legacy fragments that no longer exist and fail.

Both versioned copies in the active PR branches now use stable hardened-state markers before attempting replacements. The driver/vehicle and licence checks are only inserted when their unique hardened marker is absent; this avoids treating a legacy guard substring inside the hardened guard as an unpatched function and duplicating the licence validation. The top-of-stack PR adds a disposable PostgreSQL fixture that applies the migration twice and asserts exactly two licence-expiry predicates per guard, preserved SECURITY DEFINER, and empty search_path.

The first fixture attempts exposed two test issues (the SQL helper dollar-quote delimiter and the expected count of two licence-expiry predicates per guard); both were corrected. The final run is pending/under verification; do not mark this item passed until CI confirms it. The hosted Test ledger was read only; no migrations were applied.

### Compliance-document revocation while a trip is active — 29 December 2026

A separate safety-lifecycle review of the current Test compliance document triggers found an unresolved policy gap:
- Authenticated owner/fleet_manager/safety_manager users have direct UPDATE privilege on fleet_compliance_documents under the fleet_documents_update_reviewers RLS policy.
- guard_fleet_compliance_document_immutable_metadata prevents changing document identity/file metadata, but it does not prevent changing verification_status from verified to rejected/expired or setting archived_at.
- audit_fleet_compliance_document records rejected/archived events. sync_verified_compliance_document_expiry only synchronizes parent expiry fields when a document transitions TO verified; it does not handle revocation/archive.
- enforce_trip_compliance_documents validates verified, unarchived documents when a trip becomes active, but there is no trigger on fleet_compliance_documents that checks for an active trip before a verified document is revoked or archived. An already-active trip therefore does not automatically stop when its underlying document is rejected/archived.

This is not a demonstrated deadlock; it is an operational compliance lifecycle gap. A safe implementation needs an explicit policy:
1. Fail closed: reject revocation/archive while an active trip uses the driver/vehicle/trailer, requiring trip closure first; or
2. Emergency revocation: atomically place the active trip into a defined safety-stop/cancel state, update vehicle/trailer state, and create an auditable safety event.

No new behavior was implemented because the second option needs a supported trip-stop lifecycle and the first may be too restrictive for emergency safety reviewers. Before implementation, confirm which policy TruckSafe should enforce. Current Test was read only; no compliance documents, triggers, grants, functions or data were modified.

### Trailer writer and trip-compliance trigger re-check — 29 December 2026

The private.save_trailer RPC in Test follows the required parent-first protocol:
- It snapshots old assigned_vehicle_id without locking the trailer.
- It locks the distinct old/new vehicle parent rows in UUID order.
- It then locks/revalidates the trailer row and performs insert/update.
- The AFTER trailer assignment trigger sync_vehicle_trailer_count updates the vehicle row only after the parent lock is already held by save_trailer. The in-use trailer restrictions remain enforced.

Trip activation's enforce_trip_compliance_documents trigger locks the vehicle first and assigned trailers in trailer-ID order before checking their compliance records. sync_trailer_trip_status then updates those same trailer rows in the AFTER trip trigger, after the trip-start path has already acquired the parent/child locks. This is consistent with the vehicle -> trailers order used by the trailer RPC and PR #94.

No new trailer lock inversion was found in these exact Test definitions. The separate active-trip compliance document revocation/archive policy gap above remains unresolved and is not addressed by this lock-order result.
