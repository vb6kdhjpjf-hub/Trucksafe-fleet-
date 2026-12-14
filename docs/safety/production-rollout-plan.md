# Production rollout plan — dependency-ordered review

Status: planning only. This document does not authorize or perform a Production migration, merge, deployment, or data copy.

Branch reviewed: `test/current-candidate-auth-e2e`  
Test project: `yxxrgblpqzhnnyojbwcr`  
Production project: `jqebxlhhffwiebijiugx`  
Last read-only inventory: 2026-11-28.

## 1. Current evidence and release boundary

The candidate Test environment contains 13 public tables that are absent from Production:

- Vehicle profile: `vehicle_special_equipment`
- Daily operations: `daily_work_plans`, `daily_work_stops`, `daily_load_events`
- Shipments: `shipments`, `shipment_lines`, `shipment_stops`, `shipment_stop_lines`, `shipment_stop_events`
- Delivery records: `delivery_note_settings`, `delivery_proofs`, `delivery_notes`, `delivery_note_adjustments`

The Test-only table inventory currently has 169 columns, 126 constraints, 69 indexes, 5 non-internal triggers and 16 table policies. All 13 tables have RLS enabled. The named application RPCs for these features exist in Test and were not found in Production.

Nine additional columns are present in Test but absent from Production:
- `vehicles.body_type`
- `road_restrictions.structure_id`
- `road_restrictions.road_segment_id`
- `road_restrictions.lane_id`
- `road_restrictions.passage_length_m`
- `road_restrictions.posted_clearance_status`
- `road_restrictions.posted_clearance_m`
- `road_restrictions.surveyor`
- `road_restrictions.measurement_coverage`

Production does already contain the earlier measured-clearance fields (`measured_clearance_m`, `measurement_date`, `measurement_accuracy_cm`, `measurement_method`, `measurement_location_note`, `measurement_document_url`). Therefore the road-restriction rollout is a delta, not a replay of the whole measured-clearance migration.

Storage:
- Test has a private `delivery-proof-private` bucket (10 MiB, PNG/JPEG/WebP) with scoped authenticated upload/read/delete policies.
- Production does not have this bucket or its three proof-object policies.
- Existing Test and Production buckets for incident photos and vehicle registrations are private.
- The Production `incident_photos_member_delete_own` policy currently lacks the `storage_object_is_referenced` guard present in Test. Review this separately before any storage-policy harmonization; do not blindly copy Test policy SQL.

Migration history is not a common clean baseline. Do not copy migration-history rows, reset either hosted database, replay the full repository migration directory, or use `supabase db push`.

## 2. Correct dependency order

Each feature phase must be delivered as one reviewed migration unit containing its tables/columns, constraints, indexes, triggers, grants, RLS policies and RPCs together. Do not split security controls from the objects they protect.

### Phase 0 — baseline and compatibility gate (no schema changes)

1. Freeze the exact candidate commit and record Test/Production schema fingerprints.
2. Confirm the Production application compatibility strategy: either a separately reviewed backward-compatible rollout or a feature flag that prevents code from querying absent objects until each phase is complete.
3. Check existing data for duplicate `(fleet_id,id)` values and null/invalid references before adding composite keys.
4. Review every migration against the live Production catalog; the repository migration ledger is not proof that the SQL has or has not run.
5. Capture a verified backup/PITR recovery point and a rollback/forward-fix plan before any future Production change.
6. Keep the candidate app pointed at Test. Do not change Production environment variables.

Gate: no migration is prepared for execution until the exact Production preconditions, data checks, rollback method and feature-flag behavior are documented.

### Phase 1 — tenant-safe relational prerequisites

Relevant sources:
- `supabase/migrations/20261113100000_add_vehicle_fleet_composite_key.sql`
- The guarded composite-key preamble in `supabase/migrations/20261112150000_add_shipments_and_cargo_operations.sql`

Required keys:
- `vehicles(fleet_id,id)`
- `drivers(fleet_id,id)`

Live catalog result (2026-11-28): Test has `vehicles_fleet_id_id_unique` and `drivers_fleet_id_id_key`; Production already has `drivers_fleet_id_id_key` but has no `vehicles(fleet_id,id)` unique key. The guarded shipment migration checks/creates `vehicles_fleet_id_id_key`, while the standalone vehicle-key migration uses `vehicles_fleet_id_id_unique`. The Test catalog currently has only the `_unique` vehicle key, so blindly replaying the shipment preamble would create a second equivalent unique constraint. Production rollout must add one canonical vehicle key (prefer the Test-canonical `_unique` name) and must not also execute the `_key` preamble unchanged. Rewrite the precondition to detect an equivalent unique key by columns, not only by name.

Gate: uniqueness and dependent foreign-key checks pass, with no cross-fleet references.

### Phase 2 — vehicle configuration and special equipment

