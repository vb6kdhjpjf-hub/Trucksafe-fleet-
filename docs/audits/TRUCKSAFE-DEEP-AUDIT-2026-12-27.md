# TruckSafe deep audit — 2026-12-27

## Scope and evidence boundary

This is a living audit, not a declaration that the product is production-ready. The current review is against the PR #70 review/Preview code line `fix/trip-history-full-dossier-2026-12-27` and the Supabase **Test** project `yxxrgblpqzhnnyojbwcr`. Production was not queried or changed.

Evidence gathered so far:
- Repository inventory: 422 tracked tree entries at the initial baseline; the current PR branch now contains 126 Supabase migration files and 125 existing test files before audit-added contract tests.
- Supabase Test migration history: 136 applied versions. Compared by exact version ID with the current PR branch's 126 migration files, only 45 version IDs match exactly; 34 additional applied migrations have a same-name file with a different version ID; 57 applied migration names are absent from the current branch, and 47 current-branch migration names are not recorded in Test. Same-name matches are not proof of identical SQL content. A cross-branch scan of the current PR, release, product, task-edit and compliance branches still found 90 of 136 applied Test versions with no matching file in any scanned branch (the 136-file compliance branch matched only 46). This is a confirmed migration-history divergence, not yet an object-by-object schema diff.
- Supabase Test: 59 public tables; all 59 have RLS enabled.
- Storage: all four buckets are private, with per-bucket MIME and size limits (5–10 MiB); object policies scope uploads/reads/deletes by fleet, role or assigned driver, and referenced objects cannot be deleted. No public storage bucket was found.
- The four RLS-enabled tables with no policies are internal staging/idempotency/request-binding tables. Direct anon/authenticated SELECT and INSERT grants were checked and are absent for the three public request/staging tables.
- Security advisor: leaked-password protection is disabled.
- Security advisor: 42 SECURITY DEFINER public RPC signatures are executable by authenticated users. 41 function bodies contain visible auth/role guards. The remaining `complete_delivery_document` overload is a compatibility wrapper that delegates to the guarded overload; both deny anon execution. This still needs a formal RPC permission regression test.
- Performance advisor: 49 foreign keys have no covering index and 49 indexes are currently reported unused. The unused-index result is not a removal instruction: the Test project has low traffic. Review against query plans and realistic load before changing indexes.
- The current UI inventory includes fleet dashboard, drivers, tasks/trips, history, live map, daily report/work plans, shipments/delivery proofs, customers, pricing, work orders, trip costs, fuel, maintenance, incidents, vehicle usage, special equipment and import preview.

## Findings and work started

### P0 — Supabase Test migration history diverges from the reviewed branch
**Confirmed release blocker.** The current PR branch contains 126 migration files, while Supabase Test records 136 applied versions. Only 45 version IDs match exactly; 34 additional applied migrations have a same-name file under a different version ID; 57 applied migration names are absent from this branch, and 47 branch migration names are not recorded in Test. A scan of five other current branches still finds only 46 exact version matches in the 136-file compliance branch. Same-name matches are not proof that the SQL is identical. The project may contain equivalent changes under different historical migration IDs or deleted historical files recoverable from Git history/backups, but that has not been proven.

**Required action:** freeze migration execution; reconstruct the complete applied migration lineage from the source branches/backups; compare actual Test schema objects, constraints, policies, functions, triggers, storage policies and grants against the reviewed branch; produce a reconciled baseline and a forward-only migration plan. Do not reset the Test database, delete migration history, mark migrations as applied, or replay the 80 files blindly. Production must remain untouched.

### P0 — Trip history did not open a trip dossier
**Confirmed defect.** A history row was a static article; only the GPS button had an action. The page did not load the trip's linked shipment, proof, delivery-note, cost, inspection or incident record.

**Change in PR #70:** a separate full-dossier action now follows the verified relationship `trips.daily_work_plan_id → daily_work_plans → daily_work_stops → daily_work_stop_shipment_stops → shipment_stops/shipments`; it loads cargo quantities, proof metadata, delivery-note metadata, trip costs, inspections and incidents; private proof files are exposed only through 5-minute signed URLs; GPS expansion stays separate. A second review found the dossier initially showed only delivery-note metadata and line count, not the immutable document snapshot itself. The branch now renders issuer/customer/stop details, snapshot cargo quantities and pallet exchange, proof metadata, signature/photo previews, and has a print stylesheet. Contract tests were extended. Latest CI is running against the newest commit; the previously successful CI was for an earlier commit. A fresh Preview build and iPhone acceptance are still required.

### P2 — Differentiating fleet services discussed for TruckSafe are not integrated yet
The current build does not show verified live police/traffic incident feeds, truck-stop/rest-area/restaurant/fuel POIs along a truck-safe route, fuel-card imports or fuel-station discount/benefit partnerships. It also has no dedicated bus/coach operating profile or driver qualification-certificate print workflow. These are product roadmap items, not existing capabilities; each needs a data/provider contract, source freshness and commercial/legal review before it is advertised.

### P1 — Additional tenant-state and retry hardening added in PR #70
The current PR also adds request-generation guards to customer, work-order, daily-work, maintenance, trip-cost, fuel, vehicle-usage, delivery-acceptance and trip-history reads. Work-order create attempts are cleared on account changes; customer and work-order mutations now avoid writing stale responses into a newly selected tenant. Vehicle-usage and delivery-acceptance retry keys are stable for unchanged pending submissions. The trip dossier now includes immutable shipment-stop, daily-run, delivery-note and cost audit events, plus an explicitly approximate GPS distance summary that warns about long tracking gaps and the 3,000-point cap. These code changes still require the current full CI run and Preview acceptance.

