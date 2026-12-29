# Server-bound truck route clearance — implementation contract (2026-12-28)

## Current verified gap

The Test database's `public.start_trip_with_inspection` currently accepts seven arguments:
`(p_fleet_id, p_task_id, p_driver_id, p_vehicle_id, p_origin_address, p_destination_address, p_checklist)`.
It locks and validates the task, driver, vehicle, legal vehicle documents, registration evidence, active safety incidents, and inspection checklist, then creates the trip. It does not accept or validate a route-clearance identifier.

The current `POST /api/truck-route` validates a saved vehicle profile, actual trip/axle weights, HERE truck-route candidates, and the complete RLS-scoped fleet restriction catalogue. Its success response is explicitly scoped as `fleet_catalogue_only`, and returns route geometry/instructions without persisting a clearance. The task start UI calls the RPC directly and does not call the route API.

Therefore, a successful route calculation is not currently a prerequisite for opening a trip. Do not describe the current workflow as route-cleared.

## Required trust boundary

A browser-generated identifier, digest, boolean, or copied route summary is not proof of a successful assessment. The assessment record must be written only by a trusted server path after the provider response and restriction evaluation have succeeded. The authenticated browser may request an assessment and later present its opaque ID, but must never be able to create, modify, extend, or mark an assessment successful.

Preferred persistence boundary:
- Server-only route handler authenticates the user's bearer token with Supabase Auth and resolves the active fleet membership.
- The route handler loads authoritative task, assignment, cargo/weight, vehicle and stop-sequence data from the database; it does not trust client-supplied dimensions, load, customer stops, or fleet identifiers.
- It performs provider routing and restriction checks; any missing provider approval, incomplete coverage, stale source, unvalidated geometry, unsupported vehicle/trailer profile, ambiguous stop order, or provider error means no assessment is issued.
- The preferred privileged writer is a dedicated Supabase Edge Function in the Test project, not a Vercel browser-facing route with an added service-role variable. The existing Test project already has an Edge Function (`invite-driver`) that authenticates the caller's bearer token with Supabase Auth and reads `SUPABASE_SERVICE_ROLE_KEY` only inside the Edge Function runtime. Supabase documents that hosted Edge Functions receive this server-only key automatically. A new route-assessment function can follow this pattern: authenticate the user, resolve owner/fleet-manager membership and task assignment, obtain the route result through a trusted server-to-server call to the existing route evaluator, and write only through a narrowly scoped private RPC. Never accept a client-supplied “approved” result, digest, geometry, fleet ID, vehicle profile, or clearance status as authoritative.
- Keep the Edge Function's JWT verification enabled for the current legacy JWT setup and independently validate the user token in the handler. Use the admin client only after user authentication and explicit tenant/role checks; do not expose its key, return it, log it, or use it for general user-scoped reads.
- Before implementation, add a bounded, allowlisted server-to-server route-evaluator contract and ensure its response includes validated geometry/result digests and restriction-catalogue freshness evidence. The Edge Function must call the evaluator itself; it must not accept a route result posted by the browser. If the evaluator cannot be reached or any evidence is missing, no clearance is written.
- The route API currently uses HERE provider credentials and approval gates in the Vercel server runtime. Do not duplicate or expose HERE secrets in the client. No new Vercel service-role variable is required for the assessment writer; a separate HERE/provider secret or approval remains governed by the existing routing gates and the user's decision to defer paid/provider activation.
- The trip-start database function validates the opaque assessment ID and all bindings inside the same transaction that locks and creates the trip.

## Assessment record contract

The private assessment record should include:
- random UUID assessment ID; fleet ID; authenticated actor ID; exactly one subject shape (standalone task ID with null plan ID, or daily plan ID with null task ID); assigned vehicle ID and driver ID;
- canonical ordered stop IDs and sequence digest, including all delivery and pickup stops applicable to the task;
- canonical cargo/load snapshot and units; verified vehicle profile snapshot (dimensions, gross/axle limits, axle count, trailer combination and special equipment evidence version);
- origin/destination/waypoint coordinate digest and provider route/candidate digest;
- provider name, API/profile version and route response timestamp;
- restriction-catalogue digest, record count, verification/expiry boundary and last source refresh evidence;
- assessment status, created_at, expires_at, and consumed_by_trip_id / consumed_at.

Persist only the minimum route data needed for audit and replay prevention. Avoid storing provider API secrets or unnecessary personal location history. Assessment records are immutable except for one-time consumption metadata. A rejected or incomplete route must never produce a successful clearance row.

