## Follow-up security review — PR #29 candidate head (6 December 2026)

Read-only review was performed against candidate head `185ae2c029451fa7752c2f579177840f09144c80` and the dedicated hosted Test project (project ref is intentionally omitted from this document).

- Candidate CI [run 47682046008](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47682046008) completed successfully.
- Catalog inspection: all 25 public tables have RLS enabled; no public table grants were found for the `anon` role; no public `SECURITY DEFINER` function had EXECUTE for `anon` or `PUBLIC`.
- Test Security Advisor reports 10 public `SECURITY DEFINER` RPCs executable by `authenticated`. Manual function-definition review found pinned empty search paths and explicit `auth.uid()` plus fleet-role/membership/assigned-driver checks as applicable. These are privileged API boundaries and remain intentional; do not remove authenticated EXECUTE solely to silence the generic advisor. Keep reviewing them when RPC bodies or ACLs change.
- Advisor also reports leaked-password protection disabled. It was not toggled because the complete browser password-reset/recovery regression is not yet established and no Auth settings mutation is authorized in this audit. Treat this as a security-hardening release gate; enable after sign-in/reset/recovery tests.
- The info-level RLS-without-policy finding concerns the private idempotency table; it is intentionally private-schema and accessed through guarded definer RPCs, not a public client table policy.
- The Test advisor's findings are not a Production scan and do not establish Production configuration. No Test schema, Auth setting, or Production resource was changed.

Disposition remains **not release-ready**. PR #29 remains Draft/open; routing remains disabled; no merge or deployment occurred.

---

# Review PR verification addendum — 6 December 2026

