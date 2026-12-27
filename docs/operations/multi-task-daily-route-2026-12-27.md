# Multi-task daily route — product and engineering contract

Status: implementation work in progress. This document is not a claim that the workflow is shipped.

## Product outcome

A driver should execute one assigned daily route containing multiple independent tasks and customer deliveries. Dispatch assigns the driver and vehicle once. The driver sees one ordered stop list, completes each stop with the evidence required for that task, and closes the route once. The system retains a separate task, shipment, delivery proof, delivery note, and audit trail for each customer.

The experience must reduce taps and duplicate data without weakening compliance, safety, or auditability.

## Target workflow

1. Dispatcher creates or opens one daily route and assigns one eligible driver and one verified vehicle.
2. Dispatcher adds multiple eligible delivery tasks using one clear “Add task” action. Each selected task must already have explicit customer shipment records; task-to-shipment association is never inferred from driver, vehicle, date, or address.
3. The route builder expands each selected task into its pending delivery stops. Stops are ordered and can be reordered before dispatch. Duplicate physical addresses may be grouped visually, but customer/shipment records remain distinct.
4. Every stop shows the customer, task reference, delivery reference, address, cargo summary, and any special instructions. Weight values are never inferred from pallet/carton counts. Any legally required load measurements remain explicit and verified.
5. Before dispatch, the server validates that every open shipment and every pending delivery stop assigned to the driver/vehicle is attached to this route, all task types are supported, driver and vehicle assignments match, and vehicle/driver compliance checks pass.
6. Driver starts one GPS trip after the existing pre-trip safety checklist. Driver processes stops in sequence; each delivery requires its own proof, signature/photo as applicable, and delivery note/certificate.
7. Route completion is atomic and fail-closed: every task and shipment on the route must satisfy its task-specific completion requirements. A missing proof, delivery note, unresolved stop, mismatched assignment, or unsupported task type keeps the route open and explains exactly what remains.
8. On completion, all route tasks are marked complete together, the route and GPS trip close once, and the vehicle is released only when no other active trip exists. Exceptions remain available for dispatch to re-plan without deleting history.

## Data and safety invariants

- One daily route has exactly one driver and one vehicle.
- A task may belong to only one active daily route at a time.
- Task-to-shipment links remain explicit and tenant-scoped.
- A route cannot absorb a shipment or task assigned to a different driver/vehicle.
- A task with multiple shipments is complete only when every required shipment stop is complete and independently documented.
- No implicit weight calculation from units such as pallets, cartons, pieces, or packages.
- Route/stop/task state changes are transactional, idempotent where retried, and audited.
- Adding or reordering stops is allowed only while the route is still planned. Once execution starts, route structure is frozen; emergency changes require an explicit audited dispatch workflow.
- Existing single-task trips and general-transport trips remain backward compatible.
- Unsupported task categories remain blocked until their own completion evidence contract exists.
- No Production schema, data, deployment, or main-branch change is part of this work.

## Acceptance tests

- One driver/vehicle can have 2+ eligible delivery tasks in one route without creating separate trips.
- A task with multiple customers and multiple shipment stops expands into all required stops.
- The same shipment stop cannot be attached twice or to two routes.
- A task assigned to another driver/vehicle cannot be added.
- A task with an unlinked open shipment or pending delivery stop blocks route activation.
- A route with one missing proof or delivery note cannot be completed.
- A route with any unresolved physical load/unload stop, or a skipped stop without an audited reason, cannot be completed.
- A route with all customer deliveries documented completes all linked tasks and the route exactly once.
- Retrying create/add/complete operations does not duplicate stops, shipments, proofs, notes, trips, or completion events.
- Existing single-task trip behavior and general-transport completion remain unchanged.
- Tenant isolation, role checks, row locks, grants, and audit history are verified.
- iPhone-sized driver UI requires minimal taps, shows one next action at a time, and retains progress after refresh/relogin.

## Implementation sequence

1. Add a safe, additive database contract for attaching eligible task shipment stops to a planned daily route.
2. Update route activation and trip start guards so only tasks explicitly represented by that route are allowed.
3. Extend atomic trip completion to validate every task/shipment in the route and complete all linked tasks together.
4. Simplify dispatch UI to add multiple tasks to one route without duplicate manual entry.
5. Present a driver-first stop workflow with independent customer evidence and one route completion action.
6. Add contract, migration, concurrency/idempotency, security, and mobile acceptance tests.
7. Validate locally and on Supabase Test/Preview only; Production remains untouched until separately approved.


