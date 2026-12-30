# Compliance document revocation and active-trip safety policy

**Status:** Design specification — no runtime behavior changed  
**Scope:** Driver, vehicle and trailer compliance documents used to authorize an active trip  
**Environment reviewed:** Supabase Test, read-only inspection on 30 December 2026

## 1. Decision

TruckSafe must not silently invalidate a compliance document that an active trip currently depends on.

The policy has two distinct paths:

1. **Normal revocation/archive:** reject the change while an active trip depends on the document. The reviewer receives a clear explanation identifying the affected active trip and must resolve/close the trip through its normal operational workflow first.
2. **Emergency safety escalation:** a separately authorized safety workflow may record an urgent safety concern and notify the driver and operations. It must not pretend that a database status change can physically stop a moving vehicle. The driver should be instructed to proceed to the nearest safe stopping location, subject to the actual hazard and applicable emergency procedures.

The emergency workflow is **not implemented by this specification**. It must not be approximated by changing a trip to the existing `paused` status: the current schema does not establish that `paused` means a safety hold, nor does it define acknowledgement, safe-stop confirmation, escalation, or release controls.

## 2. Verified current model

The Test database currently defines trip statuses as:

- `planned`
- `active`
- `paused`
- `completed`
- `cancelled`

The compliance document verification statuses are `pending`, `verified`, `rejected`, and `expired`. Documents can also be archived through `archived_at`.

Trip-start enforcement checks current verified and unarchived driver licence, vehicle inspection and insurance documents, plus trailer registration, inspection and insurance where trailers are assigned. The check runs when a trip transitions to `active`.

The current compliance-document access surface is also material to the design:
- `authenticated` has direct `SELECT`, `INSERT` and `UPDATE` table privileges; it does not have direct `DELETE` in the inspected grants.
- RLS permits `UPDATE` to `owner`, `fleet_manager` and `safety_manager` through `fleet_documents_update_reviewers`; its `USING` and `WITH CHECK` expressions both call `private.has_fleet_role`.
- The inspected public functions referencing `fleet_compliance_documents` include trip-compliance validation and file-scan service functions, but no authenticated document-review/revocation RPC was identified.
- The AFTER INSERT/UPDATE audit trigger independently validates the reviewer role and writes the audit row in the same transaction. This is useful defense in depth, but it does not serialize document changes against trip start.

The current compliance-document triggers are:
- `guard_fleet_compliance_document_immutable_metadata` (BEFORE UPDATE) prevents changes to document identity/file metadata and prevents restoring/re-archiving an archived document.
- `audit_fleet_compliance_document` (AFTER INSERT/UPDATE) validates the reviewer role and writes an audit event in the same transaction.
- `sync_verified_compliance_document_expiry` (AFTER UPDATE OF verification_status) updates the associated driver, vehicle or trailer expiry field when a document becomes verified.

There is **no active-trip dependency guard** in these triggers: rejection/archive is not checked against active trips.

The inspected trip-start paths also have a concurrency gap that a document-only BEFORE UPDATE trigger cannot solve by itself:
- `start_daily_work_plan_trip` locks driver → daily work plan → vehicle, then reads compliance-document rows as part of its checks. Those document reads are not `FOR UPDATE` locks.
- `enforce_trip_compliance_documents` runs when a trip becomes active and locks the vehicle; its driver lookup is not locked. It validates document existence but does not serialize that validation against document revocation.
- The expiry-sync trigger can update a parent driver/vehicle/trailer row after a document update, so the document and parent-entity lock order must be considered explicitly.

At the time of the earlier inspection, the Test database contained one completed trip and no active trip. No business records were changed.

## 3. Normal revocation rules

A future implementation must reject a transition that makes a required document unavailable to an active trip, including:

- `verified` → `rejected`
- setting `archived_at` from null to a timestamp
- any future transition that otherwise removes the document from the set accepted by trip-start compliance validation

The check must use the document's immutable fleet/entity identity and the actual active trip's driver, vehicle and assigned trailer relationships. It must not rely only on a client-side check.

The error returned to the reviewer should be actionable but must not expose another fleet's information. It should identify the in-fleet trip and explain that the normal revocation path is blocked until the trip is safely resolved.

A document that is not required by the active trip must not be blocked merely because another trip exists in the fleet.

## 4. Concurrency and transaction requirements

A client pre-check is insufficient. The database must enforce the rule atomically.

The implementation must:

1. Validate the actor and fleet role server-side; only the existing authorized compliance reviewers may perform ordinary review actions.
2. Serialize the document change against trip start and relevant assignment changes using a documented, consistent parent-first lock order.
3. Revalidate the document-to-entity relationship and active-trip dependency after acquiring the required locks.
4. Commit the document transition and audit event in the same transaction, or reject both.
5. Fail closed if the required entity or assignment cannot be resolved.
6. Avoid introducing a lock cycle with trip start, trip finish, trailer reassignment, driver lifecycle, or vehicle lifecycle RPCs.
7. Preserve service-role and database-owner maintenance behavior while keeping ordinary authenticated access constrained by RLS and grants.

**Important implementation consequence:** an UPDATE takes a lock on the compliance-document row before its row-level BEFORE trigger runs. Therefore, simply adding a BEFORE UPDATE trigger that then locks the driver/vehicle/trailer parent can invert the trip-start order and create a deadlock. A safer candidate is to route authenticated status/archive changes through a narrowly authorized RPC that first locks the relevant parent entity (and any required plan/vehicle rows in the agreed global order), then locks and revalidates the document row, checks active trips, updates the document and writes audit atomically. Direct authenticated UPDATE must be removed or constrained so it cannot bypass that RPC. Trip-start paths must take compatible parent locks before reading the required documents. This candidate requires validation against every actual trip-start and assignment path before adoption.

The implementation must be tested for both race outcomes:
- revocation wins first: a subsequent trip start must fail compliance validation;
- trip start wins first: the revocation must wait/recheck and then fail because the active trip depends on the document.

The tests must execute the actual migration/function bodies in disposable PostgreSQL and include deterministic multi-session races. A protocol-only lock simulation is not sufficient by itself.

## 5. Emergency workflow — separate future scope

An emergency path must be implemented as a dedicated, auditable operation, not as a bypass of the normal document guard.

Minimum requirements before implementation:

- explicit safety-manager permission (and any separately approved emergency role);
- mandatory reason, affected document/entity, actor, timestamp and immutable audit event;
- idempotent request key and concurrency-safe handling;
- an explicit safety-restriction state with defined driver, dispatcher and manager behavior;
- driver and operations notifications with delivery/acknowledgement tracking;
- guidance to reach a safe stopping location rather than an abrupt remote stop command;
- prevention of new trips and other unsafe actions while restricted;
- an authorized clearance/release procedure with fresh compliance verification;
- tests for notification failure, duplicate requests, stale clients, reassignment races, and unauthorized attempts.

Until those requirements are designed and implemented, emergency concerns should be handled through the existing incident/safety escalation process; the document record must not be silently revoked in a way that leaves the active trip unaware.

## 6. Required test matrix

| Scenario | Expected result |
|---|---|
| Reject required driver licence during active trip | Block and preserve document state |
| Archive required vehicle inspection during active trip | Block and preserve document state |
| Reject/archive required trailer document during active trip | Block and preserve document state |
| Revoke unrelated document for another entity | Allow if no other rule blocks it |
| Revoke after trip is completed/cancelled | Allow subject to reviewer permissions and audit |
| Start trip after document was revoked/archived | Fail closed |
| Concurrent start and revocation, start commits first | Revocation fails after revalidation |
| Concurrent start and revocation, revocation commits first | Trip start fails |
| Unauthorized user attempts review change | Reject server-side |
| Cross-fleet document/trip identifiers | Reject without cross-fleet data disclosure |
| Audit insert fails | Entire document transition rolls back |
| Emergency request without reason/permission | Reject; no status mutation |

## 7. Rollout gates

Do not apply a hosted Test or Production migration until all of the following are complete:

- implementation reviewed against the live trip-start and assignment lock graph;
- disposable PostgreSQL tests execute the actual migration and actual relevant function bodies;
- deterministic concurrency tests pass;
- RLS/grant and SECURITY DEFINER review is complete;
- Supabase security/performance advisors are reviewed;
- Test migration is applied only after explicit authorization, then read back and smoke-tested;
- Preview is built from the matching code and verified against Test;
- Production remains untouched until separate explicit approval.

## 8. Explicit non-goals

This policy does not authorize:
- stopping a vehicle remotely or issuing an abrupt stop command;
- changing the meaning of the existing `paused` trip status;
- bypassing compliance checks to keep a trip running;
- applying a migration to hosted Test or Production;
- deploying to Production;
- enabling paid routing, scanning or infrastructure services.
