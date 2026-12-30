# Finance role access gap — 2026-12-30

## Scope and evidence

Read-only inspection of the hosted Supabase Test project on 2026-12-30. No schema, data, grants, policies, functions, Auth settings, or Storage settings were changed.

The current `public.fleet_members.role` CHECK constraint permits exactly:
- `owner`
- `fleet_manager`
- `dispatcher`
- `safety_manager`
- `driver`

It does not permit `finance_manager`.

The inspected financial/commercial tables have RLS enabled and forced. The direct-grant picture is not identical across all resources: `fuel_entries` permits authenticated SELECT and INSERT (with an owner/fleet_manager RLS check and `created_by = auth.uid()`), while trip-cost, price-list, and work-order financial/commercial tables do not expose direct authenticated INSERT/UPDATE/DELETE in the inspected grants; their mutations are routed through SECURITY DEFINER RPCs. Their current SELECT policies are:

| Resource | Current SELECT roles |
|---|---|
| `trip_cost_entries` | owner, fleet_manager |
| `trip_cost_allocations` | owner, fleet_manager |
| `trip_cost_audit_events` | owner, fleet_manager |
| `price_list_audit_events` | owner, fleet_manager |
| `price_lists` | owner, fleet_manager, dispatcher |
| `price_list_items` | owner, fleet_manager, dispatcher |
| `work_order_lines` | owner, fleet_manager, dispatcher |
| `work_order_audit_events` | owner, fleet_manager |

The inspected financial RPCs require authentication and owner/fleet_manager authorization for trip cost entry/allocation, price-list management, and price overrides. They use an empty search_path and are not executable by anon in the inspected Test environment.

## Finding

The product's intended role model includes a finance manager, but the current database role constraint does not support that role. Financial read access is currently limited to owner/fleet_manager, while dispatcher also has access to commercial price lists and work-order lines. Therefore, a dedicated finance manager cannot currently be provisioned with a least-privilege role, and the role matrix cannot yet distinguish finance access from fleet operations access.

This is a product authorization gap, not evidence of an existing cross-fleet data leak. Current RLS policies remain restrictive; do not broaden them as a shortcut.

## Required design before implementation

1. Define an explicit role capability matrix for owner, fleet_manager, dispatcher, finance_manager, safety_manager, and driver.
2. Decide whether finance_manager may read trip costs, allocations, finance audit events, price lists, work-order commercial values, and/or invoices separately. Do not assume every finance resource belongs to one broad permission.
3. Keep financial mutations narrowly scoped. Decide which operations, if any, finance_manager may perform (for example recording/allocating expenses versus approving price overrides or activating price lists).
4. Add the role to the membership constraint only alongside a reviewed migration and UI/server authorization updates. Audit every role allowlist in RPCs, RLS policies, storage policies, invitations, onboarding, and tests.
5. Add regression tests proving finance_manager can access only approved finance resources, cannot access driver safety/compliance or dispatch controls without explicit grants, and cannot cross fleet boundaries.
6. Test existing roles for no privilege expansion and verify all role changes are auditable.

## Non-goals / safety

- No role constraint or RLS policy change is included here.
- No hosted Test or Production migration is authorized or applied.
- No existing financial RPC grant is broadened.
- No Production deployment or paid service is involved.

This document records a verified design gap for review; it is not an implementation approval.


## Follow-up verification — finance resource boundaries

A second read-only policy/grant inspection confirms that the existing policies already distinguish several different commercial/finance surfaces rather than one generic finance permission:

- Fuel entry SELECT and INSERT are limited to owner/fleet_manager. The INSERT policy additionally requires the authenticated actor to be the creator and verifies that vehicle and optional driver belong to the same fleet.
- Trip cost entries, allocations and audit events are readable only by owner/fleet_manager.
- Price lists and price-list items are readable by owner/fleet_manager/dispatcher, while price-list audit events are limited to owner/fleet_manager.
- Work orders, work-order lines and work-order line allocations are readable by owner/fleet_manager/dispatcher; work-order audit events are limited to owner/fleet_manager.
- The membership CHECK constraint currently permits exactly owner, fleet_manager, dispatcher, safety_manager and driver. It does not permit finance_manager.

