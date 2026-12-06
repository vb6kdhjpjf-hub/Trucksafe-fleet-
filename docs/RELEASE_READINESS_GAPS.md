# Release-readiness gap register

Updated: 2026-12-06

This is a verification register, not a release approval. The application remains unmerged and undeployed. Production must remain unchanged until the separate migration, routing-safety, and release gates below are accepted.

## Verified on the current candidate code

The latest completed candidate run is [46826774507](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46826774507) on `test/current-candidate-auth-e2e`; all three jobs passed: application validation/build/smoke tests, rollback-only database integration, and live signed Test Auth plus local HTTP authorization. The application suite passed 261 tests with zero failures or skips and the dependency audit found zero vulnerabilities. The Chromium suite still explicitly skips the full browser trip lifecycle because the hosted Test project's vehicle guard has not been updated with the candidate task-assignment authorization migration. A separate earlier candidate run, [46814491187](https://github.com/vb6dhjpjf-hub/Trucksafe-fleet-/actions/runs/46814491187), passed the signed delivery-proof UI sequence using intercepted write endpoints; actual Storage authorization and immutable-document issuance are covered separately by live Storage and rollback-only SQL tests.

- **Validation:** dependency audit, 261 application/safety/workflow tests (zero failures or skips), Next.js production build, and isolated smoke tests.
- **Database integration:** the dedicated Test-project identity guard, rollback-only SQL suites, shipment/daily-load/delivery-document scenarios, and disposable Auth fixture cleanup.
- **Live Auth, Storage and browser:** seven disposable signed Auth identities; RLS and role checks; actual Next.js HTTP route handlers; invalid-token and unassigned-user denial; immediate membership revocation and role demotion; cross-fleet BOLA checks; private Storage upload/read/delete behavior; MIME and size rejection; exact-path fixture cleanup; Chromium owner/driver/unassigned browser flows; and responsive route checks at 360px, 390px and 768px widths.

The live Storage assertions also cover both sides of the delivery-proof cleanup rule. A driver-owned signature and owner-owned photo are referenced by an immutable synthetic proof; the actual uploader cannot delete their referenced file, while each user can remove only their own unreferenced upload and cross-user deletion is denied. Temporary objects are removed by exact path.

## Test-project state

The hosted Supabase Test project now has 25 public tables, with RLS enabled on all 25. Catalog review reports 48 authenticated public-table policies and no `anon` public-table policies. The private `delivery-proof-private` bucket is Test-only, limited to PNG/JPEG/WebP and 10 MiB per object. Test health advisor is clean; performance advisor reports 37 unused-index INFO notices and no unindexed-FK findings. Unused indexes were not removed without query-plan evidence.

One explicitly marked legacy Test fixture remains because an earlier failed CI run created an immutable delivery-proof record. The exact synthetic fleet, shipment, stop, proof, two referenced files, and only the two required Auth identities (owner and assigned driver) are preserved for the signed-JWT immutability test; the other five marked Auth identities are cleaned. The files are restored only at their exact allowlisted paths through their original signed uploader identities. No immutable trigger is disabled and no proof record is deleted.

The Test Security Advisor still warns about 10 authenticated `SECURITY DEFINER` RPCs. Catalog/code review shows pinned empty `search_path`, `auth.uid()` checks, and fleet-role checks; the shipment-result RPC also validates assigned-driver access. The two additional `SECURITY DEFINER` functions are trigger-only and not executable by `anon` or `authenticated`. These are intentional privileged transaction boundaries, not blanket grants. Leaked-password protection remains disabled and was not changed; enable it only after separate sign-in and password-reset regression checks.

## Production remains untouched

Read-only verification confirms the Production project still has 12 public tables, 35 migration-history rows, no shipment/daily-work/delivery-proof module tables, and no `delivery-proof-private` bucket. No Production schema, Auth setting, Storage bucket, object, or user was changed. Production performance review previously identified two unindexed foreign keys (`road_restrictions.verified_by` and `vehicles.registration_verified_by`); they were not changed without workload/query-plan evidence.

The Test feature migrations are not a Production rollout plan. Production migration history and tracked migration files have substantial provenance/version drift. Do not replay the complete tracked migration chain against Production. A separate evidence-based migration plan is required, including provenance reconciliation, exact SQL, preflight counts, backup, rollback, and maintenance approval.

