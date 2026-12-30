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

## Follow-up design detail from Test schema inspection

The private schema already has useful precedents for durable idempotency and worker lifecycle:
- `private.create_request_idempotency` is RLS-enabled and forced, with a unique operation/request identity shape, actor, request hash and optional result ID.
- `private.customer_write_idempotency` stores fleet, request type, request ID, actor, payload hash and resource ID.
- `private.file_scan_jobs` demonstrates a durable state/lease/attempt model with request ID, worker ID, lease expiry, attempt count and terminal timestamps.

These are patterns, not a ready-made invitation implementation. Invitation lifecycle crosses Supabase Auth Admin and database membership/driver rows, so one SQL transaction cannot atomically commit all side effects.

### Recommended durable invitation reservation

Create a private invitation-operation record with:
- fleet_id, driver_id, actor_id, normalized_email_hash, request_id, request_hash;
- state: reserved → auth_invite_created → membership_created → driver_linked → completed, with failed/compensation_pending/expired terminal or recovery states;
- invited_auth_user_id, attempt_count, lease_owner, lease_expires_at, last_error_code, created_at, updated_at, completed_at.

Required uniqueness:
- one nonterminal invitation operation per driver;
- one nonterminal operation per fleet + normalized email identity, unless an explicit business rule permits re-invite after a terminal expired/cancelled operation;
- one idempotency request per fleet + actor + request_id.

Do not store raw email as a general-purpose lookup key if a keyed normalized hash is sufficient; retain only what the invitation delivery and audit lifecycle genuinely require. Protect the table with RLS enabled + forced, no direct anon/authenticated table privileges, and narrow SECURITY DEFINER reservation/finalization RPCs.

### Safe saga behavior

1. Authenticate the bearer with `auth.getUser`; verify active owner/fleet_manager membership and active driver.
2. Normalize and validate email, then reserve the driver/email/request tuple in a single DB transaction with row locks and unique constraints.
3. A concurrent same-request retry returns the current operation; same key with changed payload is rejected. A different request for an already reserved driver/email is rejected with a stable conflict.
4. Only the reservation owner with a valid lease may call Auth Admin invite. Persist the resulting Auth user ID immediately after the side effect.
5. Insert the driver-role membership idempotently and link the driver with a compare-and-set that still requires `user_id IS NULL` and unchanged fleet/driver status.
6. Mark completed only after all three external/database effects are read back and verified.
7. On failure, record compensation_pending before attempting delete/revoke. Never silently ignore cleanup errors. A reconciler must safely resume or compensate by exact operation and invited user ID; never delete a pre-existing user or unrelated membership.
8. Add per-actor, per-fleet and per-driver/email rate limits, plus a durable audit event for every state transition. Do not expose invitation tokens or whether an unrelated account exists.

### Rollout and tests

- Unit tests: email normalization, request fingerprint, legal state transitions, lease expiry and retry policy.
- Disposable PostgreSQL tests: concurrent reservations for same driver, same email, same request key; payload mismatch; lease takeover; stale actor; fleet isolation; no direct table access.
- Auth Admin adapter tests: invite timeout after success, duplicate email, membership insert failure, CAS link failure, compensation failure, worker restart and reconciliation.
- Edge Function tests: malformed/oversized body, invalid JWT, inactive actor, wrong role, inactive driver, rate limit, CORS allowlist and exact response privacy.
- Roll out schema and RPCs before Edge code; keep previous endpoint behavior compatible; deploy Edge only after explicit release approval. Do not change hosted Test or Production as part of this audit.

## Live Test re-verification (2026-12-30)

A second read-only retrieval of the currently active Test Edge Function confirms it remains version 2, `verify_jwt=true`, with the same source hash observed in this review. The implementation still:
- uses wildcard `Access-Control-Allow-Origin: *`;
- performs Auth invite before inserting the membership and linking the driver;
- ignores errors returned by Auth-user deletion and membership cleanup calls;
- has no request ID, durable reservation, lease, or application-level rate-limit check in the function body.

This confirms the documented saga and concurrency findings remain current in the inspected Test version. It does not establish that Production has identical code. No Edge Function deployment, Auth change, database write, invitation send, or user mutation was performed.

## Live Test uniqueness and RLS recheck (2026-12-30)

A read-only catalog query confirms the current key shapes:

- `fleet_members` primary key is `(fleet_id, user_id)`, so one Auth user can have only one membership row per fleet.
- `drivers` has primary key `(id)` and unique `(fleet_id, id)`, but **no unique constraint or unique index on `drivers.user_id`**. The existing `idx_drivers_user_id` is non-unique.
- `drivers.user_id` references `auth.users(id) ON DELETE SET NULL`; the driver row does not itself enforce one-to-one account linkage.
- `drivers` manager UPDATE policy permits owner/fleet_manager only. `fleet_members` currently exposes only a SELECT RLS policy; its writes are performed by the service-role Edge Function.