This evidence supports a capability-based matrix, not a blanket "finance can see all money" role. A future finance role should be granted resource-by-resource. In particular, customer pricing and work-order commercial terms may need to remain available to dispatch for execution, while finance audit trails and trip-cost ledgers can be separate. Fuel-entry creation is operationally sensitive and should not automatically become a finance-manager write permission.

The earlier PR note that financial/commercial tables had no direct authenticated writes was too broad: `fuel_entries` is a deliberate direct INSERT exception. This correction supersedes that blanket statement. No grants or policies were changed.


## Proposed least-privilege baseline for review (not implementation approval)

To make the next design decision concrete, the recommended initial finance role is **read-only and capability-scoped**:

| Capability | Proposed finance_manager access | Reason |
|---|---|---|
| Fuel ledger (fuel_entries) | Read only | Reconcile fuel spend without creating or editing operational fuel records |
| Trip cost entries, allocations and audit events | Read only | Review actual trip cost and allocation history |
| Price lists and items | Read only | Reconcile customer pricing; dispatch keeps its existing execution access |
| Price-list audit events | Read only | Review pricing changes without activating or editing prices |
| Work-order lines, allocations and audit events | Read only | Review commercial commitments and job cost context |
| Fleet/vehicle/driver operational records | No direct table access initially | Avoid exposing dispatch, driver personal or safety data merely to show finance reports |
| Trips, GPS/location history, inspections, incidents and compliance documents | No access | Not needed for the baseline finance function |
| Storage objects and private evidence | No access | Financial role does not imply evidence-file access |
| Financial mutation RPCs / direct INSERT, UPDATE, DELETE | No access initially | Separate approval and audit design required before granting write capabilities |

Where a finance report needs vehicle or customer labels, prefer a fleet-scoped reporting view exposing only the minimum fields required instead of granting broad reads on operational tables. Keep every finance resource tenant-scoped. Do not infer write rights from read rights.

### Product decision — resolved for the first pilot

**Approved direction: finance_manager is read-only for the first pilot.** This is the safest useful starting point: finance can reconcile costs and commercial records without being able to create operational ledger entries, allocate costs, activate price lists, or alter prices.

The implementation scope is limited to:
1. Add `finance_manager` to the supported membership role constraint only after the exact current constraint and migration history are identified and a clean migration replay proves the change.
2. Grant SELECT only on the explicitly approved finance resources in this document, with fleet isolation enforced in every RLS policy.
3. Do not grant INSERT, UPDATE, DELETE, sequence usage, Storage access, or execution of financial mutation RPCs to finance_manager.
4. Keep fuel-entry INSERT and all trip-cost/price-list/work-order mutation RPCs owner/fleet_manager-only.
5. Keep driver, vehicle, trip, GPS, safety, incident, compliance, dispatch, and roster surfaces denied unless a future minimal reporting view is separately reviewed.
6. Audit every server-side/UI role allowlist, invitation and membership-management path. A finance user must not gain driver/dispatcher/manager capabilities by falling through an unknown-role default.
7. Add disposable PostgreSQL regression tests for same-fleet SELECT, cross-fleet denial, denied writes/RPCs, and no privilege expansion for the five existing roles.

**Explicitly deferred:** recording fuel expenses; creating or allocating trip costs; approving price overrides; activating price lists; invoice/payment execution; access to private evidence.

This decision closes the product-scope question, but it is **not** approval to apply a hosted migration or deploy. No role constraint, RLS policy, grant, RPC, Auth setting, or UI permission has been changed by this document update. Implementation remains blocked until the live role constraint's source migration and complete role allowlist inventory are verified.


## Supabase Test authorization evidence (read-only inspection, 2026-12-30)

The live Test catalog was checked directly. The current `fleet_members_role_check` allows exactly `owner`, `fleet_manager`, `dispatcher`, `safety_manager`, and `driver`; `finance_manager` is not currently a valid membership value.

Existing authenticated SELECT grants and row policies are not yet a finance role:
- `fuel_entries`: authenticated has SELECT and INSERT; SELECT RLS is owner/fleet_manager only. INSERT RLS is owner/fleet_manager only and validates creator plus same-fleet vehicle/driver. The table also contains operational identifiers/notes, so adding finance to its whole-row SELECT policy would disclose more than the proposed finance read model needs.
- `trip_cost_entries`, `trip_cost_allocations`, `trip_cost_audit_events`: authenticated has SELECT; current SELECT policies are owner/fleet_manager only.
- `price_lists`, `price_list_items`, `commercial_items`: authenticated has SELECT; policies allow owner/fleet_manager/dispatcher. `price_list_audit_events` is separately owner/fleet_manager only.
- `work_orders` and `work_order_lines`: authenticated has SELECT; policies allow owner/fleet_manager/dispatcher. `work_order_audit_events` is owner/fleet_manager only.
- No authenticated UPDATE/DELETE grants were returned for the above ledgers. Financial mutation RPCs remain role-guarded to owner/fleet_manager in the inspected migrations.

