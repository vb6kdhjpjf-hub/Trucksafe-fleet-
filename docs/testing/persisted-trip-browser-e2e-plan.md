# Persisted trip lifecycle browser E2E — isolated implementation plan

Status: draft engineering plan. This document does not authorize a hosted database change, merge, deployment, or routing approval.

## Objective

Replace the successful-trip browser simulation in `.github/tests/live-supabase-auth.integration.mjs` with a separate Chromium test that performs real writes and reads against a disposable local Supabase stack.

The existing hosted-Test browser test must remain non-mutating. Do not remove its RPC interception or redirect it to a hosted project.

## Isolation boundary

1. Start Supabase only through the pinned local CLI in a fresh GitHub Actions runner.
2. Assert there is no `.supabase/project-ref` link before startup.
3. Restore the schema-only baseline into the local Postgres instance and replay the complete tracked migration chain locally, including the candidate task-based vehicle status guard.
4. Obtain local API URL and keys from `supabase status --output env`. Validate that the API host is loopback (`127.0.0.1` or `localhost`) and refuse any non-loopback URL.
5. Do not read or inject `SUPABASE_TEST_*`, Production, Vercel, or other hosted secrets into this job. The local test receives only locally generated keys.
6. Build the Next.js app with the local Supabase URL and local anon key; start it on loopback. Playwright must use a real signed local Auth session.
7. Stop the local Supabase stack in an unconditional cleanup step, including when a preceding step fails.

## Current implementation inventory

The existing UI is in `app/tasks/page.js` (route `/tasks`). It already uses the real Supabase client for `start_trip_with_inspection` and `finish_trip`; after each RPC it calls `loadWorkspace`, which reads tasks, drivers, vehicles, trips, and inspections again. This means the persisted browser test can exercise the existing UI without adding a test-only API or changing application behavior.

The current hosted-Test Chromium scenario is explicitly simulated in `.github/tests/live-supabase-auth.integration.mjs`: it fulfills both lifecycle RPC requests and patches task, vehicle, trip, and inspection reads. Keep that scenario as a non-mutating UI contract test. The new local scenario should not install any route handlers for these endpoints.

The candidate migration `supabase/migrations/20261201130000_allow_assigned_task_driver_vehicle_status_transition.sql` is required for the task-assigned driver's vehicle status transition. The current local migration replay workflow verifies 69 tracked migrations against the pinned schema-only baseline (SHA-256 `cf7d094dea68849d827478cd583824651f50f57b8a5e1fee0e8cf46b6bece838`). The new branch is configured to run that same local-only replay before any browser harness is added.

## Fixture design

Create exactly one run-scoped synthetic owner and one run-scoped synthetic driver through local Auth Admin. Use random UUIDs and a unique run marker in the fleet name, task title, and vehicle registration. Never use real names, emails, registration numbers, or customer data.

Create through local database/API:
- one fleet with its normal owner membership trigger;
- one active driver record linked to the signed driver identity and a driver fleet membership;
- one available synthetic vehicle;
- a synthetic registration document in the local private Storage bucket, then verify it through the existing trusted vehicle-registration review RPC;
- one assigned task linked to that driver and vehicle.

Use the existing fixture requirements from the current Auth integration as a reference, but do not copy its hosted-Test cleanup routine or its legacy retained-fixture exception into this local-only runner.

## Application behavior confirmed by source inspection

- The UI route is `app/tasks/page.js`; the page calls `supabase.rpc("start_trip_with_inspection", ...)` and `supabase.rpc("finish_trip", ...)` directly.
- After either operation, the page calls `loadWorkspace`, which re-reads `tasks`, `drivers`, `vehicles`, `trips`, and `inspections` from Supabase. The persisted test must assert those actual requests and the database rows, not synthesize their responses.
- The driver task card opens the checklist; the submit control is named `אישור בדיקה ופתיחת נסיעה`; the active trip action is `סיום נסיעה`. The current success message strings are `בדיקת הרכב נשמרה והנסיעה נפתחה בהצלחה.` and `הנסיעה והמשימה הסתיימו וסטטוס הרכב עודכן.`.
- Existing Test fixture setup confirms the minimum data dependencies: a confirmed Auth user, fleet membership, active driver with a future licence expiry, available vehicle, uploaded registration document, trusted `review_vehicle_registration` approval, and assigned task. These requirements must be reproduced only in the local disposable stack.