Implication: the current driver `user_id IS NULL` compare-and-set remains essential to serialize linkage of a single driver row. The absence of a unique `drivers.user_id` constraint means the schema does not globally prevent one Auth user from being linked to multiple driver records (including across fleets). Do **not** add a global unique index without confirming the product's intended cross-fleet identity model: a driver may legitimately have separate driver records in different fleets while using one Auth identity. The invitation reservation should guarantee one nonterminal operation per `(fleet_id, driver_id)` and enforce email/account policy explicitly, rather than assuming a missing uniqueness constraint already protects it.

This was a read-only Test schema inspection; no constraint, index, policy, or row was changed.

## Current Supabase Auth invitation semantics checked (2026-12-30)

Reviewed the current Supabase Users guide and JavaScript `auth.admin.inviteUserByEmail()` reference:

- `inviteUserByEmail()` is an Auth Admin operation and must run only in a trusted server environment using the secret/service-role credential. The current Edge Function correctly keeps this operation server-side.
- The optional `data` object is stored as **user_metadata**. Supabase explicitly warns that user metadata is editable by the user and must not be used in RLS or security-sensitive authorization. TruckSafe's `invited_fleet_id`, `invited_driver_id` and `invited_role` fields may be useful as non-authoritative context, but must never grant fleet access or replace the verified `fleet_members` row and server-side driver linkage checks.
- Inviting an email that already belongs to a confirmed Auth user returns an error. Preserve the current fail-closed behavior; do not silently link an existing account based on email or user metadata.
- Invitation-link expiry is controlled by the project's Email OTP Expiration setting and defaults to one hour. An expired invite requires a new invitation. The durable state machine must distinguish an Auth user created but invitation expired from a successful accepted/linked account, and must not treat a repeated invite attempt as proof that the first email was delivered or accepted.

References:
- https://supabase.com/docs/guides/auth/users
- https://supabase.com/docs/reference/javascript/auth-admin-inviteuserbyemail

This is documentation research only. No Auth settings, invitation templates, expiry settings, users, invitations or Edge code were changed.


## Cross-check against existing PR #71 (2026-12-30)

A read-only review of the open PR #71 changes confirms it already proposes several important mitigations that are not yet present in the currently deployed Test Edge Function v2:

- bounded 8 KiB JSON request streaming and bearer-token length;
- manager authorization before disclosing driver active/link status;
- no-store response headers and restricted CORS origins;
- checked compensation results for temporary Auth user and membership cleanup;
- fleet/actor and email HMAC-based quotas using transaction advisory locks;
- append-only invitation audit events with privacy-preserving email fingerprints.

PR #71 also adds a quota/audit migration and source-contract tests. Its body says the migration has not been applied to hosted Test and the Edge Function has not been deployed. Therefore these controls are **proposed in an unmerged PR**, not live Test protections. The live Test re-verification above remains accurate for the currently deployed version 2.

### Remaining gap after the PR #71 proposal

The PR #71 patch still does not create a durable per-driver invitation reservation/state machine, a request idempotency key bound to a payload hash, a lease/recovery mechanism, or a reconciler for an Auth invite that succeeds but whose response is lost. Quotas and audit events reduce abuse and improve traceability, but they do not serialize the complete cross-system saga for one driver. The Edge function generates a fresh request UUID per attempt, so exact client retries are not deduplicated.

Before PR #71 is treated as a complete enterprise invitation lifecycle, extend its test plan to cover:
- two concurrent requests for the same driver and email with only one active reservation and at most one invite side effect;
- timeout-after-success from Auth Admin, followed by a retry that discovers/reconciles the original operation rather than sending a duplicate;
- unique per-fleet/driver nonterminal reservation and fleet isolation;
- same request key/same payload replay vs same key/different payload rejection;
- lease expiry/takeover and safe worker reconciliation;
- compensation failures that remain visible and retryable without deleting a pre-existing or unrelated Auth user.

Do not discard or duplicate the useful PR #71 controls. The durable reservation/recovery work should build on them after reviewing the migration and Edge Function together. No PR #71 code, migration, Edge deployment, Auth setting or database object was changed during this cross-check.


### Additional PR #71 source-review finding: terminal audit write failures are not surfaced

The PR #71 Edge Function patch checks that the initial `started` audit insert succeeds before sending the Auth invitation, which is a good fail-closed control. However, later calls such as `writeAudit("invite_failed")`, `writeAudit("membership_failed")`, `writeAudit("link_failed")`, `writeAudit("cleanup_failed")`, `writeAudit("rate_limited")` and `writeAudit("success")` do not consistently gate the response or persist a separate durable retry item. In particular, after successful Auth/membership/driver linking, the function can return HTTP 200 even if the terminal `success` audit insert failed; the helper only logs an error code.

Required follow-up: retain the initial started event, but make terminal-state persistence part of a durable reconciliation contract. A successful driver link with failed terminal audit must leave a detectable pending operation/repair item and must not be treated as fully audited. Likewise, cleanup_failed must be durably visible even if the primary audit insert itself fails. Add fault-injection tests for each terminal audit write and verify recovery/read-back. Do not solve this by returning a generic failure after the account was already linked, which would invite unsafe blind retries.
