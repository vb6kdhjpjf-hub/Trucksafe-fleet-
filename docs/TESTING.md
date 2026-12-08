# TruckSafe Fleet validation guide



## Latest verification — 6 December 2026

The clean review PR [#29](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/pull/29) current head `d1523ee5bc48ae489db0dab690950ff1f35b5f8a` passed all three isolated-validation jobs in [run 47678456456](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47678456456): `validate`, `database-integration`, and `auth-integration`. PR #29 remains open and Draft; it is mergeable but has not been merged. No merge, deployment, hosted Test schema migration, or Production change occurred.

This is CI confirmation of the candidate only, not release approval. Routing remains disabled pending authoritative/licensed restriction coverage and separate safety/provider approval. Physical iPhone acceptance, GPS accuracy/permissions, stale-location and offline/intermittent-network behavior, Production migration reconciliation, and release/rollback governance remain open. Browser lifecycle and SQL coverage must be interpreted according to the current verification report; no claim of physical-device validation is made.

The latest evidence is summarized in [the current candidate verification report](./verification/2026-12-06-current-candidate-verification.md). These results do not approve truck routing or Production release.

The current candidate now passes the full isolated trip lifecycle; this supersedes older historical notes below that said the browser lifecycle was skipped. Local migration replay [47643441067](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47643441067) passed all 73 migrations, production build, and real Chromium trip start/finish with persisted state verified against disposable local Supabase. Isolated validation [47643466097](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47643466097) passed all three jobs: 261 core tests, zero reported production dependency vulnerabilities, build and smoke tests, rollback-only SQL integration, and live signed Test Auth/local HTTP authorization. No merge, deployment, hosted Test schema migration, or Production change occurred.

The latest evidence is summarized in [the current candidate verification report](./verification/2026-12-06-current-candidate-verification.md). These results do not approve truck routing or Production release.

Latest completed run: [46826774507](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46826774507) — all three jobs passed. Application tests/build/smoke, rollback-only database integration, and live signed Test Auth/local HTTP authorization are green. The full browser trip lifecycle is verified in the isolated local replay workflow; hosted Test schema is not modified by that replay. The successful signed/photo delivery-proof UI path was separately covered in [run 46814491187](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46814491187) with write endpoints intercepted. No hosted migration, merge, or deployment occurred.

The candidate validation workflow runs three independent CI jobs:

1. **Application validation** — production dependency audit, application/safety/workflow tests, Next.js build, and concurrent application smoke tests.
2. **Database integration** — rollback-only SQL checks against the dedicated TruckSafe Fleet Test Supabase project. The workflow validates the database URI against the Test project identifier and refuses a Production target.

The database test runner executes the SQL files in `.github/tests/` inside transactions and rolls them back. These tests are intended to validate constraints, policy behavior, and database workflows without persisting fixture records or schema changes.

## RLS test scope and limitations

`.github/tests/cross-fleet-integrity-e2e.sql` exercises PostgreSQL row-level security with the database role `authenticated` and synthetic request JWT claim settings (`request.jwt.claim.sub` and `request.jwt.claim.role`). It verifies:

- Fleet owners cannot read or update another fleet's protected records.
- Drivers can read only their assigned vehicle, assigned task, own trip, and own inspections.
- Drivers cannot update vehicle, task, trip, inspection, or incident records, and cannot delete vehicles.
- Cross-fleet references are rejected by database constraints.

**Important:** setting PostgreSQL request-claim variables is a synthetic claim simulation. It is not a signed JWT, does not validate a real Supabase Auth session, and is not live Supabase Auth end-to-end coverage. The local Supabase JS SDK fixture in `.github/tests/fleet-api-access.integration.test.mjs` is also a local protocol fixture, not a connection to a live Auth service.

## Live Supabase Auth integration

The `auth-integration` job runs only on an eligible direct push to `test/current-candidate-auth-e2e`, or on a manual dispatch on that branch with explicit confirmation. The Chromium suite includes browser trip-lifecycle coverage, but the full trip-start/finish scenario is explicitly skipped because the dedicated hosted Test project's current `guard_driver_vehicle_update()` trigger still recognizes only direct vehicle-driver assignment. The candidate migration is covered in rollback-only SQL tests; CI does not apply it to any hosted database. Live Test Auth secrets are exposed only to the exact trusted same-repository candidate PR (`release/review-candidate-2026-12` into `feat/ptv-safe-integration-v1`) or the explicitly gated trusted branch workflows; fork PRs and other branches do not receive them. The job runs only when all three dedicated Test secrets are configured:

- `SUPABASE_TEST_URL` — must resolve exactly to `https://yxxrgblpqzhnnyojbwcr.supabase.co`.
- `SUPABASE_TEST_ANON_KEY` — public Test-project key used only by the server-side test runner.
- `SUPABASE_TEST_SERVICE_ROLE_KEY` — privileged Test-project key used only by the server-side Auth Admin client.

The runner has a hard hostname guard and refuses Production. It creates seven disposable identities through Supabase Auth Admin APIs, signs in through the public Auth API, validates their real signed JWTs, and uses their tokens for actual PostgREST and local production-mode HTTP requests. The identities cover owner, fleet manager, dispatcher, safety manager, driver, a user with ambiguous multi-fleet membership, and an unassigned user. Coverage includes role-specific RLS visibility, manager-only access, fail-closed ambiguous membership, unauthenticated and invalid-token denial, actual API route authorization, immediate membership revocation, immediate manager-role demotion, and rejection of forged `user_metadata` privilege claims.

The app server is bound to `127.0.0.1`; the Test service-role key is kept out of the server process and browser bundle. Provider keys remain empty and routing coverage approval remains false, so the tests stop at the configured safety gates rather than invoking HERE/PTV or claiming safe routing.

Cleanup uses only the Supabase Auth Admin API and exact server-controlled fixture markers. It removes marked fleets and users in a guaranteed teardown path and performs a second cleanup step with `if: always()`. The latest verified run removed all seven identities and fleets; the follow-up sweep found zero remaining fixtures. No direct writes to `auth.users` are permitted.

This live signed-token suite is distinct from rollback-only SQL tests that simulate JWT claims using PostgreSQL request settings. The latter do not validate signed tokens. Neither suite is a browser E2E test against a deployed app, proves production configuration, or validates routing-provider accuracy or Israeli restriction coverage. If the secrets are absent, Auth integration is skipped and must not be reported as passed.

## Release and safety gates

- Keep PR #15 open and in Draft until explicitly authorized otherwise.
- Do not merge or deploy as part of this validation work.
- Do not modify Production schema or data.
- Do not enable production HERE/PTV navigation or claim nationwide restriction coverage without verified authoritative source coverage, freshness, licensing, and independent safety review.
- A passing CI run is evidence for the tested code paths only; it is not a certification that truck routes are safe or that all fleet permissions are correct.

## Security advisor review (Test project)

The latest Test-project security advisor still reports two authenticated-callable `SECURITY DEFINER` RPCs: `public.start_trip_with_inspection` and `public.finish_trip`. A read-only review found that these are deliberate atomic trip operations: they derive the actor from `auth.uid()`, check fleet membership and applicable role/driver constraints, use a pinned empty `search_path`, and are not executable by `anon`. Do not change them to `SECURITY INVOKER` or revoke authenticated execution merely to silence the generic lint; first add live signed-in positive and negative-path coverage and review the complete call sites.

The Test performance advisor also reports two unindexed nullable reviewer foreign keys (`road_restrictions.verified_by` and `vehicles.registration_verified_by`). Additive index migration and rollback-only test candidates exist in the branch but have not been applied persistently. The advisor reports 17 currently unused indexes; do not remove them without workload evidence.

## Latest isolated Auth, browser and responsive validation — 2 December 2026

The latest candidate branch head passed the direct-push workflow run:

- [Latest completed candidate run 46712816771](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46712816771) on `test/current-candidate-auth-e2e`: all three jobs passed — application validation/build/smoke tests, rollback-only database integration against the dedicated Test project, and live signed Test Auth plus Chromium browser integration. The Auth/browser job completed after installing Chromium and building the app.
- The browser suite verifies owner sign-in and session reload, shipment and delivery-stop rendering, driver read-only access, unassigned-user no-auto-provision behavior, invalid-form and no-write validation, keyboard focus order, accessible names, responsive rendering at 360px, 390px and 768px, and the driver pre-trip checklist UI. The pre-trip test checks all seven checklist items, submit gating until every item is selected, required defect details, and confirms no `start_trip_with_inspection` RPC occurs before explicit submission. Delivery-proof browser coverage verifies that an unsigned proof is rejected before any Storage upload or document-issuance RPC; live Test Storage and rollback-only SQL tests cover authorized uploads, immutable proof files and document issuance. A successful signed/photo browser capture is still outstanding. This is automated headless-browser coverage, not a physical iPhone/device, GPS accuracy, offline-network or field test.

The lifecycle SQL suite now asserts the complete finish_trip row-lock order — task, driver, trip, vehicle — verifies each query actually uses FOR UPDATE, and checks that driver/task assignments are revalidated after the parent locks are acquired. The latest rollback-only regression also verifies that a different authenticated driver in the same fleet cannot change a task-assigned vehicle, and that the assigned driver cannot use the narrow status guard to move the vehicle into maintenance. The task-based vehicle status authorization migration is included in rollback-only SQL coverage and is not applied persistently to the hosted Test or Production projects. The latest browser log explicitly reports: full browser trip lifecycle skipped until that guard is safely validated in an isolated Test schema. Therefore this green CI run does not mean the trip-start/finish browser lifecycle passed.

The live Auth run validated seven disposable signed Test identities across owner, fleet manager, dispatcher, safety manager, driver, ambiguous multi-fleet and unassigned cases. It also verified real PostgREST/RLS visibility, role changes and membership revocation, actual route-handler authorization, invalid-token denial, and forged user_metadata privilege rejection. Cleanup removed all seven marked identities and their fleets; the follow-up cleanup found zero remaining fixtures.

These results apply only to the tested branch and isolated Test project. PR #15 remains open and Draft. No merge, deployment, Production database change, provider activation, or external authority contact occurred. Truck routing remains blocked pending authoritative, current, licensed and independently validated restriction data with known geographic coverage.


### Follow-up candidate run 46712816771 — 1 December 2026

The follow-up run completed successfully on the candidate branch. All three jobs passed: validation/build/smoke tests, rollback-only database integration, and live signed Test Auth plus Chromium integration. The validation job reported 261 automated tests passed, zero failed or skipped. The Auth/browser job verified seven signed Test identities, actual HTTP route authorization, RLS visibility, immediate membership revocation and role demotion, forged-metadata rejection, cross-fleet BOLA denial, and private delivery-proof Storage controls. It also completed Chromium installation, production build, browser checks, and exact fixture cleanup.

The browser log still explicitly skips the full trip start/finish lifecycle because the hosted Test schema retains the old vehicle guard. The candidate task-based vehicle authorization migration is tested only by rollback-only SQL; it has not been applied to hosted Test or Production. Successful signed/photo delivery-proof capture in the browser and physical-device acceptance remain outstanding. This run does not change release disposition or authorize deployment.


### Follow-up candidate run 46712816771 — 2 December 2026

All three jobs passed on commit `fb62e39a31993f579d677c4d397f9638b0c7c501`: validation/build/smoke tests, rollback-only database integration, and signed Test Auth plus Chromium integration. The task-based vehicle guard regression now includes a second signed driver identity in the same fleet and verifies both identity scoping and rejection of disallowed maintenance transitions. The full browser trip lifecycle remains gated because the hosted Test schema still has the old trigger; successful signed/photo proof capture in the browser and physical-device acceptance also remain open. No hosted Test or Production migration, merge, or deployment occurred.


### Candidate run 46814491187 — 2 December 2026

All three jobs passed on commit `b17d9712d21b346dc819ff095e44303771254928`. Application validation reported 261 tests passed, zero failures or skips; production build and isolated smoke tests passed. Rollback-only SQL integration passed. Live signed Test Auth/Storage/HTTP authorization passed for seven identities, including RLS, role/membership revocation, forged metadata denial, cross-fleet BOLA controls, private proof Storage authorization, and fixture cleanup.

Chromium also passed the successful delivery-proof UI path: recipient name, drawn signature, selected image, two ordered upload requests, then one document-issuance RPC. These write endpoints were intercepted by the browser test; live Storage permission and rollback-only issuance checks are independently covered. The full browser trip lifecycle remains skipped because the hosted Test schema still has the old vehicle guard; the candidate migration has not been applied to hosted Test or Production. No merge or deployment occurred.


### Candidate run 46821530911 — 2 December 2026

Run [46821530911](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46821530911) on commit `388e6bb9651c1f30d3a0e6460b07f26337cd6ccd` completed successfully; all three jobs passed. The Chromium harness exercises the seven-item pre-trip checklist and trip start/finish UI lifecycle with both RPC writes intercepted and read responses simulated. It verifies the hosted Test task and vehicle fixtures remain unchanged and no trip or inspection records were persisted. This is mocked-write browser UI coverage, not a persisted live trip lifecycle. Rollback-only database tests remain isolated. No hosted migration, merge, deployment, or Production mutation occurred.


### Candidate run 46822647475 — 2 December 2026

The follow-up commit `3f41958c2f8fd2584cd0a1733980e55834179bf2` passed all three isolated workflow jobs: `validate`, `database-integration`, and `auth-integration`. No hosted Test or Production schema mutation occurred. This is the latest candidate-branch CI confirmation, not release approval.


### Documentation reconciliation — 2 December 2026

The earlier paragraphs in this guide that say the full browser trip lifecycle is skipped and that signed/photo delivery-proof capture is outstanding are historical snapshots and are superseded by the later evidence below. Candidate run [46821530911](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46821530911) passed all three jobs. Chromium exercised the seven-item pre-trip checklist and trip start/finish UI lifecycle while intercepting both trip RPC writes and simulating the subsequent read responses; it verified the hosted Test fixtures remained unchanged and no trip or inspection rows were persisted. This is mocked-write browser UI coverage, not a persisted live trip lifecycle or proof that the hosted Test trigger accepts the candidate migration. The same candidate branch had already passed the successful signed/photo delivery-proof UI sequence in run [46814491187](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46814491187), with browser write endpoints intercepted and live Storage authorization tested separately.

The latest documentation-only candidate commit `3f41958c2f8fd2584cd0a1733980e55834179bf2` passed [run 46822647475](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46822647475), all three jobs green. This confirms the current candidate branch validation. It does not authorize merge, deployment, hosted migration, provider activation, or release. Physical iPhone/device acceptance, GPS accuracy, offline/intermittent-network behavior, authoritative/licensed restriction coverage, and Production migration reconciliation remain open.


## Candidate verification — 2 December 2026 (run 46825011028)

Commit `30d5e3b15955697fc4b6e97ec4786b1b7cf4b85d` completed all three workflow jobs successfully: `validate`, `database-integration`, and `auth-integration`. The validation job reported 261 primary application/safety/workflow tests passed, zero failures or skips, zero production-dependency vulnerabilities, a successful Next.js production build, and successful isolated smoke tests. Additional test groups in the same job also completed with zero failures or skips.

The database job connected to the dedicated Test project (the sanitized connection fingerprint identified the Test project) and passed all 11 rollback-only SQL integration files, including lifecycle, daily-load, shipment, road-vehicle security, route quota, cross-fleet integrity, query-plan, special-equipment and task-assignment eligibility tests. Disposable SQL/Auth fixtures were swept after execution. The live Auth job passed signed-session and actual local HTTP authorization checks for seven disposable identities, RLS and role-revocation checks, cross-fleet BOLA denial, private Storage authorization and cleanup, and Chromium browser flows. The browser trip lifecycle continues to use intercepted RPC writes and simulated read responses; it is not a persisted live trip lifecycle or physical-device acceptance.

This run validates the candidate branch only. It does not approve the route provider, nationwide restriction coverage, Production migrations, merge or deployment. No hosted migration, Production change, merge or deployment occurred.


## Latest candidate workflow confirmation — 2 December 2026

The current documentation commit `320609314cb9bd3da1df2e12c8ed4f78114d5062` passed [run 46826774507](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46826774507): all three jobs (`validate`, `database-integration`, and `auth-integration`) completed successfully. This confirms the isolated candidate workflow after the documentation update. It does not authorize merge, deployment, hosted migration, Production changes, provider activation, or release. Existing limitations remain: trip lifecycle browser writes are intercepted, physical-device acceptance is outstanding, and authoritative/licensed nationwide truck-restriction coverage has not been established.


## Latest candidate workflow confirmation — run 46829264280

Commit `6de3d86f8155bcd597ecb02f2bdd459c01fca8e4` passed [run 46829264280](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46829264280); `validate`, `database-integration`, and `auth-integration` all succeeded. Logs confirm 261 primary tests passed with zero failures or skips, zero production-dependency vulnerabilities, a successful Next.js build, 20 concurrent API smoke requests, all 11 rollback-only SQL test files, and live signed Test Auth/HTTP authorization checks. This is isolated candidate verification only. Trip lifecycle writes remain intercepted in browser E2E; physical-device acceptance, GPS/network acceptance, authoritative/licensed nationwide restriction coverage, and Production migration reconciliation remain outstanding.


### Candidate run 46838591684 — 2 December 2026

Run [46838591684](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46838591684) on commit `897dae9414ef0d27d00ff7d0ede74f3a0bf0dd21` completed successfully; all three jobs passed. Validation reported 261 primary tests and additional groups of 82, 27, 43, 42, and 10 tests, zero production-dependency vulnerabilities, a successful Next.js build, and 20 successful concurrent API smoke requests. All 12 rollback-only SQL integration files passed.

The lifecycle SQL test now applies the candidate assigned-driver vehicle-status migration within the isolated rollback-only fixture and exercises the actual `start_trip_with_inspection` and `finish_trip` RPCs as the assigned driver. A second signed-in driver from the same fleet is denied both operations. The test verifies the resulting trip, task, vehicle, and passed-inspection states before rolling back. This is genuine RPC lifecycle coverage in a disposable CI database transaction; it is not a hosted Test or Production migration. Five disposable Auth fixtures were cleaned after the test.

Live Test Auth/HTTP passed for seven signed identities, including RLS, invalid-token denial, membership revocation, manager-role demotion, and forged-metadata privilege denial. Browser checks passed owner login/session reload, shipment/cargo/stop rendering, driver read-only view, and unassigned-account no-auto-provision behavior. Private Storage and cross-fleet BOLA checks passed, with disposable fixtures cleaned.

Browser trip lifecycle writes remain intercepted/simulated, so this run does not establish persisted trip lifecycle through the browser or physical iPhone acceptance. GPS accuracy/permissions, stale location, offline/intermittent-network behavior, authoritative/licensed nationwide truck restrictions, independent routing-safety approval, Production migration reconciliation, Auth hardening, and release/rollback approval remain outstanding. Routing remains disabled. No hosted schema migration, Production mutation, merge, or deployment occurred.


### Latest candidate verification — 2 December 2026 (run 46839948676)

Documentation commit `8082c728309a3f663a1741e682823a591a060b29` completed [run 46839948676](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46839948676) successfully on `test/current-candidate-auth-e2e`; all three jobs (`validate`, `database-integration`, and `auth-integration`) concluded `success`.

- Validation: production dependency audit found zero vulnerabilities; the Next.js build and 20 concurrent API smoke requests passed. The automated application and workflow test groups completed without reported failures.
- Database integration: all 12 rollback-only SQL files passed, including the lifecycle RPC test, task-assignment eligibility, cross-fleet integrity, route quota, and query-plan checks. The lifecycle test created five disposable Auth fixtures, passed, and the cleanup sweep found zero remaining marked SQL Auth fixtures. The SQL harness used the dedicated Test project and rolled back its test transactions; no hosted schema migration was applied.
- Live Test Auth/HTTP: seven signed Test identities passed RLS and actual local HTTP authorization checks, including invalid-token denial, membership revocation, manager-role demotion, and forged user-metadata privilege denial. Chromium checks passed owner login/session reload, shipment/cargo/stop rendering, driver read-only view, and unassigned-account no-auto-provision behavior. Live private Storage and cross-fleet BOLA checks passed; seven marked Auth users and their fleets were cleaned, while the exact legacy fixture identities were intentionally retained for the immutable-proof regression.
- API smoke checks confirmed routing remains disabled without explicit safety approval, unauthenticated route/PTV APIs fail closed, methods are constrained, and responses are not cached.

This confirms the candidate CI only. It does not establish persisted trip start/finish through the browser or physical iPhone acceptance. Browser trip lifecycle writes remain intercepted/simulated; GPS permission/accuracy, stale-location, offline/intermittent-network behavior, authoritative and licensed nationwide truck-restriction coverage, independent routing-safety approval, Production migration reconciliation, Auth hardening, and release/rollback approval remain outstanding. Routing remains disabled. No Production mutation, hosted schema migration, merge, deployment, provider activation, or additional external authority contact occurred. **Not release-ready.**

### Candidate run 46841335901 — 2 December 2026

Commit `9fd81d06f10bcfee02181d9f29f2e40f8cf6260d` completed [run 46841335901](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46841335901) successfully on `test/current-candidate-auth-e2e`; `validate`, `database-integration`, and `auth-integration` all concluded `success`. This run followed the documentation update and confirms the candidate branch CI remains green. It does not change any release gate or authorize merge, deployment, hosted migration, Production mutation, or provider activation.

A read-only review of `app/page.js` confirmed that user-facing sign-in, password-reset email, and recovery-password update handlers exist. The live Auth integration currently verifies signed fixture sign-in, session authorization, RLS, and role changes, but does not exercise the complete user-facing reset-email/recovery-password flow. Add a dedicated regression before enabling leaked-password protection. No Auth setting was changed.

### Candidate run 46843474296 — 2 December 2026

Commit `942e8ea7c3035a32388f3528f506375cb7852147` completed [run 46843474296](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46843474296) successfully on `test/current-candidate-auth-e2e`; `validate`, `database-integration`, and `auth-integration` all concluded `success`. This verifies the release-readiness documentation update on the candidate branch. The previously recorded scope and limitations remain unchanged: no complete user-facing reset-email/recovery-password browser regression, no persisted browser trip lifecycle, no physical iPhone/GPS/offline acceptance, no authoritative/licensed nationwide truck-restriction dataset, and no Production migration reconciliation. Routing remains disabled. No hosted migration, Production mutation, merge, or deployment occurred.


### Candidate run 46849683519 — 2 December 2026

Commit `5f790c0924eb88b8603943f0eba5436fa4d40a9a` completed [run 46849683519](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46849683519) successfully on `test/current-candidate-auth-e2e`; all three jobs — `validate`, `database-integration`, and `auth-integration` — concluded `success`. This run includes the Chromium password-recovery regression: the user-facing recovery request is intercepted without sending an external email, a disposable Test Auth recovery link is generated through the Test Auth Admin API, invalid-token rejection is checked, the valid verification flow is directed to the dedicated Test Auth host and back to the local app, and the newly set password is verified in a clean browser context. The test fixture is covered by the Auth cleanup path. The recovery-host correction was isolated to the test harness; no hosted schema migration or Production change was made.

This is candidate-branch CI evidence only. It does not establish physical iPhone acceptance, persisted browser trip lifecycle, GPS accuracy/permissions, offline/intermittent-network behavior, authoritative/licensed nationwide truck-restriction coverage, Production migration reconciliation, or release/rollback readiness. Routing remains disabled. No merge, deployment, hosted migration, Production mutation, provider activation, or additional external email occurred.


### Candidate run 46851110105 — 2 December 2026

Run [46851110105](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46851110105) completed successfully on commit `0eb89a9fba9e50950bf3c558dbee92124585e28e`; all three jobs — `validate`, `database-integration`, and `auth-integration` — concluded `success`. The application validation includes a new regression test asserting both signup email verification and password recovery use the active browser origin rather than a hard-coded deployment hostname. The live Auth/Chromium suite also passed its password-recovery flow, including invalid-token rejection, valid recovery, password update, and clean-context sign-in. Database integration remained rollback-only against the dedicated Test project; no hosted schema or data changes were made.

This run is candidate-branch CI evidence only. The browser trip start/finish writes remain intercepted/simulated; no persisted browser lifecycle has been demonstrated. Physical iPhone/GPS/offline acceptance, authoritative/licensed nationwide truck-restriction coverage, Production migration reconciliation, and release/rollback readiness remain open. Routing remains disabled. No merge, deployment, hosted migration, Production mutation, provider activation, or additional external email occurred.

### Candidate verification — 6 December 2026

Candidate commit `83cb7668f824c0f613b0c09757772e05dc6a2bf1` passed [local migration replay run 47625457184](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47625457184): a disposable local PostgreSQL instance restored the schema-only baseline, replayed all tracked migrations, and verified the resulting schema and migration history. No hosted database was migrated.

[Isolated validation run 47625456826](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47625456826) completed with all three jobs successful. The application job passed dependency audit, application/safety/workflow tests, Next.js production build and concurrent smoke tests. The database job passed rollback-only integration tests against the dedicated Test project and cleaned its disposable fixtures. The Auth job installed Chromium, built the app for local HTTP integration, passed signed Auth session and fail-closed membership checks over the actual local HTTP server, and completed its fixture sweep.

The remaining browser-lifecycle limitation is unchanged: the full persisted trip start/finish flow has not been proven against a database with the candidate task-based vehicle guard, because that migration has not been applied to the hosted Test project. Do not apply it merely to clear this test gate; use a fully disposable isolated schema/database or a separately reviewed ephemeral environment. Physical iPhone/GPS/offline acceptance, authoritative/licensed Israeli restriction coverage, Production migration reconciliation, and release governance also remain open. No merge, deployment, or Production change is authorized.