## Browser lifecycle assertions

Use Chromium against the locally hosted Next.js app and the driver's real local Auth session. Navigate to `/tasks`.

1. Open the exact run-marked task and show the seven-item pre-trip checklist.
2. Verify the start button remains disabled until all seven checks are explicitly marked `ok`.
3. Submit the checklist. Do not intercept `start_trip_with_inspection`, `finish_trip`, or the subsequent PostgREST reads.
4. Require a successful RPC response and query the local database with the local service-role client:
   - exactly one trip exists for the fixture task;
   - trip is active and has the expected fleet, task, driver and vehicle IDs;
   - exactly one passed pre-trip inspection is linked to that trip;
   - task is in progress;
   - vehicle is on trip.
5. Reload the browser page. Confirm the active trip is loaded from PostgREST and its finish action is visible. This proves the state survived a fresh page load rather than remaining only in client memory.
6. Finish the trip through the normal UI. Do not call the RPC directly from the test in place of the browser action.
7. Query the local database again:
   - the same trip is completed and has a non-null end timestamp;
   - the task is completed;
   - the vehicle is available;
   - the pre-trip inspection remains linked to the same trip and passed.
8. Reload once more and verify the completed state remains persisted and no active-trip card is shown.
9. Assert each lifecycle RPC was called exactly once and no browser network handler fulfilled or modified lifecycle requests.

## Failure and safety cases

The local browser suite should also verify that a checklist with a documented defect does not create a trip, leaves task and vehicle states unchanged, and records the failed inspection/incident according to the current RPC contract. Keep this scenario isolated from the successful lifecycle fixture.

All fixture writes occur only on the disposable local stack. If any setup, browser, assertion, or cleanup step fails, the runner must fail; the local stack is discarded by the workflow cleanup. Do not add a broad deletion path against a hosted project.

## Workflow integration

Add a separate workflow/job rather than changing the existing hosted-Test Auth job:
- run only on the candidate test branch and manual dispatch;
- use the pinned Supabase CLI version already used by local migration replay;
- restore the verified schema-only baseline and replay all tracked migrations locally;
- install the locked application dependencies and the pinned Playwright/Chromium runtime;
- build and run the app with local Supabase values only;
- run the local persisted lifecycle browser script;
- always stop the disposable local stack.

The existing CI workflow may continue to run its hosted-Test Auth checks, but its successful-trip UI simulation must remain clearly labelled as mocked until this local browser proof passes.

## Acceptance gate

This gap is closed only when a successful CI run proves all of the following in one run: local migration replay, real signed local Auth, real browser start RPC, persisted trip/inspection/task/vehicle state, browser reload, real browser finish RPC, persisted final state, and unconditional local-stack shutdown.

A green existing hosted-Test Auth run or a rollback-only SQL test is not a substitute for this evidence.

## Explicit exclusions

- No hosted Test or Production DB/Auth/Storage calls.
- No `supabase db push`, hosted migration, merge, preview deployment, or production deployment.
- No routing-provider activation or claim that restrictions are complete or routes are certified safe.
- No relaxation of existing authorization, RLS, vehicle-compliance, checklist, or trip-state constraints.


## Detailed fixture requirements confirmed by source inspection

The existing hosted-Test fixture code provides a concrete dependency map, but its clients, project URL, cleanup behavior, and secrets must not be reused by the local suite:

1. Create two synthetic Auth users in the local Auth service: a fleet owner and an assigned driver. Mark both with a new local-only fixture metadata marker and use random run-scoped emails/passwords. Sign in both through the local anon key and verify each access token with Auth `getUser`.
2. Create a uniquely named fleet with the local service-role client. Confirm the existing owner-membership trigger creates the owner's `fleet_members` row with role `owner`.
3. Insert the driver's `fleet_members` row with role `driver`, then an active `drivers` row tied to the driver's Auth user, with a future licence expiry.
4. Insert one available vehicle. Upload a synthetic PDF to the local private `vehicle-registrations` bucket at `<fleet UUID>/<vehicle UUID>/<run-scoped filename>.pdf`.
5. Set the synthetic vehicle's `test_due_at`, `insurance_due_at`, and `registration_due_at` to a future date, plus `registration_document_path` and `registration_document_uploaded_at`. Use the existing trusted `review_vehicle_registration` RPC with decision `verified`; require returned status `verified`.
6. Insert an assigned task linked to that driver and vehicle, created by the owner. Use unique run-scoped task title and synthetic pickup/delivery addresses.
7. The driver browser signs in through the normal homepage form, then navigates to `/tasks`. Existing source inspection confirms the page exposes the seven labelled checklist selects, the submit button `אישור בדיקה ופתיחת נסיעה`, and the active-trip action `סיום נסיעה`.