### P1 — Safety incident evidence and road restriction writes now recover safely
The incident form previously used a random photo path and deleted the photo on any insert error. If the incident row had committed but the response was lost, this could leave a saved incident with its evidence deleted. PR #70 now uses a stable incident UUID and stable photo path, fingerprints the selected image, reuses the request ID across retries, accepts only a duplicate upload for the same path, verifies ambiguous database writes by reading the incident back, and never deletes a possibly referenced photo after an uncertain save. Incident list and signed-photo reads are bounded; individual photo URL failures no longer break the whole list.

Manual road restriction creation previously inserted with a database-generated ID and had no retry protection. PR #70 now uses a stable session request ID, verifies ambiguous writes by read-back, bounds list/save/review operations and invalidates stale reads after account changes. Status toggles set an explicit target value rather than applying a blind inverse.

### P1 — Task and vehicle creation now recover from ambiguous insert responses
The task form previously inserted with a database-generated ID, so a committed insert followed by a lost response could create a second task on retry. PR #70 now persists a stable request UUID in session storage, scoped by fleet and user, reuses it for an unchanged form, verifies a duplicate primary-key response by read-back, prevents rapid double-submit and distinguishes a saved task from a failed list refresh. This is session/device scoped; a server-side request-binding RPC would be stronger for cross-device recovery.

The dashboard vehicle form previously inserted without a stable request ID and had no try/finally recovery. PR #70 now uses a stable session request UUID, verifies ambiguous duplicate outcomes by ID or the fleet's unique registration number, prevents rapid double-submit, bounds the write and ignores stale account responses. The database's fleet-scoped unique registration index remains the final duplicate barrier.

### P1 — Non-idempotent legacy create overloads are blocked in the release candidate
PR #70 adds `20261227130000_revoke_legacy_non_idempotent_create_rpcs.sql` to revoke direct client execution of the old no-key overloads for daily plans, shipments and trip costs. Current UI paths use idempotency-key overloads. The customer idempotency migration also revokes direct legacy customer/site RPCs. These are authored migrations only; Test application remains blocked on migration-ledger reconciliation.

### P1 — Supabase advisor findings: distinguish intended hardening from the remaining auth setting
The Test project reports 42 authenticated-executable `SECURITY DEFINER` routines. Inspection found all use an empty `search_path` and explicit fleet-role/member or driver checks; the older 14-argument `complete_delivery_document` overload is only a wrapper delegating to the newer checked overload. The four RLS-enabled tables with no policies are backend-only idempotency/staging tables, intentionally inaccessible to direct clients. These are generic advisor warnings, not proof of an exploitable bypass. The remaining actionable security setting is **Leaked Password Protection disabled** in Supabase Auth; enable it before a production pilot. Do not open client policies on the backend-only tables.

### P2 — Price-list draft creation still lacks request idempotency
The price-list UI has an in-flight guard and post-save refresh recovery, and unique indexes protect customer-specific names and active base-list names. However, non-default inactive base-list drafts do not have a server-side request key or equivalent unique identity, so an ambiguous create response could leave duplicate drafts. Add a private request-binding wrapper before high-volume commercial use.

### P2 — Database index hygiene needs a controlled pass
The Test advisor reports 49 foreign keys without covering indexes and 48 indexes not yet used. Missing FK indexes can hurt delete/update joins and larger-fleet queries; unused indexes may simply reflect the tiny Test dataset. Add indexes for hot tenant-scoped joins after query-plan review, and do not drop unused indexes based only on Test telemetry.

### P1 — Customer/site idempotency migration is authored but not yet applied to Test
The current Supabase Test schema still exposes only the non-idempotent `create_customer` and `create_customer_site` routines. PR #70 now adds `20261227120000_customer_write_idempotency.sql`, private request bindings, actor/payload fingerprint checks, and idempotent customer/site RPCs; the UI uses stable request IDs. This is the correct direction, but Preview customer creation will fail until the migration is safely applied. Because migration history is divergent, do not apply it ad hoc; first reconcile the Test migration ledger, then apply and verify the migration in Test.

### P1 — Several high-volume screens still silently cap records
The report page loads at most 500 trips, 500 maintenance records and 500 incidents over a 365-day window, and calculates trip distance with a separate GPS query capped at 3,000 points per trip. The shipments page loads only 100 shipments and 100 delivery notes. The fuel page loads 250 entries. The trip-cost page loads 250 trips, 500 cost entries and 2,000 allocations. These limits can silently produce incomplete totals and missing operational history for a 200+ vehicle carrier.

**Required action:** server-side cursor pagination for detail lists; aggregate RPCs/materialized views for dashboard and report totals; explicit truncation warnings until pagination is complete; export jobs that cover the entire selected date range. Do not present capped results as complete company totals.

### P1 — Fleet map refresh is not yet optimized for large fleets
The map polls every 15 seconds and performs per-active-trip location/driver/vehicle lookups. Cached history reduces repeated history reads, but the current approach still scales query count with active trucks. Replace this with a tenant-scoped latest-location query/RPC and a bounded route-history endpoint, or a carefully designed Realtime subscription, before a large-fleet pilot.

### P1 — Delivery acceptance had no account-switch guard or stable retry key; patched in PR #70
The driver delivery-acceptance screen previously had no auth-state subscription, request generation guard or stable event key across retries. It now clears private state on account changes, ignores stale reads/writes, removes drafts for completed stops, reuses the same event key for an unchanged retry payload, and bounds network waits. The corresponding contract tests were added; CI and Preview validation are still pending.

### P1 — Trip records do not preserve an immutable dispatch-time snapshot
The `trips` table stores driver/vehicle IDs, status, addresses, timestamps and start/end coordinates, but no immutable snapshot of the driver's displayed identity/licence class, vehicle registration and physical dimensions, assigned trailers, shipment/customer/stop details, or route provider/restriction version. The dossier currently joins current master records. If a driver name, vehicle registration, customer, shipment line or plan is edited later, the historical dossier can display the new value rather than the exact value that applied when the trip ran.