## Verified current-code findings (2026-12-27)

The existing implementation already has the right route foundation:

- `daily_work_plans` and `daily_work_stops` represent one physical driver/vehicle run with ordered stops and a single GPS trip.
- `daily_work_stop_shipment_stops` explicitly links customer shipment stops to physical route stops, supports multiple customer shipments at a stop, and prevents attaching the same shipment stop twice.
- The daily-work UI already supports attaching shipment stops to a planned route and retains separate shipment records.

The missing relationship is task-to-route membership. The current shipment association (`shipments.task_id`) does not by itself mean that a task belongs to a daily route.

Three lifecycle guards must be addressed together; changing only the UI or only the completion function would leave the workflow inconsistent:

1. `private.reject_daily_plan_if_other_work_active` currently rejects activation when the route's vehicle has any assigned/in-progress task, including tasks intended for that route.
2. `start_daily_work_plan_trip` currently rejects assigned/in-progress tasks for the route's driver or vehicle and creates a trip with `task_id = NULL`.
3. `finish_trip` currently validates and completes a single `trip.task_id`; for a daily-plan trip it closes the plan but does not complete the tasks represented by its shipment stops.

The next database increment must introduce an explicit, fleet-scoped route-task association with uniqueness/locking rules, then update all three lifecycle paths in the same migration. The association must be validated against the task's explicit shipment links and the route's shipment-stop assignments. Route completion must lock and validate every associated task, shipment, stop, proof, and delivery note before changing any task or route status.

Do not ship a partial version that adds a task selector but leaves the activation/start guards blocking those tasks, or that closes a route while its tasks remain open. Do not loosen existing single-task trip validation as a workaround.

## Implementation safety gate

- Migration must be additive and preserve existing route, shipment, and trip rows.
- All new reads/writes must remain fleet-scoped and protected by explicit role checks, RLS/grants, and security-definer search paths.
- Route/task association must be editable only while the route is planned; once active, route membership is frozen.
- Completion must be one database transaction and safe under concurrent retries.
- Before any hosted migration, verify the target project is the Test project `yxxrgblpqzhnnyojbwcr`; never target Production `jqebxlhhffwiebijiugx`.
- Preview acceptance must cover the existing single-task path as a regression test as well as the new multi-task route path.


## Implementation update (2026-12-27)

The first implementation increment is now committed on the feature branch:

- Added the fleet-scoped `daily_work_plan_tasks` relation and dispatcher-only RPC for attaching eligible delivery tasks to a planned route.
- The route activation and GPS-trip start guards now distinguish tasks explicitly attached to the route from unrelated assigned work.
- Route trip completion validates each attached task, every linked shipment and delivery stop, route-stop mapping, delivery proof and delivery note before completing the route tasks in the same transaction.
- Route completion also locks physical daily stops and refuses to close while any stop lacks a completed load-ledger measurement or an audited skip reason.
- Task, shipment, stop, proof and note rows are locked before the trip row to preserve the delivery lifecycle lock order.
- The daily-work manager UI now lists attached tasks and offers eligible tasks only after all of their delivery stops have been attached to physical route stops.

### Remaining before Preview acceptance

- The route builder still relies on the existing physical-stop and verified-weight workflow. It does not yet auto-generate/group physical stops from task addresses; no shipment unit or pallet count is converted into kilograms.
- The active-trip card in the driver/task screen now lists each attached task and its status, then links directly to each task's own customer shipment record. The screen queries shipment details only for tasks on active routes (not the fleet-wide shipment list). Shipment cards have stable in-page anchors, so the driver can open the correct customer record and use the existing quantity/result, signature/photo proof, and delivery-note workflow without searching through the shipment list. The full driver-first ordered-stop workflow, one-next-stop focus, safe pre-dispatch editing/removal, and automatic physical-stop generation/grouping remain incomplete.
- The new migration has not been executed against any Supabase project. Test migration-history reconciliation is still a prerequisite; the Test database currently does not contain `daily_work_plan_tasks` and its route lifecycle functions are still the pre-change definitions.
- A new multi-task route contract test is included in the cargo CI suite. Latest verified CI on commit `5102d885b0eb70525d451de4ce8650f76aff748e` passed the complete test suite and Next.js build (run [52099696362](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/52099696362)).
- Hosted SQL replay, real RLS/tenant-isolation and concurrency/idempotency tests, and iPhone Preview acceptance remain pending. No Supabase migration, merge, or Production deployment has been performed.
