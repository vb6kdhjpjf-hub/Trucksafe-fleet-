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

### D-1 — cancellation/correction concurrency race (needs canonical hardening)

In `public.add_delivery_note_adjustment`, cancellation and “already cancelled” checks occur before the insert, without locking the parent delivery-note row or serializing all adjustments for that note. Two concurrent requests with different event keys can both pass the pre-check; one or more cancellation rows can be inserted, or a correction can race with cancellation. The unique idempotency key only constrains (delivery_note_id,event_key), not adjustment lifecycle.

Required fix before enabling delivery-note feature:
1. Lock the parent `delivery_notes` row `FOR UPDATE` after validating fleet ownership and before lifecycle checks.
2. Re-check existing event-key idempotency and cancellation state under that lock.
3. Ensure cancellation is terminal and correction cannot be appended after cancellation.
4. Add rollback-only concurrent SQL tests: two distinct cancellation keys, correction-vs-cancellation, repeat same key/same payload, and same key/different payload.
5. Author a new forward migration; do not edit/replay a migration already applied to hosted Test or Production.

### D-2 — uploaded orphan object cleanup remains unresolved

The base migration creates scoped INSERT and SELECT policies for the private delivery bucket but no scoped DELETE policy. This is defensible for immutable referenced evidence, but it means failed/abandoned uploads cannot be user-cleaned through ordinary authenticated Storage access. The rollout plan already records later Test-only file-limit/cleanup hardening without canonical source. Retrieve/author that complete hardening, define retention and safe orphan cleanup (never delete referenced proof objects), and test cleanup authorization before rollout. Do not add broad authenticated DELETE.

### D-3 — GPS evidence is optional and lacks freshness/accuracy

The delivery RPC accepts an optional coordinate pair only. It does not accept/persist fix timestamp or horizontal accuracy, so the immutable snapshot cannot prove fix freshness or quality. Existing coordinate pair/range checks are useful but not an auditable delivery-location assertion. Keep GPS wording as optional reported coordinates, not verified location evidence, until a server-validated evidence contract is implemented and tested.

## Bridge restrictions / routing disposition

The stricter SQL constraint validates completeness/shape/provenance fields, but schema-valid rows do not establish authoritative source licensing, survey competence, data freshness, geographic completeness, or independent operational approval. The app must continue to fail closed and keep routing disabled until those external safety gates are satisfied.

## Next gates

- Implement D-1 in a new candidate migration and add adversarial concurrent SQL coverage.
- Resolve D-2 by finding the actual Test repair source or authoring a reviewed forward migration plus cleanup worker policy.
- Design a GPS evidence contract for D-3 (server receipt time, device-fix time treated as untrusted input, bounded future skew, accuracy threshold, stored validation result).
- Re-establish read-only Production catalog/advisor connectivity; current connector failure means inventory is still dated 2026-11-28.
- CI must run on the new candidate commit before considering any next review checkpoint.

No SQL was run against hosted databases and no Production schema, Storage, Auth, environment, PR merge state or deployment was changed.