**Required action:** create a versioned, write-once dispatch snapshot at trip start (including driver/vehicle/trailer and shipment/stop payloads, weight/dimensions, route plan/provider/restriction dataset version, and a hash). Preserve the original snapshot through completion and expose later amendments as separate audit events. This is essential for defensible enterprise and regulatory history.

### P1 — Trip history is capped and not searchable
The history page now loads 100 trips at a time using a stable `(started_at,id)` cursor and offers a 'load previous 100' action; it no longer silently stops at the first 100. Date range, driver/vehicle/customer filters, and fleet-wide export remain missing and are still required for large-carrier audit workflows.

**Required action:** add stable cursor pagination, date/driver/vehicle/customer filters, explicit empty/loading states and an authorized export path. Preserve tenant filters and deterministic sort keys; avoid offset pagination on a large live table.

### P1 — Trip records do not preserve an immutable start-of-trip compliance snapshot
The dossier can show the current driver and vehicle records, but `trips` does not preserve the driver-license/endorsement state, vehicle and trailer geometry/weight profile, inspection result, route-provider response, planned route geometry, restriction-source/version set, or the eligibility decision as they existed when the trip began. Current records can later be edited, so they are not historical evidence. Add an immutable start snapshot and append-only trip events before claiming a legally defensible audit trail.

### P1 — Task-based trips do not have a verified shipment association
**Confirmed data-model limitation in Test.** The current `trips` table has `task_id` and `daily_work_plan_id`, but no direct shipment association. The latest completed Test trip is task-linked and has no daily-work plan; it has no shipment stops, linked shipments, delivery proofs or delivery notes. The database contains shipment records, but they cannot safely be attributed to this trip by matching only driver, vehicle or date.

**Change in PR #70:** the dossier clearly states when no shipment is linked and does not guess. The daily-work-plan path does retrieve multi-customer shipments and stop-level proofs. A future schema change is needed if task-based trips must also contain one or more shipments; choose an audited trip-to-shipment-stop association after migration history is reconciled. The current Test data is not mutated.

### P1 — Account-switch isolation across operational screens
**Confirmed weakness in current UI code.** The price-list screen did not clear all tenant data on account switch. Several other operational screens cleared primary lists but left form/selection/action state behind and relied only on client-side route navigation.

**Change in PR #70:** clear tenant-specific data and active forms on account switch in customers, price lists, trip costs, vehicle usage, work orders and fuel; force a fresh workspace load; add auth-generation guards to price-list reads/writes; add contract tests. Latest CI is pending for the newest commit.

### P1 — Important feature branches are still unintegrated
The release candidate still has a dependency stack of open PRs:
- #57 authentication/workspace loading timeouts and #58 safe task editing are open against the release candidate; their recorded CI checks are green, but neither is merged.
- #59–#66 contain the compliance document center, trailer management, non-expiring document review, compliance indexes, proactive alerts, document-integrity hardening and mobile/network resilience. These are stacked on one another; their current checks mostly show only Vercel feedback status, not the full CI/build suite.
- #67 is marked dirty / not mergeable. #68 is a separate Turnstile retry/diagnostics PR directly against the release candidate; its recorded CI checks are green.
- The current review branch does not contain the `/documents` or `/trailers` pages from #59, so those features are not part of the currently tested UI.

**Required action:** review the stack in dependency order, create one integration candidate, run the full test/build suite on the combined result, verify all associated migrations against the hosted Test schema ledger, then perform iPhone acceptance. Do not merge individual dependent PRs out of order.

### P1 — Compliance and trailer screens had an account-switch data-retention gap; patch is in the compliance stack
The stacked compliance PR #66 originally loaded private document/trailer state once and did not subscribe to `onAuthStateChange`; a late request could repopulate the previous fleet's screen after an account switch. The compliance branch now clears the workspace, increments request generations, guards stale reads/writes/signed URLs, adds mobile load timeouts, and tightens trailer integer/dimension validation. A forward-only RLS migration also fixes the tautological driver-fleet predicate and hides archived document metadata from drivers. These changes are in `fix/compliance-document-center-resilience-2026-12-24`; full CI was just enabled for the stacked compliance branches and is still pending. The RLS migration has not been applied to the hosted Test project because migration history is divergent.

### P1 — Driver qualification and vehicle/trailer legality are not fully enforced
The task pre-trip UI explicitly warns that it does not verify the driver's legal license class or the legal compatibility between driver, vehicle and trailer. The active-trip database gate currently requires a non-empty license class and a verified current driver-license document, but it does not map that class to the selected vehicle's legal weight class; driver permit and medical-certificate evidence are not required by the gate. A professional fleet workflow also needs verified license categories, endorsements, vehicle weight class, trailer combinations and evidence validity. Do not treat a completed checklist as proof of legal qualification.

### P1 — Compliance documents and trailer management are not in the current review candidate
The current branch has no `/documents` or `/trailers` page. The relevant functionality is in open, stacked PRs #59–#66; those branches must be reviewed and integrated in dependency order, with their migrations reconciled against the Test migration ledger. PR #70 already contains the code changes from the separate Turnstile and mobile-navigation PRs #68 and #69, so those overlapping PRs should not be merged independently without reconciling their commits.


### P1 — GPS tracking is foreground browser tracking, not guaranteed background tracking
The driver workflow uses browser `navigator.geolocation.watchPosition` and writes a point no more frequently than every 10 seconds while the page is active. This is not a guarantee of continuous tracking when an iPhone locks, Safari is backgrounded, the browser is suspended, or connectivity is lost. A native driver app or a supported managed background-location implementation, with explicit driver consent and battery/privacy controls, is required before promising always-on fleet tracking.