Source:
- `supabase/migrations/20261113101000_add_vehicle_special_equipment_profiles.sql`

Includes:
- `vehicles.body_type` and its allow-list check.
- `vehicle_special_equipment`, its dimension/evidence constraints, tenant-scoped vehicle FK, index, RLS policies and evidence-review/invalidation functions/triggers.

Preconditions:
- Phase 1 vehicle composite key exists under the selected canonical name.
- Verify the complete function definitions and execution grants, including the private review RPC.
- Confirm no current app path treats internal evidence review as legal certification or routing clearance.

Gate: table-level RLS and manager/member access tests pass; changing equipment details invalidates prior evidence; cross-fleet access is denied.

### Phase 3 — daily work plans and measured load ledger

Source:
- `supabase/migrations/20261112140000_add_daily_work_and_load_ledger.sql`

Includes:
- `daily_work_plans`, `daily_work_stops`, `daily_load_events`.
- Measured initial gross/axle weights, append-only event ledger, revision/idempotency controls, fleet-scoped references, RLS and the create/activate/record RPCs.
- Driver active-plan guard behavior must remain consistent with the verified Test repair.

Preconditions:
- Existing `fleets`, `drivers`, `vehicles` baseline and authorization helper functions are verified.
- Vehicle registration verification and weight columns are present and semantically compatible.
- The deferred driver-state guard is reviewed as part of the canonical migration set; Test-only repair history is not copied to Production.

Gate: manager and assigned-driver flows pass; inactive/unassigned drivers are rejected; stale revisions, duplicate events, inaccurate measurements, overload and cross-fleet IDs fail closed.

### Phase 4 — shipment and cargo operations

Source:
- `supabase/migrations/20261112150000_add_shipments_and_cargo_operations.sql`

Includes:
- `shipments`, `shipment_lines`, `shipment_stops`, `shipment_stop_lines`, `shipment_stop_events`.
- Tenant-scoped composite FKs, cargo quantity outcome checks, RLS, and shipment create/stop-result RPCs.

Preconditions:
- Phase 1 driver and vehicle composite keys are present.
- Daily operations may be enabled before or alongside shipments only if the app feature dependency is explicitly documented; delivery records cannot precede shipments.
- Review the guarded key-creation preamble for the duplicate-name issue described in Phase 1.

Gate: assigned fleet/driver/vehicle consistency, stop quantities, idempotency, outcome arithmetic and fleet isolation all pass.

### Phase 5 — delivery notes and proof of delivery

Source:
- `supabase/migrations/20261112160000_add_delivery_notes_and_proof_of_delivery.sql`

Includes:
- `delivery_note_settings`, `delivery_proofs`, `delivery_notes`, `delivery_note_adjustments`.
- Immutable issued proof/note/adjustment records, correction/cancellation append-only flow, GPS pair validation, scoped RPCs and Storage policies.
- Private bucket `delivery-proof-private` with a 10 MiB PNG/JPEG/WebP allow-list.

Preconditions:
- Phase 4 shipment and stop tables plus their tenant keys and RLS are live and tested.
- Bucket is created private before upload flows are enabled.
- Storage object paths are validated against fleet, shipment and stop IDs; upload/read/delete authorization is tested for manager, assigned driver, unrelated fleet member and unauthenticated user.
- Check whether the application uses upsert. If it does, explicitly review INSERT + SELECT + UPDATE policy requirements; do not add UPDATE merely by assumption.
- Verify deletion is impossible for referenced proof objects and immutable proof/note records cannot be modified or removed by authenticated clients.

Gate: signed and authorized-exception flows, evidence ownership, scoped readback, immutable documents, corrections, cancellation and cleanup behavior pass end-to-end.

### Phase 6 — road restriction evidence extension

Sources to reconcile, in order:
- `supabase/migrations/20261110093000_add_measured_and_posted_height_clearance_evidence.sql` (Production already has its six measured-evidence columns; do not replay those blindly).
- `supabase/migrations/20261115050950_add_lane_level_bridge_clearance_evidence.sql` adds the eight lane/posted-clearance fields and initial checks.
- `supabase/migrations/20261115051108_harden_verified_bridge_clearance_not_null_guards.sql` closes PostgreSQL CHECK-NULL loopholes by requiring explicit non-null fields.
- `supabase/migrations/20261115051529_require_complete_verified_bridge_measurements.sql` strengthens the verified-evidence contract with country, source, provenance, measurement and coverage requirements.

Production delta should be based on the three latter files only after reconciling their constraints with the existing Production checks. Keep the three migrations in this order; the hardening files replace the same named check constraint and must not be reordered.

Test-only delta confirmed:
- `structure_id`, `road_segment_id`, `lane_id`, `passage_length_m`, `posted_clearance_status`, `posted_clearance_m`, `surveyor`, `measurement_coverage`.