### Security design refinement

Do **not** simply append `finance_manager` to every whole-row SELECT policy. In particular, that would expose the entire fuel-entry row, including operational identifiers and notes. Prefer a narrow, fleet-scoped finance read-model RPC (or carefully designed invoker-safe reporting views) returning only approved commercial/financial fields and minimal labels. It must:
- derive the caller from `auth.uid()`, verify active membership and exact `finance_manager` role for the requested fleet, and fail closed;
- return only explicit columns and bounded pages, never `select *` or arbitrary table/column names;
- avoid driver personal data, GPS, route history, incidents, compliance evidence, and storage paths;
- keep existing owner/fleet_manager/dispatcher policies unchanged unless separately required;
- leave all existing mutation RPC role guards unchanged and explicitly test finance write denial, including the fact that authenticated has an INSERT grant on `fuel_entries` but no finance-matching INSERT RLS policy;
- test cross-fleet denial, no membership, inactive membership, unknown role, direct base-table access denial where intended, and all five existing roles for non-regression.

The exact source migration that originally created `fleet_members_role_check` is not present in the current tracked migration tree: the Test migration history begins at 2026-11-08 while this core constraint is already present. The live constraint definition is known, but clean replay provenance still needs resolution through the repository's schema-baseline/restore process. Do not invent a source migration or change the hosted constraint to work around that provenance gap.

These are catalog and policy observations only. No schema, role, policy, grant, RPC, or data was changed.


## Application-surface audit refinement

The inspected application gates confirm that a finance user must **not** be admitted to existing operational pages as a shortcut:
- Fuel and trip-cost pages are owner/fleet_manager-only and load vehicles, drivers, trips and shipment context to support operational entry/allocation workflows.
- Price lists, customer master and work orders include dispatcher access for execution; their existing pages expose creation, assignment, pricing, cancellation or allocation controls to specific operational roles.
- Maintenance, driver roster, vehicle usage, imports, trailers and special-equipment management are owner/fleet_manager-only.
- Incidents and compliance documents include safety_manager workflows.
- Daily work, tasks, delivery acceptance and shipment workflows include dispatcher and/or assigned-driver capabilities.
- Reports currently expose operational trip/driver/vehicle detail to owner/fleet_manager only.

The first-pilot finance role therefore needs a **separate read-only finance workspace**, not access to these existing screens. It should show only financial summaries and approved commercial fields, with no driver roster, vehicle administration, trip map/GPS, dispatch controls, compliance, incident or document workflows. The shared membership resolver must recognize the new role only after the database migration; page and API authorization must then use explicit per-capability allowlists. Unknown roles must continue to fail closed.


## Membership lifecycle and provisioning check

Further read-only inspection of the Test catalog found:
- `fleet_members` columns are `fleet_id`, `user_id`, `role`, and `created_at`; there is no `status`/soft-disable column. Membership is currently represented by the existence of the fleet/user row.
- `private.has_fleet_role` is SECURITY DEFINER with an empty search_path and checks exact `fleet_id`, `auth.uid()`, and membership role against the supplied allowlist. It does not consult a separate active flag because none exists in this table.
- `fleet_members` has a SELECT RLS policy for owner/fleet_manager roster visibility plus a user's own row. Although authenticated has table DML grants, there are no authenticated INSERT/UPDATE/DELETE RLS policies in the live catalog, so direct client membership mutations are not enabled by those grants alone.
- The deployed `invite-driver` Edge Function provisions only the fixed `driver` role; it must not be repurposed to create finance memberships. The inspected function authorizes only owner/fleet_manager actors.

Implementation implications: a future finance invitation or role-change path must be a separate, owner-authorized, auditable workflow. It must never trust a client-supplied role, must verify the exact allowed role server-side, and must keep membership row creation and identity linking recoverable/idempotent. Any future deactivation design must explicitly decide between deleting a membership row (which immediately removes authorization) and introducing a status lifecycle; do not assume an `active` column exists.

