# Active-trip binding for shipment writes — implementation design

Date: 2026-12-30

## Purpose

Turn the confirmed gap in PR #120 into a testable implementation contract before changing either shipment writer RPC. This is a design-only follow-up based on read-only inspection of the hosted Supabase Test function definitions, table columns, grants and relevant triggers.

## Current Test evidence

The following signatures were inspected in hosted Test:

- `record_shipment_stop_result(uuid,uuid,uuid,uuid,jsonb,text)`
- `complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)` (16 arguments; actual inspected identity arguments preserved in the database inventory)
- `finish_trip(uuid,uuid)`

Both current shipment writers are SECURITY DEFINER with `search_path = ''`; anon cannot execute them and authenticated can execute the current writer signatures. The 14-argument delivery-document wrapper is SECURITY DEFINER but is not executable by anon or authenticated in the inspected Test snapshot. Do not accidentally reopen that legacy wrapper.

The stop-result writer already snapshots shipment driver/vehicle, locks driver then vehicle then shipment, revalidates assignment, checks manager/active-assigned-driver authorization, performs exact actor/stop/payload idempotent replay, then locks stop and stop lines.

The delivery-document writer currently locks shipment first, checks manager or active assigned driver, performs exact same-actor/same-payload replay, then locks stop and writes proof/note. It does not lock or validate a matching active trip. Its dispatcher path is included in the existing manager allowlist; signature exceptions are restricted to owner/fleet_manager.

The current trip-finish path locks driver, vehicle, plan/task, linked shipments, stops, delivery proofs/notes and then the trip row before completion. It requires delivery evidence for supported delivery task/plan flows. A separate BEFORE UPDATE trigger repeats evidence checks for daily-plan trips.

Relevant schema paths confirmed in Test:

- `trips`: fleet_id, driver_id, vehicle_id, task_id (nullable), daily_work_plan_id (nullable), status.
- `shipments`: fleet_id, assigned_driver_id (nullable), assigned_vehicle_id (nullable), task_id (nullable), status.
- `daily_work_plan_tasks`: fleet_id, plan_id, task_id.
- `daily_work_stop_shipment_stops`: explicit mapping between physical daily-work stops and shipment stops.
- `delivery_proofs` and `delivery_notes`: both carry fleet_id, shipment_id and stop_id.

The inspected Test snapshot also has unique partial indexes for one active trip per driver, vehicle and task, plus one planned/active trip per daily work plan. These are useful concurrency backstops but do not prove shipment-to-trip association; the RPC must still validate exact task/plan membership and re-check the trip status under the agreed lock order. The driver/vehicle indexes are keyed by their UUID columns (fleet-scoped FKs and RPC filters still need to be retained).\n\nRelevant triggers can lock vehicles during shipment/task/trip writes. In particular, shipment update triggers validate vehicle eligibility, active daily-plan reservations and other active work. Any new RPC lock path must retain parent-first ordering and be verified against those trigger paths.

## Proposed authorization contract

### Driver field writes

A driver may create a new stop result or delivery proof only when all of these are true:

1. The authenticated user is an active fleet member and passes `private.is_active_assigned_fleet_driver(fleet_id, driver_id)`.
2. Shipment assignment has non-null driver and vehicle, and both match the active trip's driver and vehicle.
3. Exactly one relevant active trip exists for the same fleet, driver and vehicle. Reject ambiguity rather than selecting an arbitrary trip.
4. For a task trip, `trips.task_id = shipments.task_id`.
5. For a daily-plan trip, the shipment task is attached through `daily_work_plan_tasks`; the shipment stop being written is also explicitly attached to that plan through `daily_work_stop_shipment_stops` → `daily_work_stops`. This prevents a same-driver/same-vehicle trip from authorizing an unrelated shipment.
6. The trip remains active at the serialization point of the write.

A trip that is paused, cancelled, completed, planned or belongs to another fleet/driver/vehicle does not authorize a new driver write.

Do not infer task or plan membership from matching dates, addresses, driver or vehicle alone.

### Manager corrections and dispatch

Preserve a deliberate, auditable correction path rather than allowing a manager bypass to masquerade as driver field work:

- Owner/fleet_manager may create a correction outside a matching active trip only with a non-empty reason, an explicit correction source, and immutable actor/time audit data.
- Dispatcher may continue the existing workflow only when the shipment is bound to the exact active trip; dispatcher role alone must not bypass active-trip binding.
- A manager correction must not alter the driver trip's operational completion state or fabricate driver presence.
- Existing signature exception policy remains separate: only owner/fleet_manager can waive recipient signature with a documented reason. A correction reason does not itself waive signature.