### P1 — Trailer records are not yet used to calculate a safe truck-and-trailer route
The compliance stack captures trailer dimensions, weights, axle count, legal dates and verified documents. The trip-start database gate checks the assigned trailer count and required evidence. However, the route profile helper intentionally returns no route profile whenever `trailer_count > 0`; the route API does not yet build a combined tractor/trailer geometry and weight profile from the `trailers` table. This is fail-closed and avoids sending a tractor-only profile, but means trailer route planning is not available yet.

### P1 — Special-equipment evidence needed bounded upload/review and save-state handling
The special-equipment profile correctly separates travel dimensions from working dimensions, requires manufacturer charts for crane/platform/pump profiles, blocks demo vehicles, and keeps unreviewed equipment out of safe routing. The page previously had unbounded auth/workspace/data/signed-URL calls and could report a committed upsert as failed if the follow-up refresh failed. The current branch adds bounded waits, duplicate action guards, upload/review timeouts and explicit saved-but-refresh-failed feedback.

**Remaining:** evidence content-signature validation is still client-side and therefore bypassable; upload intent/actual MIME scanning must be server-side before enterprise use. Verify that every private storage delete policy protects both lifting-chart and operating-manual references, not only vehicle-registration documents.

### P1 — Driver management needed retry protection and Preview-safe recovery URLs
The driver page previously had unbounded session/workspace/list requests and direct create/update calls without a stable client ID. A lost create response could create a second driver; a successful save followed by a failed refresh could be shown as a failed save. Recovery emails also used a hardcoded Vercel hostname, which could send a Preview tester to the wrong environment. The current branch adds bounded waits, stable UUID retry verification, a save lock, bounded off-duty eligibility checks, and uses the current app origin for recovery redirects.

**Remaining:** confirm every Preview origin is present in Supabase Auth's redirect allow-list; driver list pagination/search is missing; driver licence classes remain free text and are not matched to truck/trailer legality (see next finding).

### P1 — Daily-work dispatch and load operations needed bounded retries
The daily-work workflow already uses a persistent idempotency key for plan creation, a single transaction for plan/stops, role-scoped operations, expected load revision checks, and audit-reasoned attach/detach/skip actions. The page had unbounded auth/workspace/data loads and unbounded RPC calls; a successful mutation followed by a failed refresh could be reported as a failed operation. The current branch adds bounded waits for plan creation, shipment-stop assignment, trip start, skip, activation and load-measurement operations, and truthful saved-but-refresh-failed messages.

**Remaining:** dispatch still uses free-text driver licence class and the existing helper only checks active status/expiry. The pre-trip checklist is a manual attestation and does not replace a vehicle/driver legal-qualification check or a verified weighbridge integration. Background GPS continuity and route safety restrictions remain separate blockers.

### P1 — Driver licence class is recorded but not matched to the actual truck/trailer combination
The current eligibility helper checks that a driver is active and has a valid expiry date; it explicitly does not check the physical licence class. The trip-start trigger requires a non-empty `license_class` and a verified licence document, but does not compare the licence to vehicle gross weight or attached trailer weight. This is not sufficient for legal dispatch.

The Ministry of Transport's current category guide states that C1 covers commercial/work vehicles above 3.5t up to 12t and a trailer up to 3.5t; C covers vehicles above 12t and a trailer up to 3.5t; C+E covers commercial/work vehicles above 3.5t with a trailer or semi-trailer. The official guide also notes a grandfathered C1 entitlement up to 14.999t in Israel for licences issued before 31.12.2006. <https://www.gov.il/he/pages/driving_licence_categories>

**Required action:** replace free-text-only class capture with normalized licence categories, capture original issue date and relevant endorsements/permit restrictions, link the verified document, and compare driver entitlement against the actual vehicle and every assigned trailer before assignment and trip start. Handle grandfathered entitlements explicitly; unknown issue date or unknown combination must not be silently treated as compliant. This requires a forward-only schema migration after migration-history reconciliation.

### Release/Preview provider configuration gate
A read-only Vercel environment inventory shows the PTV key and catalog-probe token are scoped to the feature branch `feat/ptv-safe-integration-v1`, while `TRUCK_ROUTING_ENABLED` and `TRUCK_ROUTING_PROVIDER` are scoped to `feat/truck-vehicle-routing-profile`. Those settings are not present on the current release/Preview branch. HERE approval/key settings are likewise scoped separately, with a production HERE key but no matching release Preview approval. Therefore the release Preview cannot be treated as a live truck-routing acceptance environment; the API should remain fail-closed until the provider configuration and usage authorization are explicitly approved for the target Preview branch. No routing credentials or provider gates were changed during this audit.

### P1 — Truck-safe routing is deliberately blocked until restriction coverage is proven
The server route handler returns a blocked response when national/current road-restriction coverage is not ready, and it refuses to fall back to ordinary-car routing. The UI also warns that the restriction dataset may not include every official Israeli restriction and cannot prove exact lane/direction matching. This fail-closed behavior is correct, but it means the full truck-safe routing product is not yet operationally ready. Required work includes authoritative nationwide sources, freshness/coverage monitoring, lane/direction validation, trailer/special-equipment cases and route revalidation.

### P1 — Preview environment variables are branch-scoped
The first manual Preview deployment for this audit returned the app shell but reported Supabase as unconfigured. The cause was confirmed: the Supabase Test URL/key and Turnstile public settings were scoped only to the previous Preview branch, not the new audit branch.

**Change:** created the same four variables on the audit branch only, with target `preview`, copied from the previously validated Test Preview configuration. Turnstile remains required. No Production environment variable was read or changed. A fresh Preview deployment is building and must be checked for database connectivity and CAPTCHA before iPhone testing.

### P1 — Fuel ledger is not yet a complete auditable accounting workflow
The current ledger uses full-to-full efficiency calculations and data-quality labels, which is a strong base. It still shows only the latest 250 fuel entries, has no receipt upload despite a `receipt_path` column, has no append-only correction/void ledger, and has no direct trip foreign key or automated trip-to-customer fuel-cost allocation. It also has no fuel-card/provider import or station-benefit reconciliation. A private receipt bucket, signed-URL access, immutable adjustment events, pagination, and a single source-of-truth allocation model are required. Do not count a manual fuel cost in `trip_cost_entries` and a fuel-ledger estimate for the same trip twice.

