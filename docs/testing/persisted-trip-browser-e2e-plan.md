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

The candidate migration `supabase/migrations/20261201130000_allow_assigned_task_driver_vehicle_status_transition.sql` is required for the task-assigned driver's vehicle status transition. The current local migration replay workflow verifies 68 tracked migrations against the pinned schema-only baseline (SHA-256 `cf7d094dea68849d827478cd583824651f50f57b8a5e1fee0e8cf46b6bece838`). The new branch is configured to run that same local-only replay before any browser harness is added.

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