The clean review snapshot PR [#29](https://github.com/vb6dhjpjf-hub/Trucksafe-fleet-/pull/29) on `release/review-candidate-2026-12` passed all three jobs on current head `3fc31d26ec61a3b36f09788d81b1966dd26806bf` in [isolated validation run 47673574684](https://github.com/vb6dhjpjf-hub/Trucksafe-fleet-/actions/runs/47673574684): `validate`, `database-integration`, and `auth-integration`. The Auth job was enabled for this PR with an exact same-repository head/base branch gate; workflow safety tests were updated to assert that gate. The identical candidate tree passed [local migration replay 47668886401](https://github.com/vb6dhjpjf-hub/Trucksafe-fleet-/actions/runs/47668886401), including all 73 migrations and the local Chromium persisted trip lifecycle. PR #29 remains open and Draft. No merge, deployment, hosted Test schema migration, or Production change occurred. Physical iPhone/GPS/offline acceptance, authoritative restriction data, independent routing safety review, and Production migration reconciliation remain outstanding. Routing remains disabled.

---

# TruckSafe candidate verification — 6 December 2026

## Current result

The candidate branch `test/current-candidate-auth-e2e` has a green isolated verification baseline after fixing the driver task/trip update guards.

- Local schema replay: [run 47643441067](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47643441067) — **success**.
- Application, database, and live Auth validation: [run 47643466097](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47643466097) — **all three jobs succeeded**.

## Verified in CI

- Production dependency audit: 0 reported vulnerabilities.
- Application, safety, and workflow tests: 261 tests passed in the primary suite.
- Next.js production build succeeded.
- Isolated application smoke tests succeeded, including 20 concurrent API smoke requests.
- Rollback-only SQL integration suite passed against the dedicated Test project; disposable Auth fixtures were cleaned.
- Live signed Test Auth and local HTTP authorization passed for owner, fleet manager, dispatcher, safety manager, driver, ambiguous multi-fleet, and unassigned identities.
- Live authorization checks covered invalid tokens, immediate membership revocation, role demotion, forged user-metadata privilege claims, and cross-fleet access denial.
- Local Supabase schema-only baseline restore and all 73 tracked migrations succeeded on a disposable local stack.
- A real Chromium browser signed in as a synthetic driver, navigated to the assigned task, completed the seven-item pre-trip checklist, opened a trip through the real `start_trip_with_inspection` RPC, verified persisted trip/inspection/task/vehicle state, finished the trip through the real `finish_trip` RPC, and verified the persisted completed state.
- The local Supabase stack was stopped after the run.

## Driver guard correction

The failing trigger functions `public.guard_driver_task_update()` and `public.guard_driver_trip_update()` referenced `public.has_fleet_role`, although the helper is intentionally defined in the `private` schema. Migration `20261206130000_fix_driver_update_guard_helper_schema.sql` changes those two references to `private.has_fleet_role` while retaining their existing driver/manager authorization checks and allowed status transitions. The real browser lifecycle E2E passed after this migration was replayed locally.

## Boundaries and remaining release gates

This green result is evidence for the tested candidate code paths only.

- Candidate work remains on `test/current-candidate-auth-e2e`; it has not been merged or deployed.
- No Production database, Auth, Storage, or data was changed.
- No hosted Test schema migration was applied; Test database SQL tests were rollback-only.
- Truck routing remains disabled. No national authoritative Israeli truck-restriction feed, verified freshness/coverage SLA, commercial data rights, or independent road-safety approval has been established.
- The fleet restriction catalogue is not a complete national authority dataset. A successful software test or mapping-provider route must never be described as a certified safe/legal truck route.
- Physical iPhone/device acceptance, GPS accuracy/permission recovery, offline/intermittent-network behavior, operational user acceptance, and final Production migration provenance/reconciliation remain outstanding.
- Review the known Security Advisor warnings for the intentionally privileged trip lifecycle RPCs as a separate release review; do not weaken their authorization model just to silence generic warnings.

## Next recommended work

1. Continue product/security acceptance across the operational modules and mobile layouts.
2. Reconcile migration provenance and produce a separate, reviewed Production migration plan; do not replay the candidate migration chain blindly.
3. Complete authoritative restriction-data sourcing, licensing, coverage/freshness evidence, and independent safety review before considering routing activation.
4. Keep merge, deployment, and Production changes gated behind explicit approval.

**Disposition: isolated candidate validation passed; not approved for Production release or truck navigation.**


## Delivery-proof GPS provenance review — 7 December 2026

Read-only review of the candidate UI, client helper, and SQL RPC contract found:

- Browser geolocation is requested on explicit user action with high accuracy and `maximumAge: 0`. The UI retains a client-generated ISO `capturedAt` and displays it, but the value is not sent to `complete_delivery_document`.
- The RPC accepts only latitude/longitude, normalizes them to six decimal places, and persists them into the immutable proof and document snapshot. There is no server-side capture timestamp, device-reported fix timestamp, horizontal accuracy, server receipt timestamp, or freshness/accuracy verdict.
- Consequently, stored coordinates are useful as optional user-supplied location context, but are not independently verifiable proof of the device's position at delivery time. Client wall-clock metadata alone would not establish trustworthy time.
- Photos/signature storage is private and scoped, and object-reference immutability plus role/assignment checks were reviewed in the current code. Existing Test evidence describes Storage ACL and rollback-only RPC checks; do not overstate it as end-to-end live persisted browser capture.

**Recommended contract before promoting GPS from optional context to evidentiary claim:** introduce versioned RPC fields for client fix timestamp and horizontal accuracy, record server-side receipt time, define explicit freshness/accuracy policy and validation outcome, preserve raw reported values plus server assessment in the immutable snapshot, and test missing/stale/future timestamps, poor accuracy, malformed values, replay/idempotency, clock skew, and no-GPS fallback. Decide whether GPS is merely advisory or a required delivery rule; do not silently make it mandatory. A server receipt timestamp proves receipt time, not GNSS authenticity, so the UI and document must label the evidence accordingly.

No application/RPC schema was changed in this review: safely introducing this contract requires coordinated SQL migration, client compatibility, RPC idempotency comparison/snapshot changes, and tests across callers. No hosted Test schema, Auth setting, or Production resource was modified. PR remains Draft; no merge/deploy occurred.


## Live trip GPS and fleet-map privacy review — 7 December 2026

Read-only review of `app/tasks/page.js`, `app/map/page.js`, `lib/map-location-safety.mjs`, and `lib/road-event-demo.mjs`:

- Driver tracking is explicitly started by the assigned driver, uses browser `watchPosition` with high accuracy and `maximumAge: 0`, validates Israel operating bounds, a device timestamp within the 60-second freshness window (allowing up to 30 seconds future skew), and reported horizontal accuracy no worse than 500 m. Writes are throttled to at most one every 10 seconds and overlap is prevented. Auth/tracking generation guards and logout/identity-change cleanup stop the watcher and clear UI state.
- **The accepted fix timestamp and reported accuracy are not persisted.** The insert stores coordinates, speed and heading; `recorded_at` is the database/server record time. It therefore indicates when the row was recorded, not the exact device fix time or proof of GNSS quality. The 500 m acceptance ceiling is too coarse to present as precise delivery/road-position evidence; the UI reports rounded accuracy but downstream map/history cannot independently validate it.
- The fleet map queries active trips, retrieves up to 3,000 historic points per trip, refreshes current location every 15 seconds, and retains an in-memory history cache only for active trips. It prunes inactive trip cache entries and clears cached history on fleet/auth identity change. Stored history is not automatically deleted by this client behavior; server retention/deletion policy remains a separate governance requirement.
- Map point validation enforces geographic bounds and rejects malformed or >30-second-future server timestamps, but intentionally permits older historical points for route drawing. UI labels stale current markers (2-minute warning / 10-minute alert); do not confuse valid historical geometry with a fresh live position.
- Road-event cards are generated by `getDemoRoadEvents` and explicitly labelled in the page as simulated. One demo record has `verification_state: authoritative`; although the global banner states all events are demo, this field can visually imply real authority. Treat this as a UI semantics defect: demo fixtures should never carry authoritative/verified production semantics, and the card badge should read “הדגמה” regardless of fixture fields.

**Recommended follow-up:** persist server-received time separately from device fix timestamp and reported accuracy; add server validation/assessment fields and explicit retention/visibility policy; define a stricter use-specific accuracy threshold (or show low-accuracy as coarse context only); ensure historical display and live freshness are distinct. Replace the demo event's authoritative status with a neutral demo-only state and hard-code demo badge semantics at the presentation boundary, then test that no fixture can render as authoritative. No source code or database schema was changed in this audit; implementation requires a reviewed coordinated migration/UI/test change. No hosted Test or Production mutation, merge, or deployment occurred.


## Fleet trip/history authorization review — 7 December 2026

Read-only catalog query against the connected dedicated Test project (not Production) inspected active policies and table privileges for `public.trips` and `public.trip_locations`:

- Both tables have RLS enabled. `anon` has no SELECT privilege on either table; `authenticated` does.
- `trips` SELECT policy permits fleet roles owner/fleet_manager/dispatcher/safety_manager through the private role helper, or an active fleet member who is the assigned driver for that trip (driver identity tied to `auth.uid()`).
- `trip_locations` SELECT policy ties rows to their parent trip and permits those same elevated fleet roles or the authenticated user owning the assigned driver identity. It does not grant blanket visibility to all authenticated users or arbitrary cross-fleet trip IDs.
- GPS INSERT policy requires an active trip, the matching assigned driver, active driver record, and fleet membership. No public/anonymous insert/select policy was observed in the policy catalog.

Disposition: **no obvious broad cross-fleet SELECT exposure surfaced in the inspected policy predicates and grants**. This is a static/catalog policy review, not a live adversarial session test with two unrelated fleet accounts; the latter should be added to the isolated auth integration suite (fleet A owner/dispatcher/driver vs fleet B records, plus former-member revocation and unassigned same-fleet user). RLS is enabled but not FORCE RLS; table-owner/service-role behavior remains privileged and must not be used as an end-user authorization path. No ACL/policy/schema change was made, and no Production resource was queried or altered.
