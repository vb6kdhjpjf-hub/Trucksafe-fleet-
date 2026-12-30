# Compliance document revocation and active-trip safety policy

**Status:** Approved product policy / design specification — no runtime behavior changed  
**Approval:** Product owner approved the operational policy on 30 December 2026  
**Scope:** Driver, vehicle and trailer compliance documents used to authorize trips and operational reservations  
**Environment reviewed:** Supabase Test, read-only inspection on 30 December 2026

## 1. Approved decision

A genuine compliance-document rejection/revocation must be recorded and must take effect for future work. It must not be blocked merely because work is already reserved. However, TruckSafe must not silently cancel or rewrite a trip that was already active.

1. A reviewer with existing owner/fleet_manager/safety_manager authorization may reject/revoke evidence with a mandatory reason. The transition and audit event must commit atomically.
2. After revocation commits, the affected driver, vehicle or trailer becomes ineligible for **new trip starts and new operational reservations**.
3. If an affected trip was already active at commit, preserve its active status and history. Create a high-priority safety incident/alert linked to the fleet, document, affected asset and active trip. Require authorized human acknowledgement and a documented operational decision.
4. If the reviewer identifies fraud, immediate danger or a serious safety concern, mark the alert critical and invoke urgent human safety escalation. The interface must direct the driver/dispatcher toward a safe stopping location and applicable emergency procedures. The system must never imply that a database flag or notification physically stops a moving vehicle.
5. A valid replacement document can restore eligibility only after independent verification of document type, entity, fleet, scope and expiry. Rejected/revoked evidence can never satisfy the compliance gate.
6. Archiving a superseded valid document is distinct from rejecting/revoking it. It may preserve eligibility only if another independently verified, current and correctly scoped document satisfies every applicable requirement. Archiving the only qualifying document makes the asset ineligible for new work and follows the active-work alert policy.

A reviewer must not be silently blocked from recording a genuine revocation because a trip is active. New work must fail closed after commit, while existing active work is surfaced for human safety handling.

## 2. Verified current model

The Test database currently defines trip statuses as `planned`, `active`, `paused`, `completed`, and `cancelled`. Compliance document verification statuses are `pending`, `verified`, `rejected`, and `expired`; documents can also be archived through `archived_at`.

Trip-start enforcement checks current verified and unarchived driver licence, vehicle inspection and insurance documents, plus trailer registration, inspection and insurance where trailers are assigned. The check runs when a trip transitions to `active`.

Current compliance-document controls:
- Authenticated direct SELECT, INSERT and UPDATE grants exist; RLS restricts review updates to owner, fleet_manager and safety_manager through `fleet_documents_update_reviewers`.
- The AFTER INSERT/UPDATE audit trigger independently validates the reviewer role and writes an audit row in the same transaction.
- `guard_fleet_compliance_document_immutable_metadata` prevents changes to document identity/file metadata and prevents restoring/re-archiving an archived document.
- `sync_verified_compliance_document_expiry` updates the associated driver, vehicle or trailer expiry field when a document becomes verified. It does not synchronize/invalidate eligibility on rejection/archive.
- `enforce_trip_compliance_documents` checks compliance at trip activation but does not run when a document is later rejected or archived.

There is no active-trip dependency guard in the current trigger chain. This is the enforcement gap the future runtime work must close.

The inspected trip-start paths also have a concurrency concern:
- `start_daily_work_plan_trip` locks driver → daily work plan → vehicle, then reads compliance-document rows without `FOR UPDATE`.
- `enforce_trip_compliance_documents` runs when a trip becomes active and locks the vehicle; its driver lookup is not locked.
- Expiry synchronization can update a parent driver/vehicle/trailer row after a document update, so parent and document lock order must be designed together.

At the time of the earlier inspection, Test contained one completed trip and no active trips. This was a read-only inspection.

## 3. Active-trip and new-work behavior

The implementation must distinguish future work from work already active at the time revocation commits.

### New starts and reservations