## Important harness separation

The existing `.github/tests/live-supabase-auth.integration.mjs` is a large hosted-Test security suite. It includes historical retained-fixture logic for an immutable delivery-proof record, a dedicated Test-project URL assertion, cleanup of previously marked Test users, and many unrelated shipment/Storage/Auth checks. It must not be imported or run in the local job. Extract only the generic browser sign-in pattern and the narrowly scoped fleet/driver/vehicle/task fixture logic into a new local-only module. Do not copy the historical IDs, retained-fixture allowlist, hosted project constant, or hosted cleanup routines.

The local harness should own its entire disposable stack lifecycle. Since the database itself is destroyed at job end, cleanup must stop the local Supabase stack even on failure; no broad fleet/user deletion routine is needed to protect any hosted database. Still assert all fixture IDs belong to the current run and use only the local service-role key for setup and read-only post-action assertions.

## Current gap after this inspection

The browser scenario and fixture prerequisites are now mapped to existing app behavior and database contracts. A separate local-only fixture module, local Auth session login, Playwright lifecycle script, and workflow wiring still need implementation and a successful run. The existing hosted-Test simulation is not evidence of persisted lifecycle behavior.


## Browser acceptance details confirmed from the current UI

The existing `/tasks` page provides stable Hebrew accessible labels for the real workflow:
- Checklist selects are labelled by the seven item descriptions in `preTripItems`; each offers `תקין` and `לא תקין`.
- The all-clear submit action is `אישור בדיקה ופתיחת נסיעה`.
- A successful open displays `בדיקת הרכב נשמרה והנסיעה נפתחה בהצלחה.`
- The active-trip card exposes `סיום נסיעה`.
- Successful completion displays `הנסיעה והמשימה הסתיימו וסטטוס הרכב עודכן.`

The browser test must select all seven checklist controls as `תקין`, click the actual UI button, assert the success message, and then query local Postgres through a separate privileged assertion client. It must reload the page and prove the same active trip is still rendered from the database. It then clicks the real `סיום נסיעה` button, asserts the completion message, queries the same trip row for completed status and non-null end timestamp, checks the task and vehicle status transitions, reloads again, and proves the active trip no longer appears. No route interception, mocked RPC response, patched PostgREST response, direct lifecycle RPC invocation from the test runner, or test-only UI hooks are allowed.

## Local Auth/Storage bootstrap is a hard prerequisite, not assumed

The successful migration replay currently runs `supabase db start`, which starts a disposable PostgreSQL service only. That is intentionally sufficient for schema replay, but it does not establish a local Auth HTTP endpoint, Storage API, or signed browser session. The existing browser-auth workflow instead targets the hosted dedicated Test project and must remain separate and unchanged.

Before wiring the lifecycle job, establish a reproducible local full-stack bootstrap in a fresh runner:
- Determine whether the schema-only baseline restore is compatible with the local Supabase system schemas created by `supabase start` (Auth, Storage, PostgREST, and migration metadata). Do not assume a full-database schema dump can be restored over an initialized local stack.
- If compatibility cannot be demonstrated safely, create a documented local bootstrap artifact from the same approved schema baseline that excludes Supabase-managed schemas while preserving all required public objects, extensions, roles/grants, and policies; validate its checksum and replay on a disposable stack.
- Start the complete local Supabase stack with no linked project ref and no hosted secrets. Verify the API, Auth, and Storage endpoints resolve only to loopback addresses before creating fixtures.
- Obtain local anon/service-role credentials only from the local CLI output. Assert the parsed URL host is loopback and reject either hosted project ref before any fixture creation.
- Confirm the private `vehicle-registrations` bucket exists locally and its access policy permits the owner upload and the trusted registration-review flow.
- Run a small local Auth+Storage smoke test first; only after that succeeds should the Chromium lifecycle scenario be enabled.