## Outstanding evidence before release

| Area | Required work |
|---|---|
| Browser and device E2E | Chromium covers owner sign-in/reload, shipment and delivery-stop rendering, driver read-only access, unassigned-account behavior, invalid-form no-write validation, keyboard order, accessibility names, responsive route rendering, the seven-item pre-trip checklist, and successful signed/photo delivery-proof UI sequencing. The delivery-proof browser write endpoints are intercepted; live Storage authorization and rollback-only SQL issuance are separately tested. Still required: full trip start/finish browser flow in an isolated harness that does not mutate hosted Test, and physical-device acceptance. The current hosted-Test browser flow still explicitly skips trip lifecycle because its legacy vehicle guard differs from the candidate migration. |
| Mobile and network behavior | Mobile viewport pass; offline and intermittent-network retries; GPS permission denial/recovery; device-level GPS accuracy and stale-location behavior. |
| Routing safety | Obtain and verify authoritative truck restrictions with provenance, licensing, freshness, and geographic coverage; validate dimensions, gross weight, axle and trailer constraints; complete independent safety review. |
| Routing provider | PTV/HERE integration remains disabled. No provider or restriction-coverage approval is implied by the existing geometry and fail-closed tests. |
| Production migration | Reconcile Test/Production migration provenance and prepare a separate reviewed Production plan; no schema rollout is authorized by this register. |
| Auth hardening | Review leaked-password protection and complete sign-in/password-reset regression tests before enabling it. |
| Production performance | Assess the two unindexed Production foreign keys using representative query plans before deciding whether to add indexes. |

## Release gates

1. The successful Test-only run above does not prove browser E2E, Production configuration, or live routing-provider behavior.
2. No routing provider is enabled until authoritative restriction coverage and explicit safety approval exist.
3. No Production schema, Auth, Storage, or data mutation is performed without a separately reviewed plan and explicit approval.
4. Green CI does not imply merge or deployment. Production rollout, browser/device verification, and rollback readiness remain independent gates.

## Current disposition

**Not release-ready.** Latest candidate run [46817363481](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46817363481) on commit `98622f9f6c42c28f4d0ea186e6b3a180f82963e3` passed all three CI jobs: validation/build/smoke, rollback-only database integration, and live signed Test Auth/HTTP integration. Earlier run [46814491187](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46814491187) covered successful signed/photo delivery-proof UI sequencing with write endpoints intercepted. Full trip start/finish browser coverage remains gated because hosted Test retains the legacy vehicle guard; no hosted schema was changed. Physical-device acceptance, authoritative truck-restriction coverage, Production migration reconciliation, Auth hardening, and release approval remain outstanding. No merge, deployment, provider activation, or Production mutation is authorized.


## Follow-up validation — 1 December 2026 (run 46695640612)

All three candidate CI jobs completed successfully. The validation job reported 261 automated tests passed with zero failures or skips; the application build and smoke tests passed. Rollback-only database integration passed, including the task-based vehicle-status authorization regression. Live signed Test Auth and Chromium integration passed, including seven signed identities, actual HTTP authorization, RLS and role-revocation checks, cross-fleet BOLA denial, private delivery-proof Storage controls, browser flows, and fixture cleanup.

Important limitation: the browser log still explicitly skips full trip start/finish because the hosted Test schema has not received the candidate task-based vehicle guard. The candidate migration remains code-only and rollback-SQL-tested. Successful signed/photo delivery-proof capture in the browser and physical-device acceptance are still outstanding. No hosted Test or Production migration, merge, deployment, or provider activation occurred. **Not release-ready.**


## Follow-up validation — 2 December 2026 (run 46712816771)

All three candidate CI jobs completed successfully on commit `fb62e39a31993f579d677c4d397f9638b0c7c501`: application validation/build/smoke, rollback-only database integration, and live signed Test Auth plus Chromium integration. The SQL suite now checks task-based vehicle status authorization against a second authenticated driver in the same fleet (denied), rejects an unauthorized transition to maintenance, and retains the allowed assigned-driver trip transitions. The CI workflow also completed its exact disposable-fixture cleanup.

