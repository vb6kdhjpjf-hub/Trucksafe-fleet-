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