This bootstrap compatibility check was subsequently completed: the disposable full-stack run verified local Auth, private Storage, and a real signed browser session. A database-only replay alone is still not sufficient evidence.


## Implementation status — 2026-12-06

The first implementation of the separate local-only Chromium lifecycle harness is now present in `.github/tests/local-persisted-trip-lifecycle.e2e.mjs`. The full-stack workflow now installs a pinned Playwright runtime, builds the app with only locally generated Supabase values, starts Next.js on loopback, and runs the browser scenario against the disposable local stack.

The fixture uses separate synthetic local Auth identities for fleet owner and driver, checks the owner-membership trigger, inserts the assigned driver/vehicle/task, uploads a synthetic registration PDF under the fleet/vehicle-scoped private Storage path, and uses the trusted registration-review RPC before the browser starts.

The browser scenario signs in through the normal app form, opens the real task, checks the seven-item checklist gate, calls the real start and finish RPCs only through the UI, asserts the corresponding persisted trip/inspection/task/vehicle rows using the local service-role client, and reloads between state transitions. It records lifecycle RPC calls and fails if PostgREST requests leave the loopback Supabase origin.

Implementation verification is now complete for the local persisted-trip browser lifecycle; see the successful run record below. Physical-device, GPS, offline, routing-data, and Production release gates remain separate.


## Schema reconciliation discovered by the first real local browser run — 6 December 2026

The first full-stack run passed local stack startup, restoration of the pinned schema-only baseline, replay of the then-current 68 migrations, Auth/Storage smoke tests, application tests, and the Next.js production build. The real browser fixture then exposed that the baseline vehicle table lacked columns already referenced by the tracked registration-review and vehicle-profile functions: `is_demo`, `routing_vehicle_type`, `height_cm`, `width_cm`, `length_cm`, `axle_count`, `trailer_count`, and `weight_per_axle_kg`.

A new additive migration, `20261206100000_reconcile_vehicle_routing_profile_schema.sql`, records those application-required columns and bounds in the tracked migration history. Both local-only replay workflows now expect 70 migrations and assert that the columns exist after replay. This is candidate-branch code only; it has not been applied to hosted Test or Production.

The browser fixture also follows the existing insert guard: registration evidence is stripped on vehicle INSERT, so the test now uploads the synthetic private document and attaches its exact path through an owner-authorized UPDATE before calling the trusted review RPC. The lifecycle remains unproven until the next complete local Chromium run passes start, persistence across reload, finish, and final-state reload.


## Successful full persisted-trip browser acceptance — 6 December 2026

The local persisted lifecycle acceptance gate passed on candidate commit `ad9f260d2dd687c21a7a7099014a851c6cde05d8`:

- [Full-stack Chromium run 47633762982](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47633762982): all workflow steps succeeded, including disposable full-stack Supabase bootstrap, baseline restore, replay of all 70 migrations, private Storage verification, local Auth sign-in, Next.js production build, and the real browser lifecycle.
- [Isolated migration replay 47633763028](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47633763028): all 70 tracked migrations replayed against disposable local PostgreSQL and the resulting schema/history assertions passed.

The successful Chromium report recorded:
1. Real local Auth browser sign-in
2. Seven-item checklist remained disabled until all answers were completed
3. Real `start_trip_with_inspection` RPC invoked once through the UI
4. Trip, inspection, task, and vehicle state persisted
5. The same active trip survived a full page reload
6. Real `finish_trip` RPC invoked once through the UI
7. Completed state persisted and survived a second reload
8. Exactly one start and one finish RPC; all PostgREST traffic remained on loopback

The two candidate-only schema repairs are now part of the 70-migration replay: the additive vehicle routing-profile columns and the narrow requalification of the two legacy driver-update triggers to call `private.has_fleet_role`. No lifecycle RPC was mocked or intercepted. The disposable local stack was shut down after the test.

**Disposition:** the local persisted-trip lifecycle browser gap is closed for this acceptance scope. This does not certify routing safety or nationwide restriction coverage, and does not constitute iPhone/physical GPS/offline acceptance. Hosted Test and Production were not migrated or mutated; no merge, deployment, or routing activation occurred.
