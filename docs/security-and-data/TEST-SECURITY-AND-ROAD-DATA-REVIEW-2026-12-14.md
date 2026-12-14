# TruckSafe security and road-data source review — 2026-12-14

Scope: read-only review of Supabase **Test** project `yxxrgblpqzhnnyojbwcr`, GitHub PR #30, and public Israeli data catalogs. No Production changes, schema changes, deployment, merge, or billing changes.

## GitHub / CI
- PR #30 remains **OPEN, DRAFT, not merged**, base `release/review-candidate-2026-12`.
- Head: `44073452c784ff7070ce133350a5ccff1e437770`.
- Workflow run 48490771448 (`TruckSafe product branch tests`) completed **success** for this head.
- PR is not release-ready: migration schema is proposal-only; importer/atomic commit/cutover/rollback and runtime multi-tenant negative tests are not implemented.

## Supabase Test — read-only findings
- All 25 public base tables inspected have RLS enabled and at least one policy. `relforcerowsecurity=false` on all; this is normal for owner/bypass roles but should be documented and considered in privileged test design.
- SECURITY DEFINER fleet helper definitions reviewed:
  - `private.has_fleet_role(uuid,text[])` scopes membership by fleet_id and auth.uid() and role.
  - `private.is_fleet_member(uuid)` scopes by fleet_id and auth.uid().
  - `private.is_active_assigned_fleet_driver(uuid,uuid)` joins driver to fleet membership and checks auth.uid() and active driver status.
  - All set an empty search_path.
- The public RLS policies inspected use fleet-scoped helper checks and/or driver assignment predicates. No obvious broad `USING (true)` or `WITH CHECK (true)` policy was found in this review.
- SECURITY DEFINER routines granted to authenticated were enumerated. The private vehicle-registration and special-equipment review functions check auth.uid(), owner/fleet_manager membership, fleet-scoped row lookup, evidence/path ownership and state constraints before mutating. Do not blanket-revoke their EXECUTE without checking whether the private schema is exposed/used by the app.
- `private.storage_object_is_referenced(text,text)` is granted EXECUTE to authenticated and returns a reference-existence boolean. Confirm private schema exposure and whether authenticated direct execution is intended; least-privilege follow-up candidate, not changed.
- RLS is not FORCE-enabled; tenant-isolation is **not proven** until two-fleet negative tests run with real authenticated JWT contexts.
- Previous Test-only ACL hardening remains documented; default ACLs owned by `supabase_admin` could not be altered by the connected SQL role (42501). Do not attempt a privilege bypass.

## Israeli road-data discovery
- Ministry of Transport data.gov.il dataset “רשות תמרור בכבישים” describes delegated road-authority segments; lists SHP/LYR, KMZ and CSV exports, updated 2026-07-22. Catalog: https://data.gov.il/he/datasets/ministry_of_transport/roadauthority
- “רשות תמרור מתחמים” is a separate delegated-area authority layer (SHP/KMZ/CSV), updated 2026-07-22: https://data.gov.il/he/datasets/ministry_of_transport/area_authority
- “רשימת רשויות תמרור מקומיות” provides authority names/codes, last listed update 2023-02-28: https://data.gov.il/he/datasets/ministry_of_transport/traffic_authority
- “ספירות תנועה” is counts/locations from 2018 onward, not truck restriction attributes: https://data.gov.il/he/datasets/ministry_of_transport/sfirot
- Public ArcGIS service `gsharim_blocks` describes detours/roadblocks for out-of-service bridges and contains bridge and detour layers. It is useful as a candidate supplemental feed, not yet validated as national/complete/current authoritative restriction data: https://services3.arcgis.com/PcGFyTym9yKZBRgz/ArcGIS/rest/services/gsharim_blocks/FeatureServer
- Conclusion: authority jurisdiction layers must not be misrepresented as truck restrictions. Source lineage, coverage, last-update, licence, and confidence fields are mandatory; no route may be labelled truck-safe solely from these layers.

## Next gates (no production action)
1. Await formal replies from Ministry, Netivei Israel and Cross-Israel regarding authoritative restriction datasets, API/OGC access, update cadence and commercial terms.
2. Inspect ArcGIS service layer fields/record counts/extent and verify attribution/terms before ingestion.
3. Define source registry + normalized restriction schema with `source_id`, `source_version`, `observed_at`, `valid_from/to`, `confidence`, `verification_status`, `geometry`, `restriction_type`, `vehicle dimensions/weight thresholds`.
4. Run disposable local PostgreSQL/Supabase two-tenant negative tests (cross-fleet SELECT/INSERT/UPDATE/DELETE and RPC authorization), then review privileged default ACLs through authorized owner/admin.
5. Do not merge/deploy until those gates and app-side tests pass.