This run does not close the remaining browser gaps: the full browser trip start/finish lifecycle remains skipped because the hosted Test schema still has the old vehicle guard, and successful signed/photo delivery-proof capture in Chromium is not yet covered. Physical-device acceptance, GPS accuracy, offline/intermittent-network behavior, authoritative truck-restriction coverage, Production migration reconciliation, Auth hardening, and release approval remain outstanding. The candidate migration remains code-only and rollback-SQL-tested; no hosted Test or Production schema was changed. No merge, deployment, provider activation, or external authority contact occurred. **Not release-ready.**


## Delivery-proof UI follow-up — 2 December 2026

Candidate run [46814491187](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46814491187), commit `b17d9712d21b346dc819ff095e44303771254928`, passed all three jobs. The Chromium test now covers the successful UI sequence: recipient name, drawn signature, selected image, two ordered private-upload requests, and one subsequent delivery-document RPC. Those browser write endpoints are intercepted so the test does not create irreversible hosted records or files. Live Storage authorization and rollback-only issuance tests remain separate and passed. The full browser trip lifecycle remains skipped pending an isolated schema with the candidate task-based vehicle guard. No hosted Test/Production migration, merge, or deployment occurred.


## Full trip lifecycle browser harness — 2 December 2026

Candidate run [46821530911](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46821530911) on commit `388e6bb9651c1f30d3a0e6460b07f26337cd6ccd` completed successfully; all three jobs passed: application validation/build/smoke, rollback-only database integration, and live signed Test Auth plus Chromium integration. The Chromium harness now exercises the seven-item pre-trip checklist and the trip start/finish UI lifecycle. It intercepts `start_trip_with_inspection` and `finish_trip` RPC writes and patches subsequent read responses to simulate the lifecycle; it then verifies the hosted Test fixtures remain unchanged (task stays assigned, vehicle stays available, and no trip or pre-trip inspection rows were persisted). This is UI-flow coverage with mocked writes, not a persisted live trip lifecycle or proof that the hosted Test trigger accepts the candidate migration. The task-based vehicle authorization migration remains code-only and rollback-SQL-tested. Physical-device acceptance, GPS/network testing, authoritative restriction data, Production migration reconciliation, and release approval remain outstanding. No hosted Test or Production migration, merge, deployment, or provider activation occurred. **Not release-ready.**


## Documentation CI confirmation — 2 December 2026

The documentation-only follow-up commit `3f41958c2f8fd2584cd0a1733980e55834179bf2` was validated by run [46822647475](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46822647475), which completed successfully with all three jobs green: `validate`, `database-integration`, and `auth-integration`. This confirms the updated candidate branch passes the isolated validation workflow. It does not change release gates: the trip UI lifecycle uses intercepted writes and simulated reads, authoritative/licensed restriction data is still unavailable, physical-device acceptance remains outstanding, and no migration was applied to hosted Test or Production. No merge or deployment occurred.

**Correction to older status notes:** the two official information requests to Netivei Israel (`MeyJ@iroads.co.il`) and Ministry of Transport GIS (`geo@mot.gov.il`) were in fact sent on 2 December 2026 with the user's approval. No reply had been found as of the latest inbox check. This supersedes any earlier wording in this file that said no authority contact had occurred.


## Latest candidate confirmation — 2 December 2026 (run 46825011028)

The latest candidate commit `30d5e3b15955697fc4b6e97ec4786b1b7cf4b85d` passed all three jobs. The primary application suite passed 261 tests with zero failures or skips; dependency audit reported zero vulnerabilities; build and smoke tests passed. All 11 rollback-only SQL integration files passed against the dedicated Test project. Live signed Test Auth/HTTP, RLS, role revocation, cross-fleet denial, private Storage and Chromium checks passed, with disposable fixtures cleaned. The browser trip lifecycle remains simulated through intercepted RPC writes and patched reads, not persisted trip creation; physical-device acceptance remains outstanding. Routing remains disabled pending authoritative, licensed restriction coverage and independent approval. No hosted migration, Production mutation, merge or deployment occurred.

PR #15 remains open and Draft on `test/isolated-e2e-ci`, not the current candidate branch `test/current-candidate-auth-e2e`. Read-only comparison shows the candidate has 730 commits not present on the PR head, while the PR head has one commit not in the candidate. The PR must not be merged as-is; no branch or PR mutation was made.


