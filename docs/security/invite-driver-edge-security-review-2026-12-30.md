# Driver invitation Edge Function security review — 2026-12-30

## Scope and evidence

Read-only inspection of the active Supabase Test Edge Function `invite-driver` (version 2) and relevant Test database grants/RLS policies.

The function currently has `verify_jwt=true`. It extracts a bearer token, validates it with `auth.getUser(token)`, loads the requested driver, requires an active driver record, verifies the caller has `owner` or `fleet_manager` membership in that driver's fleet, refuses drivers already linked to an account, invites by email, inserts a `driver` fleet membership, and conditionally links the driver row using `user_id IS NULL`.

The database confirms:
- `fleet_members` has RLS enabled and only a SELECT policy; no authenticated INSERT/UPDATE/DELETE policy exists. Although table-level authenticated write grants exist, direct writes are blocked by RLS.
- The `fleet_members.role` CHECK currently permits exactly `owner`, `fleet_manager`, `dispatcher`, `safety_manager`, and `driver`.
- `drivers` has manager-only INSERT/UPDATE/DELETE policies.
- Fleet creation is constrained by `fleets_insert_owner`, which requires `owner_user_id = auth.uid()`.
- The only active Edge Function returned by the Test project listing was `invite-driver`.

No database objects, grants, policies, Auth settings, Edge Function code, users, invitations, or deployments were changed.

## Positive controls observed

1. JWT verification is enabled at the Edge Function gateway and the bearer token is independently validated with `auth.getUser`.
2. Driver lookup is followed by a fleet membership check for the same `driver.fleet_id`; only owner/fleet_manager are allowed.
3. Inactive drivers and already-linked drivers are rejected.
4. Email is trimmed, lowercased, bounded to 320 characters, and format-checked.
5. The new membership is always assigned the fixed `driver` role; caller-supplied role and fleet identifiers are not accepted.
6. The driver link update is scoped by both driver ID and fleet ID and uses `user_id IS NULL` as a compare-and-set guard.
7. The function does not trust invitation metadata as the source of authorization; membership is inserted server-side using the verified driver fleet.
8. Existing-user email conflicts are not automatically linked to the driver, avoiding unsafe account takeover/linking.

## Findings

### F-1 — Cross-system invitation workflow is a non-atomic saga with unchecked compensation

The function performs separate Auth Admin and PostgREST operations: invite Auth user → insert fleet membership → update driver link. On a later failure it attempts to delete the membership and/or invited Auth user, but it ignores errors from those cleanup calls and returns a failure response regardless.

Because Auth Admin and database writes do not share one transaction, a cleanup failure can leave an orphaned invited account or a membership row that is not linked to the intended driver. The response currently cannot distinguish fully rolled-back state from incomplete compensation.

**Required fix:** introduce a durable invitation state machine (for example pending/reserved, invited, linked, failed/compensation_required) with an immutable audit trail and a reconciliation path. Check every compensation result; never report that the invitation was fully cancelled unless the cleanup was confirmed. A failed cleanup must leave a durable repair item and alert/operational visibility.

### F-2 — Concurrent invitation requests can race for the same driver

The initial driver read is not locked or reserved. Two requests can both observe `user_id IS NULL`, create separate Auth invitations, and insert separate driver memberships before one compare-and-set driver update wins. The losing request then depends on best-effort cleanup.

The compare-and-set prevents both accounts from becoming linked to the driver, which is an important safeguard, but it does not prevent duplicate invitation side effects or guarantee cleanup.

**Required fix:** serialize invitations per driver before sending email. Prefer a server-side RPC that locks the driver row and creates a unique pending invitation reservation keyed by driver/fleet; release or transition that reservation only through a defined state machine. Add a unique active-invitation constraint and an idempotency key for client retries.

### F-3 — No explicit rate limit or invitation idempotency was visible in the function

The function has input validation and role checks, but no visible per-actor/per-fleet/per-driver rate limit or idempotency key. An authorized manager can trigger repeated invite attempts and email delivery side effects. Provider throttling is not a substitute for application-level abuse controls.

**Required fix:** apply server-side quotas and cooldowns scoped to fleet, actor, and target driver; persist an idempotency key and return the existing attempt on exact retry. Log attempts and outcomes without storing raw invitation tokens or unnecessary personal data.

### F-4 — CORS is wildcarded

The function returns `Access-Control-Allow-Origin: *`. The JWT requirement and server-side user validation are the actual authorization controls, so wildcard CORS alone does not bypass authentication. Still, this is an administrative email-sending endpoint; a strict allowlist of the approved TruckSafe app origins is preferable defense in depth. Confirm all preview/test origins needed before tightening it.

## Required regression tests

- Unauthenticated, invalid, expired, and wrong-audience token rejection.
- Non-member, driver, dispatcher, and safety_manager callers rejected; owner/fleet_manager only allowed.
- Cross-fleet driver ID rejected without sending email or creating membership.
- Inactive driver and already-linked driver rejected.
- Caller cannot select a different role or fleet through extra JSON properties.
- Two concurrent invitations for one driver result in one active reservation and at most one email side effect.
- Exact retry returns the original invitation attempt; changed payload with same idempotency key is rejected.
- Simulated Auth invite success + membership insert failure; verify cleanup result and durable compensation state.
- Simulated membership insert success + driver-link CAS failure; verify membership/Auth cleanup or durable repair state.
- Simulated cleanup failure must not be reported as a completed rollback.
- Rate-limit boundary and cooldown tests.
- Existing-user conflict must never auto-link an account without a separate verified account-claim process.

## Priority and rollout

- F-1 and F-2 are high priority before broad enterprise invitations because they affect consistency and recovery of account/driver linkage.
- F-3 is medium priority for abuse resistance.
- F-4 is defense in depth and should be implemented only after the complete approved origin list is known.
- Keep the current strict role gate and driver compare-and-set behavior.
- Implement and test in a disposable/local environment first. Do not deploy an Edge Function or change hosted Test/Production Auth/database settings without explicit approval.