## Atomic trip-start requirements

Extend the trip-start workflow without weakening any existing checklist, membership, assignment, licence, document, incident, shipment, or lock-order gates.

Within the same transaction:
1. Lock task, driver, vehicle and other parent records in the established global lock order; re-read and validate all assignments and snapshots.
2. Lock the assessment row; require same fleet, actor authorization, task, driver, vehicle, ordered stop digest, cargo/load digest and vehicle-profile digest.
3. Require successful status, supported provider, current restriction coverage, not expired, not previously consumed, and assessment created after the latest relevant vehicle/task/stop/cargo/profile changes.
4. Mark the assessment consumed by the newly created trip in the same transaction. A rollback must roll back both trip and consumption.
5. Reject replay, cross-fleet IDs, changed assignment, changed stop order, changed load, changed vehicle/trailer profile, stale restriction data, expired assessment and missing assessment.
6. Preserve the existing failed-inspection behavior: save the failed inspection and safety incident, but create no trip and consume no clearance.

## Route coverage and multi-stop policy

A one-origin/one-destination route must not be treated as approval for a multi-stop task. Until the provider integration routes every authoritative stop in order and the restriction engine validates the full resulting geometry, multi-stop tasks must not receive a clearance and trip start must remain blocked for those tasks when the clearance gate is enabled.

Trailer combinations remain fail-closed until the complete legal combination profile is verified. A trailer count alone is insufficient.

## Security and operational gates

- No public/anon execution of private assessment-write or consume helpers.
- No authenticated direct INSERT/UPDATE/DELETE on the assessment table.
- SECURITY DEFINER functions use an empty search_path and fully qualified object names.
- Explicit fleet/actor authorization and tenant binding at every boundary.
- Server-only secrets must be read from server environment only; never use NEXT_PUBLIC variables.
- Idempotent request key for assessment creation; ambiguous network outcomes require server-side read-back, not blind duplicate creation.
- Rate limiting and bounded request/response sizes remain mandatory.
- Audit records must distinguish route calculated, route assessed, trip started, and assessment consumed.
- Feature rollout must be staged: schema and server tests first; then Preview-only integration; then manual acceptance; no Production changes without separate approval.

## Required tests before enabling the gate

1. Valid single-stop assessment can start exactly one matching trip.
2. Missing, failed, expired, consumed, cross-fleet or wrong-actor assessment is rejected.
3. Wrong task, vehicle, driver, load, dimensions, axle weight, trailer profile or stop-order digest is rejected.
4. Editing task assignment, stops, cargo or vehicle profile after assessment invalidates it.
5. Restriction catalogue freshness/verification failure prevents issuance and trip start.
6. Provider timeout, partial geometry, unsupported route shape or missing waypoints never yields a clearance.
7. Failed pre-trip checklist records the inspection/incident but does not consume the assessment or create a trip.
8. Two concurrent starts using one assessment yield exactly one trip; second request fails without duplicate side effects.
9. Concurrent vehicle/task/stop mutation and trip start follow the repository's established lock order without deadlocks or stale acceptance.
10. Service-role/private RPC bypass attempts, direct table writes, anonymous calls and cross-tenant identifiers are denied.

## Explicit non-goals for this stage

This contract does not claim route clearance is implemented, does not turn on the route provider, does not approve national restriction coverage, does not modify Production, and does not enable a paid service. The implementation must not be activated until the required server-only credential and all integration/concurrency tests are verified.

## Implemented client-independent binding primitive (non-authoritative)

The feature branch now includes `lib/route-clearance-binding.mjs` and `.github/tests/route-clearance-binding.test.mjs`. The helper creates deterministic SHA-256 digests for JSON binding snapshots and rejects mismatched fleet/task/driver/vehicle identifiers, changed ordered-stop/cargo/vehicle/provider/restriction digests, non-approved status, replay, future timestamps, stale checks and expired assessments. The test is included in `test:ci`.

This helper is deliberately **not** an authorization boundary and is not yet called by trip-start code. It cannot issue a clearance, authenticate a user, read authoritative database state, or atomically consume a record. The database must repeat all binding checks under locks and consume the assessment in the same transaction that creates the trip. Until that server-side path and the authoritative multi-stop route evaluator exist, trip start is not described as route-cleared and no assessment may be synthesized from browser data.

## Weight evidence is a separate safety binding

