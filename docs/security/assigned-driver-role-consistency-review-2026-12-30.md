# Assigned-driver role consistency review — Supabase Test — 2026-12-30

## Scope and evidence

Read-only inspection of current Supabase Test function source for:
- `start_trip_with_inspection`
- `start_daily_work_plan_trip`
- `finish_trip`
- `skip_daily_work_stop`
- `record_shipment_stop_result`
- `complete_delivery_document`

The current `fleet_members` schema contains one role per (fleet_id,user_id) membership and no separate active/status field. The inspected data snapshot had two driver rows linked to memberships, both with role `driver`; this is a limited Test snapshot, not proof about all future states or Production.

## Finding: inconsistent driver-role enforcement

The shared helper `private.is_active_assigned_fleet_driver(fleet, driver)` requires all of:
- driver belongs to the requested fleet;
- driver row is active;
- driver.user_id equals auth.uid();
- the same user has a fleet_members row for that fleet with role `driver`.

Some operational RPCs use this stricter helper:
- `record_shipment_stop_result`
- `complete_delivery_document`

Other operational RPCs instead authorize a non-manager driver by comparing only the linked driver row's `user_id` to `auth.uid()` after a broader `private.is_fleet_member` membership check:
- `start_trip_with_inspection`
- `start_daily_work_plan_trip`
- `finish_trip`
- `skip_daily_work_stop`

This means the latter functions do not independently require that the linked user still has the `driver` fleet role. The current Test data check did not find a mismatch (two linked rows, both role=driver), so this is a defense-in-depth and role-transition consistency gap, not evidence of an existing compromised account.

## Recommended correction

Use the shared `private.is_active_assigned_fleet_driver` helper for the assigned-driver branch in all four functions above, while preserving the existing owner/fleet_manager/dispatcher manager path. Do not simply add `driver` to the manager allowlist.

Before runtime changes, add disposable PostgreSQL tests for:
1. Active assigned driver with matching fleet_members role `driver`: allowed.
2. Same linked user with role changed to `safety_manager`: denied.
3. Same linked user with role changed to `dispatcher`: manager path remains allowed only where dispatcher is explicitly in the manager allowlist.
4. Inactive driver: denied for driver path.
5. Driver linked to a user who is not a member of the fleet: denied.
6. User with driver role in another fleet and a cross-fleet driver ID: denied.
7. Assignment changes while start/finish/skip is in progress: preserve existing parent-first lock order and fail/retry safely.
8. Exact replay behavior for shipment stop result and delivery proof remains unchanged.

## Locking and rollout notes

- The helper is read-only and currently SECURITY DEFINER with empty search_path.
- Existing RPCs lock parent driver/vehicle/plan/task rows in operation-specific orders. The correction must not introduce a new row-lock edge or reverse the established order.
- Reuse the helper only after verifying function execution privileges and behavior under the disposable PostgreSQL fixture.
- Stage migration and tests in a dedicated draft PR. Do not apply to hosted Test or Production, deploy functions, or change grants until separately reviewed and approved.

## No changes made

Documentation only. No SQL, function, schema, grants, RLS, Storage, Auth, membership, driver data, Edge Function, deployment, merge or Production change was performed.
