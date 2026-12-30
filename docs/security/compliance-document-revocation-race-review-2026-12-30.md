# Compliance document revocation and active-work race review — 30 December 2026

## Scope and evidence

Read-only inspection of the hosted Supabase Test catalog on 30 December 2026. Reviewed the live definitions and triggers for:

- `public.fleet_compliance_documents`
- `public.drivers`, `public.vehicles`, `public.trips`
- `public.audit_fleet_compliance_document()`
- `public.guard_fleet_compliance_document_immutable_metadata()`
- `public.sync_verified_compliance_document_expiry()`
- `public.enforce_trip_compliance_documents()`
- `private.prevent_driver_licence_expiry_with_reserved_work()`

Also reviewed current RLS policies on `fleet_compliance_documents`.

This is a source/catalog review, not a behavioral concurrency test. No database objects, data, grants, policies, Auth settings, Edge Functions or deployments were changed.

## Confirmed positive controls

- Authenticated document INSERT and UPDATE are restricted by RLS to owner, fleet_manager and safety_manager.
- The audit trigger independently requires an authenticated actor with one of those roles.
- Document identity, ownership, file path and uploaded file metadata are immutable after upload.
- Document changes append an audit event.
- Starting a trip requires current verified driver licence, vehicle test and insurance evidence, and validates the backing Storage objects.
- Verification of a driver licence synchronizes its expiry to the driver record. A driver licence expiry change to expired/null is blocked while reserved operational work remains.
- Trip activation locks the vehicle row and checks compliance evidence.

## Confirmed gap requiring a runtime decision

The live `sync_verified_compliance_document_expiry()` trigger returns immediately unless `verification_status` changes **to** `verified`. It synchronizes expiry fields for a newly verified document, but does not synchronize or invalidate the related driver/vehicle/trailer compliance state when a previously verified document is changed to `rejected` or archived.

The live `enforce_trip_compliance_documents()` trigger runs before trip INSERT or status updates that activate a trip. It checks compliance at trip activation; it is not invoked when a compliance document is later rejected or archived.

Therefore the catalog definitions establish that:
1. a reviewer can reject or archive a document while its associated asset may have planned/active work;
2. the document audit row records the status/archive change;
3. the inspected triggers do not themselves block that change because of reserved work, update the corresponding expiry/eligibility state on rejection/archive, or revalidate an already-active trip.

This is a confirmed enforcement gap in the inspected trigger chain. It is **not** yet proof that an unsafe trip can be started in every interleaving, nor a decision that an active trip should be forcibly terminated when a reviewer revokes evidence. The operational policy must distinguish:
- a document corrected/replaced administratively;
- evidence found fraudulent or invalid, requiring immediate safety action;
- a document merely archived after a valid replacement is approved.

## Concurrency and policy questions to resolve before implementation

1. What should happen when a reviewer rejects/archives evidence for a driver, vehicle or trailer with a planned trip, active trip, active daily plan, or open shipment?
2. If rejection means the asset is immediately ineligible, should the system block the revocation until work is resolved, or permit revocation while atomically preventing new starts and raising a safety incident for already-active work?
3. Which parent rows must be locked, and in what canonical order, so document review cannot race with trip start, daily-plan activation, shipment assignment, trailer changes or driver/vehicle reassignment?
4. How should a valid replacement document preserve continuity without allowing an old rejected document to satisfy the start gate?
5. Should an explicit reviewer reason and immutable audit metadata be mandatory for reject/archive, separate from ordinary metadata updates?

Do not solve this by merely changing the expiry date: document `expires_at` and identity metadata are immutable after upload, and the current driver expiry guard rejects expired/null changes while reserved work remains. Do not introduce a blanket cascade that unexpectedly cancels active work.

## Required disposable PostgreSQL integration gate

Before a runtime migration, create a fixture that installs the real relevant table definitions, helpers, triggers and RPC/function bodies from the migration chain. It must run at least two sessions and assert persisted state plus SQLSTATE for:

- reviewer rejection vs trip start on the same driver/vehicle;
- reviewer archive vs trip start;
- rejection/archive vs daily-plan activation;
- rejection/archive vs already-active trip and the selected safety policy;
- verification of a replacement document racing with rejection/archive of the old document;
- trailer registration/test/insurance revocation vs trip start with assigned trailer;
- cross-fleet and unauthorized reviewer attempts;
- audit event actor, reason, prior/new status, and idempotent retry behavior if introduced.

The fixture must execute the actual trigger/RPC chain. Minimal stand-in functions or hand-written lock simulations are not proof of this behavior. If the real chain cannot be installed faithfully, record the blocker and keep the runtime migration out of scope.

## Recommended implementation boundary

Keep this review documentation-only until the business rule and real two-session fixture are agreed and passing. Any later runtime patch must preserve:
- owner/fleet_manager/safety_manager review authorization;
- immutable document identity and append-only audit;
- the established driver → vehicle → plan → shipment/stop lock ordering where paths overlap;
- fail-closed trip-start checks;
- explicit handling for already-active work rather than silently rewriting history.

## Safety

Draft review only. No hosted Test or Production migration, no DB write, no Auth/Edge setting change, no deployment, no merge, and no paid infrastructure change.


## Approved operational safety policy (2026-12-30)

The product owner approved the following policy for compliance evidence rejection/revocation:

1. A reviewer with the existing owner/fleet_manager/safety_manager authorization may reject or revoke evidence with a mandatory reason. The change is persisted and appended to the immutable audit trail, including actor, prior/new status, reason and timestamp.
2. The affected driver/vehicle/trailer becomes ineligible for **new trip starts and new operational reservations** immediately after the revocation transaction commits. The same fail-closed eligibility predicate must be used by trip start, daily-plan activation, assignment/reservation and any other path that can create new work.
3. A trip that was already active when revocation commits is **not silently or automatically cancelled**. The system creates a high-priority safety incident/alert linked to the affected asset, document, trip and fleet; records acknowledgement and resolution; and requires an authorized manager to make and record the operational decision.
4. If the reviewer marks the evidence as fraudulent, unsafe, or presenting immediate danger, the alert is critical and the workflow must require immediate human safety intervention. The product must provide a safe stop/escalation instruction path; it must not imply that a software flag alone physically stops a vehicle.
5. A valid replacement document can restore eligibility only after it is independently verified and its asset, type, scope and expiry are validated. Old rejected/revoked evidence must never satisfy the gate. Replacement and revocation races must serialize so a stale document cannot win.
6. Ordinary archive of a superseded valid document is distinct from rejection/revocation. Archiving an old document after an approved replacement must not invalidate the asset if another currently valid verified document independently satisfies every requirement. Archiving the only qualifying document makes the asset ineligible for new work and triggers the same active-work handling.

## Implementation and concurrency consequences

- Do not block a safety reviewer from recording a genuine revocation merely because work is reserved. The revocation must atomically take effect for future starts/reservations and create the active-work alert in the same transaction.
- Use a canonical parent-first lock protocol shared by document review/revocation and all trip/daily-plan/assignment writers. Lock the affected driver, vehicle and trailer parent rows in deterministic order, then the relevant plan/task/shipment/stop rows as applicable. The exact protocol must be reconciled with the established driver → vehicle → plan → shipment/stop order; no implementation may introduce an inverted lock path.
- After acquiring locks, re-read document status and asset association, validate the reviewer's authority, determine whether a currently valid replacement exists, update the authoritative eligibility state and insert alert/audit records in one transaction.
- All start/reservation writers must re-check eligibility under the same parent locks immediately before committing. A pre-lock client check is informational only.
- Alert creation must be idempotent per revocation/document/asset/active-trip combination. Acknowledgement and resolution are append-only events with actor, timestamp, reason and resulting decision.
- Do not auto-finish, cancel, reassign or rewrite an active trip, daily plan or shipment because of revocation. Any manager-directed operational action must use its own authorized workflow and audit.
- If a critical immediate-danger revocation occurs, mark the alert critical and surface it to dispatch/owner/safety roles. The UI must clearly distinguish “new starts blocked” from “active trip requires human intervention”.

## Expanded required integration tests

In addition to the earlier gate, the real two-session PostgreSQL fixture must prove:

- revocation commits while a trip is active, leaves the trip status/history unchanged, blocks the next start/reservation, and creates exactly one linked high-priority alert;
- simultaneous revocation and trip start serialize: either the start commits first and is then surfaced as active work by the revocation alert, or revocation commits first and the start fails closed;
- simultaneous revocation and daily-plan activation/vehicle assignment serialize with no new reservation after revocation;
- archiving a superseded document preserves eligibility only when another verified, current, correctly scoped document independently satisfies the gate;
- archiving/rejecting the sole qualifying document blocks new work;
- verified replacement vs old-document revocation is serialized and cannot restore eligibility from stale or mismatched evidence;
- repeated revocation/retry creates no duplicate alerts or audit transitions;
- critical danger flag changes alert severity and escalation metadata without pretending to issue a physical vehicle stop;
- cross-fleet actors and mismatched asset/document associations are denied;
- alert acknowledgement/resolution requires authorized actor and preserves immutable history.

The runtime implementation remains gated on these tests using the real schema, trigger and RPC chain, not fixture stand-ins.


## Existing incident model compatibility check (live Test catalog, 2026-12-30)

A read-only schema/RLS/trigger review of `public.incidents` confirms it can represent some of the required active-trip safety notification, but it is **not sufficient by itself** for the approved compliance-revocation workflow:

- Existing columns include fleet, optional trip, driver and vehicle IDs, severity (`low/medium/high/critical`), incident_type, description, status (`open/investigating/resolved/closed`), reporter, resolution notes and resolver metadata.
- Composite foreign keys enforce same-fleet references for driver, vehicle and trip. Existing indexes support fleet/status and fleet-scoped driver/trip/vehicle lookups.
- Authenticated INSERT requires fleet membership, caller as `created_by`, and initial `open` status. SELECT is available to owner/fleet_manager/dispatcher/safety_manager and a restricted active assigned-driver path. UPDATE is limited by RLS to owner/fleet_manager/safety_manager.
- `private.enforce_incident_resolution()` requires non-empty resolution notes (maximum 1,000 chars) when resolving/closing and stamps resolved_at/resolved_by. It does not provide an append-only history of every acknowledgement, escalation or decision.
- The table has no compliance_document_id, asset_type, explicit acknowledgement event, escalation event, idempotency key, or unique constraint preventing duplicate incidents for one document/asset/trip revocation. The current incident row is mutable; no append-only incident event table/trigger was found in the inspected public schema.
- Authenticated has table-level DELETE privilege, but no DELETE RLS policy was present in the inspected policy list. Do not treat the grant alone as proof that authenticated deletion is currently possible. A future hardening should preserve RLS and consider revoking unnecessary direct DELETE grants as a separate, tested change.

**Design consequence:** do not overload the existing incidents row with mutable fields and call it an immutable audit trail. A runtime design should either introduce a narrowly scoped compliance-revocation alert/event model with a unique idempotency key and append-only acknowledgement/resolution events, or extend the incident model with explicit document linkage plus a separate immutable event table and tested policies. The chosen path must preserve the existing incident workflow and not broaden dispatcher or driver write permissions.

This was read-only catalog inspection. No incident rows, policies, grants, functions or triggers were changed.