## Candidate verification — 2 December 2026 (run 46826774507)

The documentation follow-up commit `320609314cb9bd3da1df2e12c8ed4f78114d5062` completed run [46826774507](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46826774507) successfully. All three jobs — `validate`, `database-integration`, and `auth-integration` — concluded `success`. This run validates the candidate code and documentation on `test/current-candidate-auth-e2e`; it does not change any release gate or authorize merge, deployment, hosted migration, Production access, or routing activation.

The PR #15 comparison was refreshed: the candidate branch is 732 commits ahead of the PR head, and the PR head is one commit ahead of the candidate. That single PR-only commit (`081a946093fb083a9d04f62a5a67169664969f19`) has zero file changes. PR #15 remains stale and must not be merged as-is. No PR or branch mutation was made.


## Latest candidate verification — 2 December 2026 (run 46829264280)

Commit `6de3d86f8155bcd597ecb02f2bdd459c01fca8e4` completed [run 46829264280](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46829264280) successfully; all three jobs (`validate`, `database-integration`, and `auth-integration`) concluded `success`. The validation log confirms 261 primary tests passed with zero failures or skips, zero production-dependency vulnerabilities, a successful Next.js build, and 20 successful concurrent API smoke requests. The database log confirms all 11 rollback-only SQL test files passed, including route quota, cross-fleet integrity, vehicle security, and task-assignment eligibility; disposable fixtures were cleaned. Live Auth confirms seven signed Test identities, RLS visibility, actual route/HTTP authorization, invalid-token denial, membership revocation, role demotion, and resistance to forged user-metadata privilege claims.

A fresh read-only comparison of PR #15 shows the candidate branch is 734 commits ahead of its head; the PR head is one commit ahead, and that comparison reports no changed files. PR #15 remains open/Draft on the stale branch and must not be merged as-is. No PR or branch mutation was made. All release gates remain unchanged.


## Latest candidate verification — 2 December 2026 (run 46834058771)

Commit `48484bed3f0b383fdde92cfea6837774632d523c` completed [run 46834058771](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46834058771) successfully on `test/current-candidate-auth-e2e`; all three jobs (`validate`, `database-integration`, and `auth-integration`) concluded `success`.

- Validation: 261 primary tests passed with zero failures; all additional test groups also reported zero failures; production dependency audit found zero vulnerabilities; the Next.js production build succeeded; and 20 concurrent API smoke requests returned their expected status.
- Database integration: all 12 rollback-only SQL integration files passed, including lifecycle, shipment, road-vehicle security, route quota, cross-fleet integrity, query-plan performance, special-equipment schema, and task-assignment eligibility. Disposable SQL/Auth fixtures were swept after the run.
- Live Test Auth/HTTP: seven signed Test identities passed RLS and route/HTTP authorization checks, including invalid-token denial, membership revocation, manager-role demotion, and forged user-metadata privilege denial. Disposable identities and their fleets were cleaned. Chromium browser checks passed owner login/session reload, shipment/cargo/stop rendering, driver read-only access, and unassigned-account no-auto-provision behavior.
- API smoke checks confirmed routing remains disabled without explicit safety approval, unauthenticated route/PTV APIs fail closed, methods are constrained, responses are not cached, and 20 concurrent requests returned expected statuses.

This is candidate-only verification. It does not establish a persisted live trip start/finish lifecycle or physical-device acceptance. Trip lifecycle browser writes remain intercepted/simulated; GPS and offline/intermittent-network acceptance, authoritative/licensed nationwide truck-restriction coverage, independent routing-safety approval, Production migration reconciliation, Auth hardening, and release/rollback approval remain open. Routing stays disabled. No Production mutation, hosted schema migration, merge, deployment, or provider activation occurred.

A fresh read-only comparison of PR #15 shows the candidate contains 736 commits not present on the PR head; the PR head contains one commit not in the candidate, with no changed files in that PR-only comparison. PR #15 remains open/Draft and must not be merged as-is. No PR mutation was made.


## Latest candidate verification — 2 December 2026 (run 46838591684)