These findings are based on live Test catalog and source inspection only; no membership, role or invitation was changed.


## Critical API allowlist dependency

The sampled API audit found that `app/api/truck-route/route.js` currently calls `resolveFleetApiAccess(db, token)` without an explicit `allowedRoles` option. Today this admits any of the five globally supported roles that has a fleet membership. If `finance_manager` is added to `SUPPORTED_FLEET_ROLES` before this route is hardened, the finance account could reach truck-route lookup/routing functionality even though it should have no operational route or vehicle access.

Before adding finance to the shared role list, this endpoint must gain a deliberate operational allowlist (for example, owner/fleet_manager/dispatcher and any specifically justified driver capability) and a negative test proving finance_manager is denied before vehicle/restriction reads, quota consumption, or provider calls. The PTV diagnostic routes already use an explicit owner/fleet_manager allowlist. The file-scan upload route uses per-target role allowlists that currently exclude finance_manager; retain that fail-closed behavior.

This is a concrete release blocker for role enablement, not a reason to broaden finance access.


### No generic membership administration endpoint found

The live public-function inventory for membership/fleet/invitation names found only `add_fleet_owner_membership()`, a trigger function that creates or restores the fixed `owner` membership when a fleet is created. The deployed `invite-driver` Edge Function creates only fixed `driver` membership. No generic authenticated RPC or Edge endpoint for inviting arbitrary fleet roles or changing an existing member's role was identified in the inspected catalog/source.

Therefore finance onboarding is a new capability, not a UI toggle on an existing generic invitation screen. It needs a deliberately narrow owner-authorized server workflow that fixes the role to `finance_manager`, validates the intended fleet and identity, records immutable audit history, handles duplicate/retry/partial-failure cases, and never lets the caller choose an arbitrary role.

## Schema-only Test snapshot — baseline and role-propagation audit (2026-12-30)

A schema-only snapshot was exported from the exact Test project using a guarded workflow and downloaded for inspection. Artifact: `trucksafe-test-schema-only` (GitHub artifact ID `18263204005`, run `52806739038`, one-day retention). The downloaded ZIP SHA-256 matched GitHub's artifact digest. The SQL dump contains schema DDL only: zero top-level `COPY` statements and zero top-level `INSERT INTO` statements. No customer/table data was exported.

The live migration ledger reports 192 applied migrations; earliest recorded version is `20261108193434`, latest is `20261229055129`. Searching the recorded migration statements for the exact `fleet_members_role_check` name returned no defining migration. Searching for `CREATE TABLE public.fleet_members` or `ALTER TABLE public.fleet_members` also returned no defining statement. The constraint and table therefore predate the currently recorded migration history; the schema snapshot proves the live definition but does not recover its original source migration. Do not invent a baseline migration or modify the hosted constraint to work around this gap.

The snapshot confirms:
- `public.fleet_members` has only `fleet_id`, `user_id`, `role`, and `created_at`; there is no active/status column.
- `fleet_members_role_check` allows exactly `owner`, `fleet_manager`, `dispatcher`, `safety_manager`, and `driver`.
- `private.is_fleet_member(target_fleet)` is a SECURITY DEFINER helper with an empty search_path, but it checks only whether a `fleet_members` row exists for `auth.uid()`. It does **not** check a role or active state. Adding finance_manager to the table constraint would therefore cause every policy/function that relies on this helper without a second role/assignment check to inherit finance membership.

### Generic-membership policy exposure to resolve before enabling finance_manager

The snapshot found these RLS policies using the generic membership helper directly:

| Table / policy | Current effect | Finance-role risk |
|---|---|---|
| `incidents_insert_member` | Authenticated fleet member may insert an open incident created by self | Would give finance_manager a safety/incident write capability, contrary to read-only scope |
| `road_restrictions_select_member` | Any fleet member may read fleet road restrictions | Would expose operational route/restriction data |
| `trailers_select_members` | Any fleet member may read trailer records | Would expose operational fleet assets |
| `vehicle_special_equipment_select_members` | Any fleet member may read special-equipment records | Would expose operational vehicle/equipment data |
| `drivers_select_member` fallback | Beyond operational roles, any member may read a driver row linked to their own auth user | Should use the active-assigned-driver helper rather than generic membership so a finance membership cannot inherit driver-self access |
| `trip_locations_insert_authorized` | Checks active trip, driver/user linkage, and generic membership | Should use `private.is_active_assigned_fleet_driver` so the write is tied to the actual active driver role, not mere membership |