The revocation transaction must make the affected asset ineligible for:
- trip activation;
- daily-plan activation or trip reservation;
- vehicle/driver/trailer assignment to new work;
- any other operation that reserves the affected asset for future work.

Every writer must re-check authoritative eligibility under the agreed parent locks immediately before commit. Client pre-checks are informational only.

### Already-active work

For every affected active trip, create one idempotent high-priority alert/incident that references:
- fleet and compliance document;
- affected entity type and entity ID;
- active trip ID;
- revocation actor, reason and timestamp;
- alert severity and escalation state.

Do not automatically cancel, pause, finish, reassign or rewrite the active trip. Require an authorized manager/safety reviewer to acknowledge and record a decision. A critical immediate-danger finding must be escalated urgently, but the software must not claim to have physically stopped the vehicle.

### Replacement and archive

A replacement restores eligibility only after the replacement is verified and independently satisfies all document requirements. A stale, rejected, expired, archived or mismatched document must never satisfy the gate. A superseded document may be archived without blocking new work only if another qualifying document remains valid at the transaction's serialized point.

## 4. Transaction and lock-order requirements

The implementation must enforce the policy atomically:

1. Authenticate the actor and validate same-fleet owner/fleet_manager/safety_manager review authority server-side.
2. Determine the immutable document-to-entity relationship and lock affected parent entities in deterministic order, consistent with the established global order (driver → vehicle → plan → shipment/stop where those paths overlap). Include trailers in a documented deterministic order.
3. Lock and re-read the document after parent locks; revalidate fleet, entity, document type, current status and archive state.
4. Evaluate whether another independently verified, current, correctly scoped replacement exists.
5. Commit the document status/archive change, authoritative ineligibility state (or derived eligibility), active-trip alert creation and append-only audit event in one transaction.
6. Ensure trip-start, daily-plan activation, assignment and reservation writers acquire compatible parent locks and re-check eligibility under those locks.
7. Make alert creation idempotent per revocation/document/asset/active-trip combination. Repeated requests must not create duplicate alerts or duplicate state-transition audit events.
8. Record acknowledgement, escalation, manager decision and resolution as append-only events with actor, timestamp, reason and outcome.
9. Fail closed on unresolved asset/document identity or cross-fleet mismatch.
10. Preserve existing service-role/database-owner maintenance behavior without broadening ordinary authenticated write permissions.

A simple BEFORE UPDATE trigger that locks the parent after PostgreSQL has already locked the document row can invert the trip-start lock order and deadlock. A narrowly authorized RPC is a candidate for authenticated review changes: it can lock parent entities first, then document, revalidate, update and write audit atomically. If this design is adopted, direct authenticated UPDATE must be constrained so it cannot bypass the RPC. Validate all real trip-start, daily-plan, assignment, trailer and lifecycle writers before choosing the final mechanism.

## 5. Existing incident model compatibility

Read-only inspection of the Test `public.incidents` schema confirms it can represent some safety notifications, but the mutable incident row alone does not satisfy the approved compliance-revocation audit requirements:

- It includes fleet, optional trip/driver/vehicle IDs, severity (`low/medium/high/critical`), incident_type, description, status, reporter and resolution metadata.
- Composite foreign keys enforce same-fleet references for driver, vehicle and trip.
- Authenticated INSERT requires fleet membership, caller as `created_by`, and initial `open` status. SELECT is available to owner/fleet_manager/dispatcher/safety_manager and a restricted active assigned-driver path. UPDATE is restricted by RLS to owner/fleet_manager/safety_manager.
- `private.enforce_incident_resolution()` requires non-empty resolution notes (maximum 1,000 characters) when resolving/closing and stamps resolved_at/resolved_by.
- It has no compliance_document_id, explicit acknowledgement/escalation event stream, idempotency key or append-only history of every decision. No append-only incident event table/trigger was found in the inspected public schema.

A runtime design must either introduce a narrowly scoped compliance-revocation alert/event model, or extend incidents with explicit document linkage plus a separate immutable event table and tested policies. Do not overload a mutable incident row and call it immutable audit. Preserve existing incident workflow and do not broaden dispatcher/driver write permissions.

