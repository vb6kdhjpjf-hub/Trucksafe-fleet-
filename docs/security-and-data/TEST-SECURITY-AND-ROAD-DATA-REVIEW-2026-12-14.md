# TruckSafe security and road-data source review — 2026-12-14

Scope: read-only review of Supabase **Test** project `yxxrgblpqzhnnyojbwcr`, GitHub PR #30, and public Israeli data catalogs. No Production changes, schema changes, deployment, merge, or billing changes.

## GitHub / CI
- PR #30 remains **OPEN, DRAFT, not merged**, base `release/review-candidate-2026-12`.
- Workflow run 49224123141 (push) completed **success** on the preceding doc commit. Run 49224174990 (PR event for the bridge-feed audit commit) completed **success**: locked dependency installation, production dependency audit, and complete CI test suite passed.
- PR remains not release-ready: migration schema is proposal-only; importer/atomic commit/cutover/rollback and runtime multi-tenant negative tests are not implemented.

## Supabase Test — read-only findings
- All 25 public base tables inspected have RLS enabled and at least one policy. `relforcerowsecurity=false` on all; privileged owner/bypass contexts must be treated separately.
- SECURITY DEFINER fleet helper definitions reviewed:
  - `private.has_fleet_role(uuid,text[])` scopes membership by fleet_id and auth.uid() and role.
  - `private.is_fleet_member(uuid)` scopes by fleet_id and auth.uid().
  - `private.is_active_assigned_fleet_driver(uuid,uuid)` joins driver to fleet membership and checks auth.uid() and active driver status.
  - All set an empty search_path.
- Public RLS policies inspected use fleet-scoped helper checks and/or driver assignment predicates. No obvious broad `USING (true)` or `WITH CHECK (true)` policy was found in this review.
- SECURITY DEFINER routines granted to authenticated were enumerated. The private vehicle-registration and special-equipment review functions check auth.uid(), owner/fleet_manager membership, fleet-scoped row lookup, evidence/path ownership and state constraints before mutating.
- `private.storage_object_is_referenced(text,text)` is granted EXECUTE to authenticated and returns a reference-existence boolean. Confirm private schema exposure and whether authenticated direct execution is intended; least-privilege follow-up candidate, not changed.
- RLS is not FORCE-enabled. Tenant isolation is **not proven** until two-fleet negative tests run with real authenticated JWT contexts.
- Test-only ACL hardening is documented. Default ACLs owned by `supabase_admin` could not be altered by the connected SQL role (42501); no bypass attempted.

## Israeli road-data discovery
- Ministry of Transport data.gov.il dataset “רשות תמרור בכבישים” describes delegated road-authority segments; lists SHP/LYR, KMZ and CSV exports, updated 2026-07-22. Catalog: https://data.gov.il/he/datasets/ministry_of_transport/roadauthority
- “רשות תמרור מתחמים” is a separate delegated-area authority layer (SHP/KMZ/CSV), updated 2026-07-22: https://data.gov.il/he/datasets/ministry_of_transport/area_authority
- “רשימת רשויות תמרור מקומיות” provides authority names/codes, last listed update 2023-02-28: https://data.gov.il/he/datasets/ministry_of_transport/traffic_authority
- “ספירות תנועה” is traffic count locations from 2018 onward, not truck restriction attributes: https://data.gov.il/he/datasets/ministry_of_transport/sfirot
- Ministry GIS portal says layers are sourced from multiple government, infrastructure, municipal and private bodies, updated at varying frequency, and explicitly not binding legal information: https://geo.mot.gov.il/
- Public ArcGIS service `gsharim_blocks` describes detours/roadblocks for out-of-service bridges. Inspected extent/fields appear localized; the exposed bridge fields did not include numeric clearance, gross weight, axle-load, truck class or validity dates. Candidate supplemental feed only, not national/current authoritative restriction data: https://services3.arcgis.com/PcGFyTym9yKZBRgz/ArcGIS/rest/services/gsharim_blocks/FeatureServer
- OSM provides a useful secondary data model for road restrictions, including tags such as `maxheight`, `maxheight:physical`, `maxweight`, `maxaxleload`, `maxwidth`, `maxlength` and HGV access restrictions. It is not official/legal certification, and completeness/consistency in Israel has not been measured in this audit. Absence of a tag must be interpreted as unknown, never as permission: https://wiki.openstreetmap.org/wiki/Restrictions and https://wiki.openstreetmap.org/wiki/Key:maxheight
- A third-party OSM-derived page reported 783 Israeli height-related restrictions (weekly rebuild, 2026-12-06) including 31 with unknown height. This is a non-authoritative snapshot, not a coverage metric or guarantee: https://www.ilovay.com/bridges/israel
- Netivei Israel's research/open-data contact listing describes possible access to road infrastructure inventory, bridges, traffic/event data, and freight/oversize transport knowledge; contact: MeyJ@iroads.co.il. Cross-Israel contact listing: eldads@transisrael.co.il. Source: https://istrc.net.technion.ac.il/open-data/
- Conclusion: authority jurisdiction layers must not be misrepresented as truck restrictions. Provenance, coverage, last-update, licence, expiry and confidence fields are mandatory. No route may be labelled “truck-safe” solely from these layers.

## Data model / ingest design gates
Use a normalized restriction/event registry (not direct overwrite of raw provider records):
- `source_id`, source publisher, canonical source URL, licence/terms, `source_version`, source record ID, ingest timestamp, observed timestamp, valid-from/to, last-verified timestamp, geometry and coordinate reference system.
- Restriction type, legal vs physical dimension, vehicle applicability, numeric limit/unit (height, width, length, total weight, axle weight), direction, road/segment reference, temporal rule/time zone, exception/permit notes.
- Status: `confirmed_official`, `official_unverified`, `community_mapped`, `conflicting`, `stale`, `unknown`; include confidence and evidence reference.
- Preserve raw source payload and provenance; deduplicate via source+source record key; never silently merge conflicting values.
- Routing policy must distinguish “restriction known and route excluded” from “data coverage unknown”; display coverage/uncertainty and require human/official confirmation for critical constraints.

## External correspondence
- Ministry Director-General office replied on 2026-12-13: restrictions are determined by competent traffic authorities; infrastructure data may be held by infrastructure companies/local authorities; digital data/API/licensing should be requested from each responsible body. No dataset, API, licence or referral was provided in that reply.
- Follow-up emails were sent 2026-12-14 to Ministry GIS/records and Netivei Israel/Cross-Israel asking for authoritative datasets, APIs/OGC, freshness, commercial licence, coverage and responsible contact. No replies found in the mailbox snapshot checked during this review.

## Next gates (no production action)
1. Await formal replies from Ministry, Netivei Israel and Cross-Israel.
2. Validate ArcGIS layer record counts/extent, attribution, licence and operational freshness before any ingestion.
3. Create source registry and normalized restriction schema, with a clear unknown/coverage model.
4. Run disposable local PostgreSQL/Supabase two-tenant negative tests (cross-fleet SELECT/INSERT/UPDATE/DELETE and RPC authorization), then review privileged default ACLs through authorized owner/admin.
5. Do not merge/deploy until those gates and app-side tests pass.