**Change in PR #70:** fuel entry submission now uses a stable client-generated row ID to recognize a retry after a lost response, prevents rapid double-submit, and guards stale tenant requests. This does not yet provide idempotency across a full browser reload; a database idempotency binding is the stronger final design.

### P1 — Trip-cost entry previously excluded task-origin trips
The trip-cost page originally loaded only trips with `daily_work_plan_id`, so task-origin trips could not receive general trip expenses. PR #70 now includes active/completed task trips, guards tenant state, and reuses idempotency keys for requests. Customer allocation is disabled when a task trip has no linked shipments, rather than offering a button that must fail. This remains pending CI and Preview acceptance.

### P1 — Enterprise migration is not yet a one-action migration
The import screen is explicitly a read-only CSV preview. It does not commit imports and the current field map covers drivers and vehicles only. The documented enterprise target (200+ vehicles, customer/job/trip/delivery/fuel/cost/maintenance/compliance/document data, staging, chunking, resume, idempotency, reconciliation, delta sync, cutover and rollback) is not yet delivered end-to-end. Do not market this as one-click migration yet.

### P1 — Fuel ledger is a useful foundation, not a complete fuel product
The current page supports manual fuel/energy entry and full-to-full efficiency reporting. The UI explicitly says receipt upload, editing and deletion are not enabled and no payment details/files are stored. Provider/fuel-card integrations, receipt capture/OCR, odometer anomaly review, driver reconciliation and verified discount/benefit redemption remain future work.

### P2 — Driver invitation Edge Function needs abuse and recovery hardening
The active `invite-driver` Edge Function verifies JWT, resolves the caller, checks owner/fleet-manager role, requires an active unlinked driver, uses the server-only service-role key, and compensates for failed membership/driver linking. This is a good authorization baseline. Remaining gaps: wildcard CORS, no explicit request-body size limit, no per-user/fleet/email rate limit or idempotency key, and no durable invitation audit event. Cleanup errors after a partially completed invite are not checked. Add bounded input parsing, origin allow-listing as defense in depth, throttling/idempotency, and auditable compensation before large-scale rollout.

### P2 — Compliance-document RLS predicate needs a defensive correction
The Test `fleet_compliance_documents_read_scoped` policy contains the tautology `d.fleet_id = d.fleet_id` in its assigned-driver branch instead of explicitly matching the document's fleet. A composite foreign key `(fleet_id, driver_id) → drivers(fleet_id, id)` currently prevents a mismatched driver/document fleet pair, so this is not evidence of a cross-tenant exposure by itself. Still, the predicate should explicitly compare the driver row's fleet to the document fleet. PR #66's current branch now contains a forward-only migration `20261227100000_harden_compliance_document_driver_read_policy.sql` that adds this explicit comparison, hides archived documents from driver self-read, and requires fleet membership. This migration is not yet recorded as applied in Supabase Test and must be applied only after the compliance PR stack's migration lineage is reconciled; do not patch the hosted Test schema ad hoc.

### P1 — Current reports are operational summaries, not a true Profit OS
The current reports page aggregates trip duration/distance, maintenance cost and incidents. It does not yet reconcile trip cost allocations, fuel consumption, unassigned kilometres, driver labour, tolls, customer revenue, invoices/payments or contribution margin by customer, job, vehicle and period. The database has parts of this model (trip cost entries/allocations, full-to-full fuel efficiency, unassigned mileage, customer pricing/work orders), but the reports page does not connect them into audited actual-versus-estimated profitability.

**Required action:** build a reconciled Profit OS report model with per-trip/per-customer revenue and allocated cost, fuel confidence, empty kilometres, maintenance/tyres/tolls/labour, taxes/currency, and explicit actual/estimated/missing-data labels. Do not show a single “profit” number until the source coverage and allocation rules are complete.

### P2 — Daily report needed bounded auth and source reads
The daily report correctly uses the Israel calendar day range and separates trips by start time, incidents by report time, and maintenance by creation time. It previously had unbounded session/workspace/three-table reads; the current branch adds 10–15 second bounds and a recoverable error state for timeouts.

### P1 — Reports and fleet map still have fleet-scale query amplification
The dashboard home page was optimized to use the latest-location RPC. PR #70 now also replaces the reports page's per-trip GPS N+1 queries with one fleet-scoped `get_trip_distance_summaries` RPC, adds bounded auth/workspace/source-query waits, and explicitly labels distance as a GPS estimate rather than road or odometer distance. The dedicated map now uses the same fleet-scoped latest-location RPC for latest points and driver/vehicle labels, and bounds auth/workspace/active-trip/history loads. It still performs one initial history query of up to 3,000 points per active trip; the result is cached for 15-second polling, so latest-point refresh no longer repeats those history queries. The report distance RPC still does not expose GPS gap/outlier quality metrics, and reports remain capped at 500 trips.

**Required action:** replace the map's initial per-trip history queries with a bounded server-side batch/decimation RPC; extend the report distance summary with gap/outlier quality metrics and stable server-side pagination/date filters; expose GPS gaps/outliers/truncation. Do not present raw GPS sums as authoritative odometer distance. This needs a disposable Test migration and load tests with 200–2,000 vehicles and realistic trip/GPS volume.

### P2 — Dashboard live-location reads were N+1 queries
The dashboard originally loaded active trips and then issued one latest-GPS query per trip, both at initial load and on refresh. The database already has a fleet-scoped `get_latest_trip_locations` RPC backed by the `(trip_id, recorded_at DESC)` index. PR #58 now uses that RPC for both initial and refresh reads, returning driver and vehicle labels in one call. Automated contract coverage was added; actual mobile freshness and role-scope behavior still require Preview acceptance.