Preconditions:
- Reconcile existing Production constraints with the stricter Test checks; do not replace weaker/stronger constraints by name alone.
- Verify evidence provenance, dates, verification identity, lane/direction coverage and posted-clearance consistency.
- No routing activation based solely on schema presence or user-entered evidence.

Gate: data-quality and regression tests pass. Routing remains disabled/fail-closed until a maintained, authoritative and appropriately licensed restriction-data source, geographic coverage, freshness process and operational liability review are approved.

### Phase 7 — security, performance and operational hardening

1. Review all new SECURITY DEFINER RPCs individually: pinned empty search_path, auth.uid check, fleet-role/assigned-driver authorization, no user-controlled metadata for authorization, and exact EXECUTE grants.
2. Test positive and negative RLS cases for each role and tenant.
3. Review Storage policies independently; preserve private buckets and deny public access.
4. Review Production FK indexes and query plans before adding indexes; do not drop indexes solely because advisors call them unused.
5. Review the Production incident-photo delete-policy difference noted above.
6. Prepare report-only CSP after enumerating real application, Supabase, map and upload origins; test in browser before enforcing.
7. Enable leaked-password protection only with a planned Auth regression window and reset-flow validation.
8. Run the complete browser, SQL, Auth and real-device GPS test matrix.

Gate: no unresolved high-severity authorization/data-integrity findings; all CI and targeted negative tests green.

## 3. Release sequence after all gates

1. Approve a migration bundle with exact SQL, preflight queries, postflight queries, recovery instructions and owner.
2. Apply one phase at a time in the dependency order above, never the full migration directory.
3. Verify each phase against the Production catalog and run its targeted tests before proceeding.
4. Enable the matching application feature only after its database and Storage gates pass.
5. Run a final cross-feature smoke test and monitor logs/advisors.
6. Only then request explicit approval for merge and deployment. Those actions are not authorized by this planning document.

## 4. Current disposition

- Test-only code/DB validation previously recorded as green for workflow run `45998911623`; this is not a Production migration or release certification.
- Test and Production migration histories remain divergent.
- Production schema and Storage are unchanged by this review.
- No Production migration, merge, deployment, data copy, routing activation or provider contact has been performed.
- The next engineering task is to obtain canonical source for the later Test-only delivery-proof hardening, then complete the remaining RPC/RLS/storage and route fail-closed review. The duplicate composite-key conflict and lane-evidence migration order have now been documented from live catalog/source evidence.


## 5. Additional catalog findings from 2026-11-28

- Composite unique keys: Test has `vehicles_fleet_id_id_unique` and `drivers_fleet_id_id_key`; Production has the driver key but lacks the vehicle composite key. This confirms the Phase 1 action and the duplicate-name hazard.
- The three lane-level bridge migrations are present in the candidate branch and were inspected. Their order is schema/initial constraints, explicit NOT NULL hardening, then complete verified-measurement contract.
- Test migration history also includes later Test-only repair entries such as `test_remove_duplicate_vehicles_composite_unique`, shipment membership hardening and delivery proof file-limit/cleanup changes. The corresponding guessed migration file paths were not found in the branch. Treat these as hosted Test history evidence, not as available source SQL; do not reconstruct or copy them from their names.
- Before any future delivery proof rollout, retrieve or author a canonical reviewed source for the later Test-only file-size and cleanup hardening. The base delivery migration alone is not enough to claim parity with current Test behavior.


## 6. Candidate and access refresh — 7 December 2026

- GitHub PR #29 was re-read from the live API: open, Draft, mergeable, not merged; head is `release/review-candidate-2026-12` at `6ca38c322f71831bc81b7a70df412ac405a8591f`. This confirms review-only status, not release approval.
- Supabase project discovery returned the expected named Production and Test projects as ACTIVE_HEALTHY. A fresh read-only Production catalog query could not be completed: the SQL connector returned a PostgreSQL password-authentication failure, while the advisor request reported the project hibernated. These connector responses conflict with project-list health; therefore this plan deliberately does **not** claim a refreshed live schema/advisor result. Resolve connector/database access and rerun read-only inventory before preparing executable SQL.
- No retries that mutate/wake/configure the project, no credential changes, and no SQL/schema/storage/auth writes were attempted. Production inventory facts above remain explicitly dated 2026-11-28 until revalidated.
- Current next gate remains source reconciliation for Test-only delivery-proof cleanup/file-size hardening, followed by read-only Production catalog/advisor refresh and an independently reviewed phase-0 preflight. Do not generate/apply a Production migration bundle from stale catalog evidence.
- CI success on the candidate does not waive the physical iPhone/GPS/offline, licensed authoritative restriction-data, independent routing-safety, Production migration-provenance, and release-approval gates. Routing remains disabled; merge/deploy remains unapproved.