Commit `897dae9414ef0d27d00ff7d0ede74f3a0bf0dd21` completed [run 46838591684](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46838591684) successfully on `test/current-candidate-auth-e2e`; all three jobs (`validate`, `database-integration`, and `auth-integration`) concluded `success`.

- Validation: 261 primary tests passed; additional test groups reported 82, 27, 43, 42, and 10 tests respectively. Production dependency audit found zero vulnerabilities, the Next.js build compiled successfully, and 20 concurrent API smoke requests returned expected statuses.
- Database integration: all 12 rollback-only SQL integration files passed. The lifecycle test now applies the candidate assigned-driver vehicle-status migration inside the disposable transaction and exercises the actual `start_trip_with_inspection` and `finish_trip` RPCs as the assigned signed-in driver. A second driver in the same fleet is denied both operations; the test verifies trip, task, vehicle and passed-inspection state, then rolls back. Five disposable Auth fixtures were created for the lifecycle test and cleaned after execution. This is persisted lifecycle coverage inside an isolated rollback-only database fixture, not a hosted Test or Production migration.
- Live Test Auth/HTTP: all seven signed Test identities passed actual local HTTP authorization, RLS visibility, invalid-token denial, immediate membership revocation, manager-role demotion, and forged user-metadata privilege denial. Chromium checks passed owner login/session reload, shipment/cargo/stop rendering, driver read-only view, and unassigned-account no-auto-provision behavior. Live private Storage and cross-fleet BOLA controls passed; marked fixtures were cleaned.
- API smoke checks confirmed routing remains disabled without explicit safety approval, unauthenticated route/PTV APIs fail closed, methods are constrained, responses are not cached, and 20 concurrent requests returned expected statuses.

This closes the previous gap for a real trip start/finish RPC lifecycle in the isolated SQL harness. It does not mean the browser trip lifecycle writes are persisted live: browser writes remain intercepted/simulated, and physical-device acceptance (iPhone GPS permissions/accuracy, stale location, offline/intermittent network and retry/re-entry) remains outstanding. Authoritative, current, licensed nationwide truck-restriction coverage and independent routing-safety approval remain outstanding; routing stays disabled. Production migration provenance reconciliation, Auth hardening, and release/rollback approval also remain open. No hosted Test or Production schema was changed, and no Production access/mutation, merge, deployment, provider activation, or external authority contact occurred in this run. **Not release-ready.**


## Latest candidate verification — 2 December 2026 (run 46839948676)

Documentation commit `8082c728309a3f663a1741e682823a591a060b29` completed [run 46839948676](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46839948676) successfully on `test/current-candidate-auth-e2e`; all three jobs (`validate`, `database-integration`, and `auth-integration`) concluded `success`.

- Validation: production dependency audit found zero vulnerabilities; the Next.js build and 20 concurrent API smoke requests passed. The automated application and workflow test groups completed without reported failures.
- Database integration: all 12 rollback-only SQL files passed, including the lifecycle RPC test, task-assignment eligibility, cross-fleet integrity, route quota, and query-plan checks. The lifecycle test created five disposable Auth fixtures, passed, and the cleanup sweep found zero remaining marked SQL Auth fixtures. The SQL harness used the dedicated Test project and rolled back its test transactions; no hosted schema migration was applied.
- Live Test Auth/HTTP: seven signed Test identities passed RLS and actual local HTTP authorization checks, including invalid-token denial, membership revocation, manager-role demotion, and forged user-metadata privilege denial. Chromium checks passed owner login/session reload, shipment/cargo/stop rendering, driver read-only view, and unassigned-account no-auto-provision behavior. Live private Storage and cross-fleet BOLA checks passed; seven marked Auth users and their fleets were cleaned, while the exact legacy fixture identities were intentionally retained for the immutable-proof regression.
- API smoke checks confirmed routing remains disabled without explicit safety approval, unauthenticated route/PTV APIs fail closed, methods are constrained, and responses are not cached.

This confirms the candidate CI only. It does not establish persisted trip start/finish through the browser or physical iPhone acceptance. Browser trip lifecycle writes remain intercepted/simulated; GPS permission/accuracy, stale-location, offline/intermittent-network behavior, authoritative and licensed nationwide truck-restriction coverage, independent routing-safety approval, Production migration reconciliation, Auth hardening, and release/rollback approval remain outstanding. Routing remains disabled. No Production mutation, hosted schema migration, merge, deployment, provider activation, or additional external authority contact occurred. **Not release-ready.**