### P1 — Shipment workspace needed bounded data loading
The shipment page already uses a server-side idempotent creation RPC, a persistent request key in browser storage, and per-attempt locks for delivery proofs. However, workspace resolution and the 11-query shipment/stop/document bundle were unbounded, and a successful create followed by a failed refresh could leave the result unclear. PR #70 now bounds authentication/workspace/list/create calls and distinguishes a saved shipment from a failed refresh. Other shipment mutations (proof recording, stop completion, reassignment, issuer settings) still need a full retry/timeout review and device acceptance.

### P1 — Customer master had retry, edit and archive gaps
The customer master uses tenant-scoped RLS and SECURITY DEFINER RPCs, and the shipment workflow snapshots customer identity. However, customer and site creation previously had no server-side idempotency key; a lost response could create duplicate records. The page also loaded customers/sites without bounded waits and reported a successful create as failed if the follow-up refresh failed. PR #70 now adds a private idempotency table plus customer/site idempotent RPCs, stable client request IDs, bounded reads/writes and truthful post-save refresh feedback. It also revokes direct authenticated execution of the legacy non-idempotent customer/site creation RPCs, while retaining them for internal SECURITY DEFINER use.

**Remaining:** the customer page currently loads active customers/sites without pagination/search and does not expose edit/archive/restore workflows, even though corresponding database RPCs exist. The new idempotency migration is not yet applied to Supabase Test and must wait for migration reconciliation.

### P2 — Non-distribution mileage ledger needed bounded waits
The non-distribution mileage ledger already uses a server-side idempotency key for create, restricts access to fleet owners/managers, and requires monotonic odometer values and a reasoned void. The page had unbounded auth/workspace/list/create/void calls and could misreport a successful void if the refresh failed. The current branch adds bounded waits and a truthful persisted-but-refresh-failed message.

### P1 — Maintenance record and financial writes needed a safer two-step recovery path
The maintenance page separates operational maintenance records from finance-only actual/planned cost records, and the financial RPC already uses an idempotency key. The original maintenance-record insert had no stable request ID; if its response was lost after commit, retry could create a duplicate. A financial RPC timeout could also leave the maintenance form open and encourage a duplicate maintenance record. PR #70 now gives maintenance record creation a stable UUID and read-back verification, bounds authentication/workspace/data/financial calls, closes the maintenance form once the operational record is committed, and leaves a distinct retry action for the financial entry.

### P1 — Fuel ledger is fleet-level, not yet trip-reconciled
The fuel ledger has owner/fleet-manager-only RLS, bounded list sizes (250 entries/100 efficiency periods), immutable read/insert-only records, positive-volume and price limits, full/partial tank classification, and a stable request UUID with duplicate-retry verification. The full-to-full efficiency model preserves empty intervals and flags unclassified fills/out-of-range odometer readings. The fuel page now has bounded authentication, workspace, read and write waits.

**Remaining:** `fuel_entries` has no `trip_id`, and no per-trip fuel allocation/reconciliation model exists. The UI also does not capture receipts, fuel-card/provider transactions, station discounts or price agreements. Odometer chronology is not rejected at entry; anomalies are surfaced by the efficiency data-quality model instead. The fuel ledger must be linked to the trip/route cost model before promising per-trip profitability or accurate fuel cost per customer.

### P1 — Task management needed duplicate-submit and post-save recovery protection
The task editor already rechecks task status and linked trips immediately before updating, and its database update is conditional on the task still being `pending` or `assigned`, which protects against a concurrent trip start. The original save flow could nevertheless report “save failed” after the database had committed if the subsequent list refresh failed; for new tasks this could prompt a duplicate insert. PR #58 now adds an in-flight guard, distinguishes committed saves from refresh failures, and bounds authentication, workspace, task, trip, vehicle, driver and inspection loading.

### P1 — Trailer management needed bounded loading and safe retry behavior
The trailer screen originally had no timeout for session, workspace or data loading, so an iPhone could remain on an indefinite loading state. Its save path also treated a successful database write followed by a failed refresh as a failed save, which could encourage a duplicate retry. PR #66 now adds bounded waits, a duplicate-submit guard, a 32-character registration limit and a truthful “saved, refresh failed” result.

**Remaining:** real-device validation of timeout/retry states and server-side checks for all trailer fields remain required. Trailer weight/dimension completeness is enforced by the trip eligibility gate, but the management UI still permits incomplete draft records so they can be completed later.

### P0 — Supabase Test trip-compliance trigger differs from the reviewed migration
A direct read-only comparison of the live Test function `public.enforce_trip_compliance_documents()` against the compliance branch migration `20261224140000_enforce_verified_documents_for_active_trips.sql` found that the live Test function is missing the explicit `vehicle.status IN ('available','assigned')` guard present in the branch source. The task-start and daily-work-start SECURITY DEFINER RPCs independently enforce vehicle availability, and the `trips` table has no direct authenticated INSERT RLS policy, so this comparison alone does not demonstrate a current client bypass. It does prove that the hosted Test function body is not the same as the reviewed source migration. This must be reconciled before release, and a regression test should cover unavailable vehicle status through both start RPCs and the underlying trigger.

### P1 — Compliance document center needs a visible audit trail and complete expiry coverage
The compliance schema has an append-only audit table and trigger for upload, review, rejection, archive and metadata changes. The UI previously claimed that approvals and archiving were logged but did not display the log. PR #66 now adds a manager-only view of the latest 50 events. It also adds duplicate-upload protection and checks ambiguous insert outcomes before deleting a just-uploaded object, so a network timeout after a committed insert does not accidentally remove a valid file. Driver permit and medical-certificate expiry alerts are now included when those records exist, and list expiry uses the Israel calendar date consistently.