`fleets_select_member` also uses generic membership, but only returns the fleet row; this may be acceptable as minimal tenant metadata for finance and should be decided explicitly rather than inherited accidentally.

Not every occurrence of `is_fleet_member` is an exposure: the snapshot's `trips_select_member` and `trip_locations_select_member` policies use explicit operational role allowlists (owner/fleet_manager/dispatcher/safety_manager) or `private.is_active_assigned_fleet_driver`, so finance_manager is not admitted by those SELECT policies. The delivery/stop-result and trip lifecycle SECURITY DEFINER functions also contain further assignment/role checks after their membership preflight; those checks must remain explicit and be included in the final role matrix.

### Misleading policy names

The policy names `fuel_entries_read_finance_managers`, `fuel_entries_insert_finance_managers`, and `trip_cost_allocations_select_finance_managers` are not evidence that the new `finance_manager` role is allowed. Their actual role predicates still name only owner/fleet_manager. Preserve that behavior until a narrow finance read model is implemented; do not add finance_manager to the whole-row fuel-entry policy.

### Required pre-implementation work

1. Replace generic-membership checks in the listed operational RLS policies with explicit operational-role allowlists or the active-assigned-driver helper, preserving the intended owner/manager/dispatcher/safety/driver behavior.
2. Audit every SECURITY DEFINER function that uses `private.is_fleet_member` and verify a second role/assignment gate prevents finance_manager from starting/finishing trips, recording delivery proof, writing GPS, creating incidents, or changing dispatch state.
3. Keep `fleets_select_member` as a separately reviewed minimal metadata permission, not a general membership template.
4. Re-run the full same-fleet/cross-fleet/read/write role matrix for all five current roles before adding finance_manager.
5. Only then add finance_manager to the role constraint and to narrowly scoped finance read-model permissions, with no direct base-table or mutation grants.

This section is derived from the schema-only Test snapshot and read-only catalog queries. No Test or Production schema, policy, grant, function, Auth user, or data was changed.

### Delivery RPCs: generic tenant preflight followed by explicit operational authorization

Read-only inspection of the live Test definitions confirms that two important SECURITY DEFINER writers use `private.is_fleet_member` as an initial tenant check, but then apply a second, explicit operational authorization gate:

- `public.record_shipment_stop_result(...)`: owner/fleet_manager/dispatcher, or `private.is_active_assigned_fleet_driver(fleet_id, assigned_driver_id)`. Authenticated and service_role may execute; anon may not.
- `public.complete_delivery_document(...)` full GPS-aware writer: owner/fleet_manager/dispatcher, or the active assigned fleet driver. The legacy 14-argument wrapper is service_role-only; the full writer is authenticated/service_role; anon is denied.

These functions are operational writers, not finance capabilities. Preserve the secondary role/assignment gates and add negative finance_manager tests before enabling the role. The initial generic membership check alone is not sufficient evidence of authorization; the secondary gate is what currently excludes a future finance role.

### Storage RLS audit — private evidence remains outside finance scope

Read-only inspection of all live Test `storage.objects` policies found no generic `is_fleet_member` grant. Every bucket policy is scoped by explicit operational roles and/or active driver assignment:

- `delivery-proof-private`: read for owner/fleet_manager/dispatcher/safety_manager or active assigned driver; upload for owner/fleet_manager/dispatcher or active assigned driver; delete only own, unreferenced objects for owner/fleet_manager/dispatcher or active assigned driver.
- `fleet-compliance-documents`: read for owner/fleet_manager/safety_manager or active assigned driver when the object is linked to a non-archived compliance row; upload and unreferenced delete for owner/fleet_manager/safety_manager.
- `incident-photos`: read only when referenced by an incident; upload/delete for owner/fleet_manager/dispatcher/safety_manager or active assigned driver, with delete additionally requiring ownership and no live reference.
- `vehicle-registrations`: read/upload/delete restricted to owner/fleet_manager, with delete requiring an unreferenced object.

Finance_manager must not be added to any of these Storage role arrays or receive direct Storage object grants. A finance read model should expose only the minimum financial metadata and never signed URLs, object paths, document contents, signatures, photos, or compliance evidence.