Before runtime implementation, verify whether an existing append-only audit table can represent this event safely. If not, add a dedicated audit table/enum through a separate migration and RLS/privilege tests; do not overload a free-text field as the sole audit record.

### Idempotent replay

- Preserve exact same-actor, same-event-key, same-stop and exact-payload replay.
- A previously committed event may be replayed after trip closure, but only after current fleet membership/role and actor identity checks; replay must return the original result and must not create or mutate proof/stop data.
- A different actor, stop, payload, fleet or event key reuse remains rejected.
- A new write after trip closure remains rejected.
- Manager correction replay is scoped to the same manager actor and correction reason/source.

## Required lock order

Use the existing operational parent-first order and verify actual function/trigger dependencies before coding:

1. Snapshot candidate shipment assignment and task association without locking shipment.
2. Lock assigned driver (when non-null).
3. Lock assigned vehicle (when non-null).
4. Lock relevant daily plan (when applicable).
5. Lock relevant task row(s) in deterministic UUID order (when applicable).
6. Lock candidate shipment row and revalidate all snapshotted assignment/task values.
7. Lock target shipment stop.
8. Lock existing event/proof/note rows or unique-key rows in deterministic order.
9. Lock the matching trip row after shipment/stop/evidence parents, consistent with `finish_trip`'s final trip-row lock; revalidate active status and exact association before inserting a new event.
10. Lock delivery-note settings only after operational parents, then insert proof/note.

Do not add a trip-row lock before driver/vehicle/plan/task/shipment/stop locks: `finish_trip` follows the reverse parent-first sequence and must not be made to deadlock with a writer. The exact placement of event-key replay must be tested: exact replay after trip closure should not require a new active trip, while all new writes must.

The delivery-document writer's current shipment-first lock must be changed only together with a parent-first migration and concurrency tests. Do not patch it in isolation.

## Required disposable PostgreSQL tests before runtime PR

### Authorization matrix

- Active assigned driver + exact task trip: allow new stop result and proof.
- Active assigned driver + exact daily-plan trip + attached shipment stop: allow.
- Same driver/vehicle but unrelated task/plan: deny.
- Wrong driver, wrong vehicle, other fleet, unassigned shipment driver/vehicle: deny driver write.
- No active trip, multiple candidate active trips, planned/paused/cancelled/completed trip: deny new driver write.
- Owner/fleet_manager correction with reason and audit: allow under correction source.
- Owner/fleet_manager correction without reason/source: deny.
- Dispatcher with exact active trip: allow; dispatcher without matching trip: deny.
- Signature waiver by dispatcher or driver: deny.
- Preserve current signature exception for owner/fleet_manager only.

### Replay and race tests

- Exact stop-result replay after trip completion returns original response without a new write.
- Exact delivery-proof replay after trip completion returns original response without a new proof/note or note-number increment.
- Changed payload/actor/stop under the same event key is rejected.
- Two-session stop result vs finish: no deadlock; finish cannot pass evidence checks before the writer commits.
- Two-session proof vs finish: same.
- Two-session shipment reassignment vs stop result/proof: parent locks serialize and assignment is revalidated.
- Two-session daily-plan task/stop attachment change vs writer: no unrelated stop is authorized.
- Lock timeout/deadlock tests include vehicle eligibility and active-plan reservation triggers.
- Unique delivery proof/note constraints remain effective under concurrent exact/different event keys.

### Security and regression

- SECURITY DEFINER and empty search_path preserved on both current writer signatures.
- anon denied; authenticated grants unchanged only for intended signatures; legacy 14-argument wrapper remains non-executable to anon/authenticated.
- Fleet scoping, storage object path validation, file MIME/size/aggregate limits, GPS evidence semantics, signature policy and note-number serialization unchanged.
- Existing daily-plan finish evidence guard remains effective.

## Safety and rollout

This document is design-only. No hosted database writes, migrations, RPC/trigger/grant changes, Edge deployments, Auth settings, merges, Production deployments or paid services were changed. A runtime PR should be opened only after the isolated PostgreSQL fixture covers the authorization matrix and two-session races above.

## Query/index validation from the same Test snapshot

Read-only index inspection was performed for the mapping and evidence tables before proposing any new index:

- `daily_work_stop_shipment_stops`: unique `(fleet_id, shipment_stop_id)`, plus `(fleet_id, shipment_id)` and `(fleet_id, daily_work_stop_id)`.
- `daily_work_stop_shipment_events`: `(fleet_id, shipment_id, created_at DESC)` and `(fleet_id, daily_work_stop_id, created_at DESC)`.
- `shipment_stops`: unique `(fleet_id, shipment_id, id)` and `(fleet_id, shipment_id, status, sequence_no)`.
- `delivery_proofs`: `(fleet_id, shipment_id, stop_id)`, unique stop key, and event-key uniqueness.
- `delivery_notes`: `(fleet_id, shipment_id, stop_id)`, unique stop key, and fleet note-number uniqueness.

These indexes provide existing lookup paths for shipment, stop and evidence access. Do not add a duplicate index solely because an FK audit reports a missing leading-column match: the mapping's unique `(fleet_id, shipment_stop_id)` and shipment-scoped index must be evaluated against the actual query predicate and plan. Test data is currently too small to make a credible production selectivity or write-amplification decision. Before adding an index, capture `EXPLAIN (ANALYZE, BUFFERS)` using a representative disposable dataset for both the exact daily-plan mapping lookup and the reverse shipment-stop lookup, then check index size and write cost.

This is a query-path inventory only; no index or hosted schema change is proposed by this document.

## CI evidence and remaining proof boundary (2026-12-30)

The active-driver authorization PR's corrected branch workflow completed successfully as run **#2243** (commit `5fb6ae67128ccfeb6f7e8e446bc4aae968b8ed55`). All seven executable jobs passed:

- `trip-daily-plan-binding-guard`
- `daily-plan-shipment-stop-attachment-lock-order`
- `operational-lock-concurrency-tests`
- `daily-plan-parent-lock-order`
- `daily-plan-migration-application`
- `customer-shipment-link-lock-order`
- `unit-and-safety-tests`

The private ClamAV integration remained skipped because its private worker is not provisioned.

Important boundary: these passing concurrency tests establish the tested lock-order protocol and migration fixtures. The generic operational concurrency script uses disposable stand-in tables and explicit row locks; it is not a two-session invocation of the real `record_shipment_stop_result`, `complete_delivery_document`, or `finish_trip` RPCs with production-equivalent triggers. Therefore it does **not** close the active-trip shipment-write gap described here. Do not treat run #2243 as proof that the proposed delivery-document lock-order change is safe.

The hosted Supabase Test migration inventory was re-read on 2026-12-30. Its latest recorded migration is `20261229055129_parent_first_shipment_vehicle_reassignment`. The later repository migrations `20261229230000_daily_plan_parent_lock_order.sql`, `20261229240000_parent_first_shipment_stop_attachment.sql`, `20261230150000_validate_trip_daily_plan_assignment.sql`, and `20261230170000_enforce_active_driver_role_on_daily_run_actions.sql` are not recorded as applied in hosted Test. This is a deliberate separation between branch/CI validation and hosted Test state; no database change is authorized or implied.

## Required implementation gate

Before implementing this guard, add a disposable PostgreSQL integration fixture that installs the real relevant schema, triggers, helper functions and RPC definitions from the migration chain. Its two-session tests must invoke the actual functions (not a hand-written lock approximation) for:

1. proof/stop-result write racing with `finish_trip`;
2. delivery-document write racing with `finish_trip`;
3. shipment driver/vehicle reassignment racing with both write paths;
4. daily-plan task and physical stop attachment racing with both write paths;
5. retries with the same event key and exact payload after trip closure, versus a new event after closure.

The fixture must assert the final persisted state and expected SQLSTATE/authorization result in each interleaving. It must also include the role matrix and the task-based versus daily-plan-based exact association checks from this design. Only after those tests pass should a runtime migration be authored. The migration must preserve the existing public RPC signatures and grants unless an explicit compatibility change is separately reviewed, use an exact-once source patch guard or a fully reviewed replacement definition, and include a rollback/recovery note. No hosted Test or Production application is part of this gate.

## Additional scope check on the passing attachment-lock fixture

Inspection of `scripts/test-daily-plan-shipment-stop-attachment-lock-order.sh` confirms that it installs the real parent-first attachment migration into a disposable PostgreSQL fixture, but the fixture deliberately stubs `private.has_fleet_role(uuid,text[])` to return `true`. Its assertions are therefore lock-order/migration-shape checks, not a role-authorization test. This is acceptable for that narrowly scoped test, but it must not be counted as evidence that dispatcher, owner, fleet-manager, driver, or cross-fleet authorization is correct.

