# Delivery proof and bridge evidence source review — 7 December 2026

Status: source-only review; no database execution, schema mutation, Production operation, merge or deployment.

Reviewed candidate:
- PR #29 head before this review: `6ca38c322f71831bc81b7a70df412ac405a8591f`
- Delivery note migration: `20261112160000_add_delivery_notes_and_proof_of_delivery.sql`
- Lane evidence migrations: `20261115050950`, `20261115051108`, `20261115051529`

## Confirmed strengths

- Delivery tables are RLS-enabled; authenticated clients receive SELECT only, while write paths are scoped SECURITY DEFINER RPCs with `search_path=''`, explicit `auth.uid()` and fleet-role/assigned-driver checks.
- Issued proof, note and adjustment rows have mutation-blocking triggers; corrections/cancellations are append-only.
- Private bucket allow-list and trusted RPC validate object path against fleet/shipment/stop, enforce per-file 10 MiB and aggregate 40 MiB photo bounds, and verify referenced objects exist.
- The bridge evidence contract is deliberately hardened in sequence: initial checks, explicit NOT NULL guards against PostgreSQL CHECK-NULL semantics, then full provenance/measurement contract. Keep the sequence intact and do not blindly replay over Production.

## Release-blocking source findings

### D-1 — cancellation/correction concurrency race (resolved in candidate; rollout still gated)

The original lifecycle race was fixed in the forward migration `20261207120000_serialize_delivery_note_adjustments.sql`. The RPC locks the parent `delivery_notes` row `FOR UPDATE` before checking cancellation state and inserting an adjustment, so distinct concurrent adjustments for one note serialize. Cancellation remains terminal, and same-key retries retain their idempotency behavior.

Evidence:
- The SQL fixture includes the new migration and verifies cancellation retry with the same event key returns the original adjustment.
- The disposable local PostgreSQL concurrency harness uses two independent database sessions. Session A holds the parent-row lock and commits cancellation; session B attempts a correction while blocked, then resumes and is rejected after the cancellation commits. The test asserts exactly one cancellation adjustment persists.
- The complete local migration replay on commit `768967806a15b96ea15e8390e3eded0971202433` passed, including step 14, “Verify concurrent delivery-note adjustment RPC serialization using two local PostgreSQL sessions” ([run 47759293783](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47759293783)). The same source code is present in the current review candidate; the replay is running again after the documentation-only follow-up.

D-1 is resolved at candidate source and disposable-local-integration level. Production migration-history reconciliation, review and explicit rollout approval remain required; no hosted Test or Production migration was applied.

### D-2 — uploaded orphan object cleanup (resolved in candidate; verify rollout separately)

The historical base migration creates scoped INSERT and SELECT policies but no DELETE policy. A later forward migration, `20261119120000_allow_cleanup_unreferenced_delivery_proof_uploads.sql`, adds a narrowly scoped authenticated DELETE policy: same uploader only, exact four-segment fleet/shipment/stop/object path, current fleet/driver authorization, and a NOT EXISTS guard against any immutable delivery-proof reference. No broad authenticated DELETE is granted.

The dedicated Test Auth browser integration now verifies signed owner/driver reads, denial of deletion for referenced proof objects (including cross-user attempts), denial of cross-user deletion for unreferenced uploads, and successful same-user cleanup of unreferenced uploads. The 7 December candidate CI run passed these checks. D-2 is therefore resolved at source and Test-validation level for this candidate; Production rollout still requires separate schema/policy reconciliation and explicit approval.

### D-3 — GPS metadata persistence (candidate implementation; stronger verification remains blocked)

Forward migration `20261207150000_persist_delivery_gps_fix_metadata.sql` adds device-reported fix time, horizontal accuracy, server-generated receipt time and server-derived evidence reason to the immutable delivery proof. The coordinated UI sends the browser fix timestamp and accuracy only after the user explicitly requests a one-time location capture. Missing metadata is permitted and classified as `reported_unverified`. Every record remains `reported_unverified`; the candidate does not claim physical presence or GPS verification and does not invent freshness/accuracy thresholds.

The SQL fixture now covers persisted metadata, server receipt time, invalid accuracy/timestamp, metadata without coordinates, and changed GPS evidence under an existing idempotency key. The migration is included in local replay and the expected tracked migration count is 75. The candidate local replay and CI results are still pending.

Remaining gates: confirm the new migration and SQL assertions pass disposable local replay; perform a real iPhone permission/timeout/offline acceptance; agree freshness, future-skew and accuracy policy before any stronger classification; retain explicit optional capture and no background tracking.

## Bridge restrictions / routing disposition

The stricter SQL constraint validates completeness/shape/provenance fields, but schema-valid rows do not establish authoritative source licensing, survey competence, data freshness, geographic completeness, or independent operational approval. The app must continue to fail closed and keep routing disabled until those external safety gates are satisfied.

## Next gates

- D-1 is resolved in the candidate and passed the two-session local PostgreSQL concurrency test; retain the regression test and reconcile the migration before any rollout.
- D-2: retain the scoped cleanup policy and its live Test regression coverage; reconcile the exact policy against Production before any rollout.
- D-3 candidate implementation now persists device-reported fix time/accuracy and server receipt time, always as `reported_unverified`; validate the migration in local replay, then complete real-iPhone acceptance and agree policy thresholds before any stronger classification.
- Re-establish read-only Production catalog/advisor connectivity; current connector failure means inventory is still dated 2026-11-28.
- CI must run on the new candidate commit before considering any next review checkpoint.

No SQL was run against hosted databases and no Production schema, Storage, Auth, environment, PR merge state or deployment was changed.