**Remaining:** archived documents are hidden from the active list with no archive browser or restore action; audit pagination/filtering is not implemented; file MIME is still client metadata rather than server-side magic-byte verification; document list/audit queries are not yet paginated for very large fleets. Validate the updated flow on iPhone and verify cleanup behavior against the private storage policy before release.

### P0 — Enterprise migration is still a preview-only CSV checker, not a working migration system
The current `/imports` page supports only driver and vehicle CSV parsing, column mapping, local validation, duplicate preflight and rejected-row export. It explicitly performs no server upload, no persistence and no commit. The existing `enterprise_import_*` tables are marked test-only and read-only; the repository's own implementation/API/commit documents explicitly state that no upload endpoint, storage bucket, worker, or mutation RPC exists. There is no completed migration of customers, shipments, trips, delivery documents, fuel, expenses, maintenance, invoices or payments, and no ERP/API connector, delta sync, durable chunk worker, reconciliation report or cutover/rollback path.

**This is a launch blocker for the promised 200–2,000+ vehicle enterprise onboarding proposition.** The design documents are a useful foundation, but the product must not be marketed as supporting one-click enterprise migration until the secure upload, validation, idempotent staged commit, cross-tenant tests, reconciliation, delta sync and rollback workflow is implemented and tested.

### P0 — Open feature PRs are stacked on moving bases and are not yet one tested release candidate
PR #58 (task editing and dashboard loading) is based directly on `release/review-candidate-2026-12`. PRs #59–#66 form a dependency stack whose base chain begins at the task-edit branch; PR #66's Preview currently builds commit `a83c843`, which does not contain the latest task-branch hardening commits. PR #70 (trip dossier) is a separate PR directly against the release candidate. Therefore the individual green CI/Preview results do not yet prove that the combined feature set builds or works together.

**Required action:** refresh the compliance stack against the latest PR #58 base in dependency order, then build a single non-production integration Preview containing the selected stack plus PR #70. Do not merge these PRs into the release candidate or Production as part of this audit without separate explicit release authorization.

### P1 — Security configuration
Leaked-password protection is disabled in Supabase Test. Enable and verify it in Test before Production readiness. Do not change Production settings as part of this audit.

The 42 SECURITY DEFINER warnings require review by RPC, not blanket revocation. Current inspection shows the delivery-document overload delegates to an implementation that checks authenticated fleet membership and role/driver assignment. Add automated negative tests for anonymous callers, cross-fleet IDs, wrong roles and wrong assigned driver for every sensitive RPC family.

### P2 — Database performance
There are 49 unindexed foreign-key findings and 49 unused-index findings in Test. Prioritize high-write/high-read operational relationships (trip→cost, trip→locations, plan→stops, shipment→stops/proofs, work-order→lines/allocations, compliance→entity) using EXPLAIN/ANALYZE and realistic test data. Do not drop indexes merely because the current Test workload has not used them.

## Required review matrix — still in progress

- [ ] Every page and component: field validation, loading/empty/error states, duplicate-submit protection, cancellation/retry, mobile layout, keyboard/accessibility.
- [ ] Trip dossier follow-up: verify task-origin trips as well as daily-work trips; provide a route-track map/export; include all trip-level costs and reconcile fuel consumption/cost. A clearly labeled approximate GPS distance estimate is now implemented, but it is not an odometer reading or an audited route distance. `fuel_entries` currently has no `trip_id`, so fuel-to-trip attribution is not yet direct. The immutable note snapshot is now rendered in PR #70 but still requires real-device/PDF validation. Finance-only trip cost queries are now gated to owner/fleet-manager roles to match database RLS.
- [ ] Every database table: tenant key, RLS policies, grants, FK integrity, uniqueness/idempotency, audit trail, retention and delete/archive semantics.
- [ ] Every SECURITY DEFINER RPC: auth, fleet membership, role, assignment, input validation, lock ordering, idempotency and cross-tenant negative tests.
- [ ] Every API route: auth token verification, role gate, body limits, rate limits, timeout, no-store, secret isolation, safe error output.
- [ ] Every file bucket: private/public classification, MIME/size limits, path tenant scoping, signed URL expiry, cleanup and retention. Compliance document storage is private and capped at 10 MiB; the UI now handles ambiguous metadata insert outcomes, but server-side content signature validation and archive restore/retention UI remain open.
- [ ] Trip lifecycle: task and daily-work trips, multi-customer routes, concurrent start/finish, refresh/retry, offline/interrupted network, GPS retention and final reconciliation. The dossier now calculates a clearly labeled approximate GPS distance, ignores gaps over 15 minutes and excludes segments implying more than 160 km/h, while reporting gaps/outliers/truncation. It includes daily load/weighbridge event history and bounds auth, history, detail, GPS and signed-media reads with timeouts and duplicate detail-load guards. It now displays elapsed trip duration separately from the GPS estimate, but still lacks a route-track map and a persisted route-plan snapshot/provider/restriction-version. It must not be presented as an audited odometer distance without further validation. GPS history loading is capped at 3,000 points per trip; trip records do not persist a route-plan snapshot/provider/restriction-version; fuel entries lack a direct trip foreign key, so trip-level fuel reconciliation needs a defined allocation model.
- [ ] Delivery lifecycle: line-level planned/delivered/accepted/damaged/rejected/returned quantities, signatures, photos, GPS evidence, immutable document snapshot, adjustment/cancellation and duplicate prevention.
- [ ] Fuel and profitability: full-to-full intervals, partial fills, mixed fuel types, odometer regressions, missing data, cost allocation, non-distribution usage, maintenance reserve and margin reconciliation.
- [ ] Truck routing: measured vehicle dimensions/weights, verified road-restriction sources and freshness, fail-closed behavior, special equipment, trailer combinations, route revalidation and unsafe-route rejection. A provider connectivity probe is not proof of truck-safe routing; current national coverage gate blocks use until verified.
- [ ] Enterprise: 200+ vehicle import load test, source adapters, mapping, validation, staged commit, retry/resume, rollback, audit and data export. Current UI remains preview-only and supports only driver/vehicle CSV mapping. Supabase Test has `enterprise_import_jobs`, `enterprise_import_datasets`, `enterprise_import_files` and `enterprise_import_staging` tables, but a schema-wide routine search found no import RPC or Edge Function implementing stage/validate/commit/rollback. The backend protocol is therefore not merely hidden from the UI; it is not yet implemented in the current Test schema.
- [ ] iPhone acceptance: login/CAPTCHA, all navigation, driver workflow, task/trip start and finish, multi-customer stops, proof capture, history dossier, PDF, refresh persistence, session change and network failure.
- [ ] Release governance: reconcile stacked open PRs into the release candidate in dependency order; confirm CI, Preview, migrations, rollback and acceptance before any Production decision.