## 6. Required disposable PostgreSQL integration tests

Tests must install and execute the real relevant schema, helpers, triggers, RPCs and policies. Minimal stand-ins and hand-written lock simulations are not proof.

Required scenarios:
- Revocation commits while a trip is active; trip status/history remains unchanged, new starts/reservations are blocked, and exactly one linked high-priority alert is created.
- Simultaneous revocation and trip start serialize: either trip start commits first and the subsequent revocation alerts the active trip, or revocation commits first and the trip start fails closed.
- Simultaneous revocation and daily-plan activation/vehicle assignment serialize with no new reservation after revocation.
- Archiving a superseded document preserves eligibility only when another verified, current, correctly scoped document independently satisfies the requirement.
- Rejecting/archiving the sole qualifying document blocks new work.
- Verified replacement vs old-document revocation serializes and cannot restore eligibility from stale/mismatched evidence.
- Trailer registration/test/insurance revocation vs trip start with assigned trailer.
- Repeated revocation/retry creates no duplicate alerts or audit transitions.
- Critical danger changes alert severity/escalation metadata without claiming a physical vehicle stop.
- Cross-fleet and unauthorized reviewer attempts are denied.
- Acknowledgement/resolution requires an authorized actor and preserves immutable history.
- Notification delivery failure, retry, stale clients, reassignment races and manager escalation are tested.
- Existing incident workflows and role visibility remain intact.

## 7. Rollout gates

Do not apply a hosted Test or Production migration until:
- implementation is reviewed against the live trip-start, daily-plan, assignment and trailer lock graph;
- disposable PostgreSQL tests execute actual migration/function bodies in deterministic multi-session races;
- RLS/grant and SECURITY DEFINER review is complete;
- Supabase security/performance advisors are reviewed;
- Test migration is applied only after explicit authorization, then read back and smoke-tested;
- Preview is built from the matching code and verified against Test;
- Production remains untouched until separate explicit approval.

## 8. Explicit non-goals

This policy does not authorize:
- stopping a vehicle remotely or issuing an abrupt stop command;
- changing the meaning of the existing `paused` trip status;
- silently cancelling or rewriting an active trip because of document revocation;
- bypassing compliance checks to keep a trip running;
- applying a migration to hosted Test or Production;
- deploying to Production;
- enabling paid routing, scanning or infrastructure services.


## 6. Suggested durable alert and notification architecture

The database transaction must persist the safety decision before attempting external notification. Do not call email/push/SMS providers as part of the document-review transaction.

A candidate minimal model, subject to schema review and real integration tests:

- **Compliance review event (append-only):** fleet_id, document_id, entity_type/entity_id, actor_id, prior_status/new_status, prior_archived_at/new_archived_at, mandatory reason, critical-danger flag, request_id, created_at. No UPDATE/DELETE for application roles.
- **Compliance safety alert (lifecycle record):** fleet_id, document_id, entity_type/entity_id, trip_id, severity, state, created_at, acknowledged_at/by, resolved_at/by. A unique idempotency identity must prevent duplicate active alert rows for the same revocation + asset + trip. Do not store a mutable acknowledgement as the only audit record.
- **Compliance alert event (append-only):** alert_id, event_type (created, notified, delivery_failed, acknowledged, escalated, manager_decision, resolved), actor/system identity, reason/details, created_at. Each state transition appends an event.
- **Notification outbox:** durable event ID, alert ID, recipient identity/channel, payload version/reference, status, attempt count, next_attempt_at, delivered_at, last_error_code and lease metadata. The worker must claim with a lease, retry idempotently, and never lose the underlying safety alert if delivery is unavailable.

Persist the review event, eligibility consequence, alert and notification-outbox entries atomically. A separate worker sends notifications and records delivery outcomes. Notification failure must not roll back a valid revocation or erase the alert; it must remain visible as undelivered and retryable. Avoid putting raw document contents, signed URLs or unnecessary personal data in notification payloads.

This is a design proposal, not an assertion that these tables or workers currently exist. No runtime objects were created.