## Candidate run 46841335901 and follow-up Auth review — 2 December 2026

Commit `9fd81d06f10bcfee02181d9f29f2e40f8cf6260d` completed [run 46841335901](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46841335901) successfully on `test/current-candidate-auth-e2e`; all three jobs (`validate`, `database-integration`, and `auth-integration`) concluded `success`.

A read-only source review of `app/page.js` confirmed handlers for password sign-in, reset-email requests, and recovery-password updates, including the `PASSWORD_RECOVERY` auth event. The live Auth integration covers signed fixture sign-in and authorization but does not currently prove the complete user-facing reset-email/recovery-password flow in Chromium. This remains a specific regression-test gap; leaked-password protection stays disabled until that flow and ordinary sign-in are tested. No Auth setting was changed.

This remains candidate-only CI evidence. Browser lifecycle writes are still intercepted/simulated, physical iPhone/GPS/offline acceptance remains outstanding, nationwide authoritative/licensed truck restriction coverage and independent safety review remain outstanding, and Production migration provenance/release rollback review remain outstanding. Routing remains disabled. No hosted migration, Production mutation, merge, deployment, provider activation, or external authority contact occurred. **Not release-ready.**


## Candidate verification — 6 December 2026 (documentation follow-up)

The documentation follow-up commit based on candidate commit `83cb7668f824c0f613b0c09757772e05dc6a2bf1` completed both newly triggered workflows successfully:

- [Isolated validation run 47625955043](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47625955043): `validate`, `database-integration`, and `auth-integration` all concluded `success`. This includes dependency audit, application/safety/workflow tests, Next.js production build, isolated smoke tests, rollback-only SQL integration against the dedicated Test project, and signed Test Auth plus local HTTP/Chromium integration.
- [Local migration replay run 47625955010](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47625955010): disposable local PostgreSQL restored the schema-only baseline, replayed all tracked migrations, verified resulting schema and migration history, and shut down successfully.

These are isolated candidate checks. The browser trip start/finish writes are still intercepted/simulated; the full persisted browser lifecycle and physical-device acceptance remain open. No hosted Test migration, Production mutation, merge, deployment, or routing activation occurred. **Not release-ready.**

The next engineering gate is a browser lifecycle harness backed by a fully disposable local database/schema that applies the candidate task-based vehicle guard and verifies persisted start/finish state end-to-end. It must not use or mutate the hosted Test or Production schema. If that isolated harness cannot be established safely, retain the existing rollback-only RPC evidence and report the browser persistence gap rather than bypassing the guard.


## Local persisted-trip E2E investigation — 6 December 2026

The first real local Chromium lifecycle attempt failed before trip creation at the trusted registration-review RPC. The local vehicle schema was missing eight fields already queried by the app and referenced by the existing registration/special-equipment security functions: `is_demo`, `routing_vehicle_type`, `height_cm`, `width_cm`, `length_cm`, `axle_count`, `trailer_count`, and `weight_per_axle_kg`. This is a tracked-schema/baseline reconciliation gap, not a browser lifecycle pass.

Candidate-only migration `20261206100000_reconcile_vehicle_routing_profile_schema.sql` now adds those columns and bounds idempotently. Local migration and full-stack workflows were updated to expect 69 migrations and assert all eight fields. The fixture was also corrected to respect the existing insert guard: it now inserts the vehicle without registration evidence, uploads the synthetic PDF to private local Storage, then attaches the document path through an owner-authorized update before invoking the trusted review RPC.

The next local full-stack run is pending as [47631284390](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47631284390). The migration-only run for the same commit was cancelled during rapid successive pushes and will be rerun after the active workflow settles. No hosted Test or Production project was changed. No merge, deployment, provider activation, or release approval occurred.

**Current disposition remains not release-ready.** Full persisted browser start/reload/finish/reload evidence is still outstanding; the new schema migration must first pass isolated replay and then the complete local Chromium lifecycle.


## Legacy driver trigger helper qualification — 6 December 2026