A cargo-weight estimate and an axle-weight value typed into a browser are not authoritative measurements. The future clearance writer must derive cargo totals from the task's linked shipment lines and ordered stops, derive tare/dimensions/legal limits from the reviewed vehicle registration profile, and bind a separate `weight_evidence_digest` to a fresh, attributable scale measurement (gross and axle values, measurement time, source/device/reference, verification state). Missing, stale, unverified or internally inconsistent weighing evidence must produce no clearance. The current route UI's client-supplied `currentWeightKg` and `weightPerAxleKg` fields cannot by themselves satisfy this requirement.

### Existing verified load-measurement source found in Test

The Test database already has a stronger source for measured load than the generic route form: `daily_work_plans` stores tare, registered gross/axle limits, current measured gross/heaviest axle, `load_revision`, measurement timestamp/source/reference; its constraints limit measurement source to `weighbridge_ticket` or `certified_onboard_scale`. The `record_daily_load_operation` RPC requires a referenced measurement no older than 24 hours (and no more than five minutes in the future), locks the active plan and vehicle, checks the vehicle's reviewed registration profile against tare/gross/axle limits, enforces expected gross weight and axle limits, checks the expected revision, appends a load event, then advances the plan revision atomically.

For tasks attached to a daily work plan, the route assessment should bind the plan ID, load revision, measured gross and heaviest axle, measurement timestamp/source/reference, and all linked ordered stops. The route assessment must become stale immediately after any subsequent load/unload operation (revision change). A standalone task without an authoritative current weighing record must not be approved using the browser's manually supplied gross/axle values. The 24-hour age check is the existing load-ledger acceptance window; route assessment itself must have a much shorter freshness window and expire independently.


## Daily-plan load revision binding primitive (2026-12-28)

The non-authoritative client-independent binding helper now additionally requires the exact plan_id and a non-negative safe-integer load_revision on both the assessment and current expected context. It rejects a different plan, a changed load revision, string-coerced revisions, negative revisions, and missing/invalid values. This makes the known daily-load mutation boundary explicit: every successful record_daily_load_operation advances the plan revision, so an assessment for the prior load state cannot match the current context.

The helper and tests remain defense-in-depth contract code only. They do not read the database, issue assessments, authorize trips, or replace the required row locks and atomic database consumption. The live trip-start functions still do not accept an assessment ID, so no route-clearance gate is enabled by this change.


## Second trip-start entry point discovered in Test (2026-12-28)

A second authoritative start path exists and must be included in the same eventual gate: `public.start_daily_work_plan_trip(p_fleet_id uuid, p_plan_id uuid, p_checklist jsonb)`. It creates a trip with `task_id = NULL` and `daily_work_plan_id = p_plan_id`, after validating the active plan, driver, vehicle, registration evidence, current scale record, gross/axle limits, assigned tasks and shipment-stop mappings. It currently accepts no route-assessment ID and does not require an evaluated route. Therefore, hardening only `start_trip_with_inspection` would leave daily distribution runs able to start without route clearance.

The daily-plan start function's established lock order is driver -> daily plan -> vehicle, with the vehicle/trailer compliance trigger then enforcing vehicle-before-trailer locks. Any assessment consumption added to this path must be designed around and tested against this actual order; do not copy a different task-start lock sequence into it. The plan's route snapshot must include the full ordered `daily_work_stops` list, all mapped shipment stops, the linked task/shipment set, and the current `load_revision`. A load/unload event advances that revision, invalidating the previous assessment. Because the resulting trip has no single task_id, the assessment's authoritative subject must be the daily plan rather than an arbitrary first task.


## Standalone-task binding clarification (2026-12-28)

A route assessment may be associated either with a daily work plan or with a standalone task. For a daily-plan task, both `plan_id` and the exact non-negative `load_revision` are mandatory and bind the assessment to the current ordered load state. For a standalone task, both fields must be explicitly null; a plan revision must never be fabricated or inferred. The standalone assessment still requires a separately attributable, fresh, verified weighing-evidence snapshot, and its `weight_evidence_digest` remains mandatory and immutable. The binding helper now enforces these two mutually exclusive shapes. This is a contract/test correction only: it does not issue assessments or authorize trip starts.


A daily-plan trip is created with `task_id = NULL` and `daily_work_plan_id = p_plan_id`. Its route assessment must therefore bind `plan_id` and the exact `load_revision`, and must carry an explicit `task_id = NULL`; it must not select an arbitrary task from a multi-task plan. A standalone trip must carry an exact UUID `task_id` and explicit `plan_id = NULL`. The validator and database RPC must reject missing or mixed subject fields rather than coercing them.