Likewise, the current `operational-lock-concurrency-tests` suite creates stand-in tables and exercises explicit row-lock sequences; it does not invoke the real shipment RPCs or their production triggers. The active-trip implementation gate remains unchanged: real function-level role tests plus two-session tests against the actual relevant migration chain are required before a runtime patch can be considered safe.

## Additional scope check on the active-driver role migration fixture

The active-driver migration fixture in PR #123 (`scripts/test-active-driver-role-guard-migration.sh`) applies the real source-patching migration, but its four `public.*` RPC definitions are deliberately minimal test functions containing only the authorization anchors. The fixture verifies that the migration patches those anchors and preserves `SECURITY DEFINER`, empty `search_path` and intended grants. It also defines a fixture-local stand-in for `private.is_active_assigned_fleet_driver` and exercises that stand-in against active-driver, safety-manager, inactive, non-member and cross-fleet cases, while the minimal RPC stubs preserve owner/dispatcher manager paths. A separate live Test read confirms the deployed helper currently has the same predicate (driver row joined to same-fleet membership with role `driver`, matching `auth.uid()` and active driver status), is `SECURITY DEFINER` with empty `search_path`, allows `authenticated` EXECUTE and denies `anon`; however, the fixture does not execute that deployed function object. It does **not** install or execute the actual deployed helper definition or the full production bodies of `start_daily_work_plan_trip`, `skip_daily_work_stop`, `start_trip_with_inspection` or `finish_trip`; it therefore does not prove their complete business logic, trigger interactions, or lock behavior. Treat it as a focused migration/source-anchor and helper role-matrix test, not as a full RPC integration test.

The same PR #123 commit was re-run as workflow **#2244** after #2243. All seven executable jobs again completed successfully; `clamav-live-integration` remained skipped because the private worker is not provisioned. This repeat run does not expand the test scope described above.
## Live Test grant recheck (2026-12-30)

A read-only `has_function_privilege` and `proacl` recheck confirms the current exact signatures:

- `record_shipment_stop_result(uuid,uuid,uuid,uuid,jsonb,text)`: `authenticated` and `service_role` can execute; `anon` cannot.
- `complete_delivery_document` 16-argument GPS-aware signature: `authenticated` and `service_role` can execute; `anon` cannot.
- `complete_delivery_document` legacy 14-argument wrapper: `service_role` only; both `authenticated` and `anon` are denied.

Keep this exact grant boundary during implementation. In particular, do not grant authenticated access to the legacy 14-argument wrapper while replacing the GPS-aware function or changing lock order.
## Live Test trigger dependency recheck (2026-12-30)

A read-only catalog recheck of triggers on the operational tables confirms the integration fixture must include more than the three RPC bodies:

- `trips_require_route_shipment_delivery_evidence` invokes `private.require_route_shipments_delivered_before_trip_completion()` before completing a daily-plan trip. The trigger locks mapped shipments, shipment stops, delivery proofs and delivery notes, then validates delivery evidence and physical-stop attachment.
- `z_trips_reject_open_shipment_vehicle` invokes `private.reject_trip_vehicle_if_open_shipment()`, which locks the vehicle and rejects conflicting open-shipment assignments.
- Shipment triggers `validate_shipment_vehicle_eligibility`, `z_shipments_reject_active_daily_plan` and `zz_shipments_reject_other_workflow_vehicle` invoke helpers that validate vehicle eligibility, daily-plan reservations and conflicting work; the reservation helpers also lock the vehicle.
- `z_daily_work_plans_reject_other_work_active` locks the vehicle during activation and checks open shipments, tasks and trips. `daily_work_plan_completion_requires_resolved_stops` rejects plan completion while physical stops remain pending.
- Driver status/licence guards (`prevent_driver_deactivation_with_reserved_work`, `prevent_driver_licence_expiry_with_reserved_work`) reject invalidating a driver while reserved work remains. Deferred driver/trip and vehicle/trip consistency triggers also validate final state.
- `delivery_proofs_immutable` and `delivery_notes_immutable` reject update/delete of issued records; correction workflows must append rather than mutate those records.

These live Test trigger definitions reinforce the required test scope: install the real relevant trigger functions and exercise trigger-fired writes in both sessions. A fixture that creates only the tables or directly simulates row locks is insufficient. The trigger inventory is evidence for test design, not authorization to change hosted Test.