### 2026-12-27 follow-up — compliance documents and trailers
- Compliance UI now pages fleet entities/documents in 500-row batches and checks for data beyond a 10,000-row safety cap instead of silently accepting Supabase's default 1,000-row response limit. The audit panel intentionally displays the latest 50 events and labels that limit.
- Compliance alerts now prefer a verified document whose expiry exactly matches the vehicle/driver/trailer legal expiry used by the active-trip database gate. This avoids a newer pending/rejected replacement incorrectly hiding an older still-current verified document.
- Upload, trailer create/update, document review and archive flows now verify ambiguous write outcomes before reporting success; trailer creates retain a stable request UUID across retries. Tests cover these contracts.
- A new forward migration `20261227110000_lock_compliance_document_file_metadata.sql` freezes uploaded file identity/metadata and prevents restoring archived records. It is code-only at this stage and has **not** been applied to Test.
- Test's live `fleet_documents_read_scoped` policy still contains the tautological predicate `d.fleet_id = d.fleet_id`. The composite FK `(fleet_id, driver_id) → drivers(fleet_id, id)` prevents a mismatched document/driver fleet pair today, so this is not by itself proof of cross-tenant exposure. The explicit fleet-scoped correction exists in the compliance branch migration but is not yet recorded as applied in Test.
- Migration history remains divergent: Test's recorded compliance migrations use IDs such as `20261224101128`, `20261224102647`, and `20261224113238`, while branch files use different timestamps for some equivalent changes. Do not apply the new RLS or immutability migrations to Test until the migration stream is reconciled against the live schema and checksums.
- Trailer-to-vehicle association is currently a persistent `assigned_vehicle_id`, and the trip compliance gate validates only trailers assigned to the trip's vehicle. There is no first-class trip↔trailer join for temporary/dynamic trailer swaps or trailer changes during a route. This is a real operational limitation for carriers that rotate trailers.
- File upload validation currently checks browser MIME type and size and verifies stored object metadata, but does not inspect file magic bytes or scan for malware. Add server-side signature validation and a malware/quarantine workflow before accepting arbitrary customer uploads at enterprise scale.
- The compliance Preview built successfully at commit `954bc7e41168d540569946ccdd86014bdc56a70d`; it still requires iPhone workflow acceptance. Test migrations remain unchanged.

### Release blocker — customer idempotency RPCs are not present in Test
- PR #70 adds `create_customer_idempotent` and `create_customer_site_idempotent` and switches the customer UI to those RPCs.
- A read-only check of Supabase Test confirms that only the legacy `create_customer` and `create_customer_site` routines exist; the two new idempotent RPCs are absent, and their migrations `20261227120000` / `20261227130000` are not recorded as applied.
- Therefore the new customer/site creation actions in the PR #70 Preview would fail against the current Test database until the migration history is reconciled and those migrations are safely applied. Do not send the user to test those actions or merge/deploy this branch as if they work.
- The same migration gate applies to the compliance RLS/immutable-file hardening. No ad-hoc SQL or direct hosted-schema patch is authorized while the migration history is divergent.

### 2026-12-27 follow-up — API routes and driver invitation
- The three Next.js API routes were reviewed. PTV profile/routing diagnostics require a Bearer token, owner/fleet-manager role, shared database-backed per-user provider quota, no-store responses and 12-second provider timeouts. They are connectivity/diagnostic endpoints, not proof of safe routing.
- `/api/truck-route` requires an authenticated fleet member, enforces a 16 KiB JSON body limit, checks the saved vehicle in the caller's fleet, applies a database-backed quota, checks vehicle/legal evidence, and independently fails closed unless both restriction coverage and provider approval are explicitly enabled. HERE remains disabled unless its separate provider gate and key are configured.
- Driver invitation previously parsed an unbounded JSON body and ignored errors from compensating deletion after a partial failure. PR #71 now caps JSON at 8 KiB, rejects non-JSON/non-object bodies, caps token length, adds no-store responses, verifies cleanup results, and authorizes the fleet manager before revealing driver active status. Its CI is still pending at this audit checkpoint.
- PR #71 now adds a durable database-backed actor/fleet/email quota and append-only invitation audit with HMAC email fingerprints. Its migration and Edge Function changes are not applied to Test; until the migration stream is reconciled, the updated function will fail closed because the quota RPC is unavailable. Wildcard CORS remains for compatibility until all valid app origins are enumerated.
- Compliance Preview is now READY at commit `954bc7e41168d540569946ccdd86014bdc56a70d` (Vercel deployment `dpl_9CmJ39isNkX8qh5rwwP2Sv81o3Qt`). It uses Supabase Test; no database migration was applied. The migration-history reconciliation and iPhone workflow checks remain release gates.

## Release rule

No Production migration, merge to `main`, or Production deployment is part of this audit. A feature is complete only after code review, relevant automated tests, database/security checks, Preview build, and real-device acceptance. “No error shown” is not sufficient evidence of correct data reconciliation.