The next real Chromium run reached the actual `start_trip_with_inspection` RPC, which returned PostgreSQL 42883: `function public.has_fleet_role(uuid, text[]) does not exist`. Inspection of the replayed local database established the root cause: the role helper exists as `private.has_fleet_role(uuid, text[])`, and RLS policies correctly use that private helper, but the two legacy trigger functions `public.guard_driver_task_update()` and `public.guard_driver_trip_update()` still call `public.has_fleet_role(...)`. The task-update trigger runs as the start RPC changes the task status, so the stale qualification blocks trip start before a trip row is created.

Candidate-only migration `20261206120000_rebind_driver_update_guards_to_private_role_helper.sql` preserves each full trigger-function definition and changes only the helper's schema qualification. It fails closed unless the private helper exists and exactly two legacy trigger functions are repaired. Local CI now expects 70 migrations and asserts that neither trigger retains the stale public-qualified call. The next full-stack Chromium run must verify the real trip lifecycle again. No hosted Test or Production database was touched; no deployment or merge occurred.


## Persisted-trip browser lifecycle — passed locally, 6 December 2026

The isolated full-stack Chromium run completed successfully on candidate branch commit `ad9f260d2dd687c21a7a7099014a851c6cde05d8`:
- Full local Supabase stack started; approved schema-only baseline restored; all 70 tracked migrations replayed.
- Local Auth and private Storage smoke tests passed.
- Next.js production build and loopback HTTP startup passed.
- Real Chromium UI sign-in passed; the seven-item inspection checklist remained disabled until complete.
- The real `start_trip_with_inspection` RPC succeeded; trip, inspection, task, and vehicle state persisted.
- Active trip remained visible after a full page reload.
- The real `finish_trip` RPC succeeded; completed state persisted and remained correct after another reload.
- Exactly one start RPC and one finish RPC were observed.
- All PostgREST requests were constrained to loopback; fixture cleanup and local stack shutdown completed.

Evidence: [full-stack local persisted-trip browser E2E run 47633762982](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47633762982) and [70-migration isolated replay run 47633763028](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47633763028).

This closes the persisted-trip browser lifecycle gap for the isolated local environment. It does **not** certify nationwide routing restrictions, real-world route safety, production deployment, or hosted Test/Production database state. No hosted database was modified; no merge or deployment occurred. Overall release readiness still requires the remaining release gates in this document.


## Successful persisted-trip lifecycle acceptance — 6 December 2026

The full persisted browser lifecycle gap is now closed for the local acceptance scope. Candidate commit `ad9f260d2dd687c21a7a7099014a851c6cde05d8` completed [full-stack Chromium run 47633762982](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47633762982) successfully. The run bootstrapped a fresh disposable local Supabase stack, restored the pinned schema-only baseline, replayed all 70 tracked migrations, verified the private registration bucket, smoke-tested local Auth and Storage, built Next.js, and passed the real Chromium workflow.

The browser report confirmed real local Auth sign-in, all seven checklist answers required before start, one real UI-triggered `start_trip_with_inspection` call, persisted trip/inspection/task/vehicle state, active-trip persistence across reload, one real UI-triggered `finish_trip` call, completed-state persistence across a second reload, and exactly one start plus one finish RPC. All PostgREST requests remained loopback-only. The disposable local stack was stopped successfully.

[Isolated migration replay 47633763028](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47633763028) also completed successfully, replaying and verifying all 70 tracked migrations on disposable local PostgreSQL.

The two candidate-only fixes included in this evidence are:
- `20261206100000_reconcile_vehicle_routing_profile_schema.sql`: adds the eight vehicle routing-profile columns required by existing application and registration/special-equipment logic.
- `20261206120000_rebind_driver_update_guards_to_private_role_helper.sql`: repairs the two legacy driver-update trigger functions to call the existing `private.has_fleet_role(uuid,text[])` helper rather than a nonexistent `public` helper.

**Updated disposition:** the local persisted-trip browser lifecycle gap is closed. TruckSafe as a whole remains **not release-ready**. Physical iPhone/browser acceptance, real GPS permission and continuity, offline/reconnect behavior, nationwide authoritative truck-restriction data and independent safety review, production schema provenance/reconciliation, and release/rollback approval remain outstanding. Routing remains disabled. No hosted Test or Production migration or mutation, merge, deployment, provider activation, or external authority contact occurred.
