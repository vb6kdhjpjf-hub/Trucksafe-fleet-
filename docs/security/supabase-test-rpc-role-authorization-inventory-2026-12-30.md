# Supabase Test RPC authorization inventory — 2026-12-30

## Scope and method

Read-only catalog/source inspection against Supabase Test project `yxxrgblpqzhnnyojbwcr` on 2026-12-30. Inventory covers public-schema SECURITY DEFINER functions executable by `authenticated` (44 signatures at inspection time), plus the private role-membership helper definitions. It does not cover SECURITY INVOKER functions, all RLS policies, Storage policies, application UI, Edge Function saga behavior or runtime abuse tests.

## Structural controls confirmed

For all 44 authenticated-executable public SECURITY DEFINER functions:
- `auth.uid()` is referenced in the function source.
- `private.has_fleet_role(...)` is referenced.
- `search_path` is explicitly configured to the empty path.
- No function in this set is executable by `anon`.
- Five functions also use `private.is_fleet_member(...)`; three use `private.is_active_assigned_fleet_driver(...)`. These are additional checks, not substitutes for the role helper.
- The private helpers inspected also have SECURITY DEFINER and empty `search_path`.

The helper source currently does the following:
- `private.has_fleet_role(fleet, roles)` checks `fleet_members` for the requested fleet, `auth.uid()` and one of the allowed roles.
- `private.is_fleet_member(fleet)` checks for a membership row for the current user and fleet.
- `private.is_active_assigned_fleet_driver(fleet, driver)` requires a driver row in the fleet, active driver status, a matching fleet_members row with role `driver`, and `drivers.user_id = auth.uid()`.
- `fleet_members` currently has `fleet_id`, `user_id`, `role`, `created_at`; there is no separate active/status column. Membership removal is therefore represented by row absence in this schema snapshot.

These are structural/source checks. They do not prove every function validates every resource identifier, relationship, state transition, or lock order correctly.

## Role model observed

The current supported role constraint/model is:
- `owner`
- `fleet_manager`
- `dispatcher`
- `safety_manager`
- `driver`

There is no `finance_manager` role in the current schema. None of the 44 inventoried RPC role allowlists includes `safety_manager` as a general member of those operational/commercial/finance RPCs. Safety-domain actions may be implemented in other RPCs, invoker functions, direct RLS paths or Edge code and require a separate inventory.

## RPC allowlist inventory

### Owner + fleet_manager

The following RPCs use an owner/fleet_manager allowlist in the inspected source:

- `activate_price_list`
- `add_delivery_note_adjustment`
- `allocate_trip_cost_by_route_distance`
- `allocate_trip_cost_direct_to_shipment`
- `apply_work_order_line_price_override`
- `archive_customer`
- `archive_customer_site`
- `assign_customer_price_list`
- `cancel_work_order`
- `create_commercial_item`
- `create_direct_trip_cost_entry`
- `create_price_list`
- `create_trip_cost_entry`
- `create_vehicle_non_distribution_usage`
- `set_price_list_item`
- `update_customer`
- `update_customer_site`
- `update_delivery_note_settings`
- `void_vehicle_non_distribution_usage`

These include sensitive commercial pricing and finance operations. Do not grant dispatcher, safety_manager or a future finance_manager access without a per-operation business decision and tests.

### Owner + fleet_manager + dispatcher

The following RPCs include dispatcher in the inspected allowlist:

- `activate_daily_work_plan`
- `allocate_work_order_line_to_shipment_line`
- `attach_daily_work_plan_tasks`
- `attach_daily_work_stop_shipment_stops`
- `complete_delivery_document` (also has a separate manager-versus-assigned-driver check)
- `confirm_work_order`
- `create_customer_idempotent`
- `create_customer_site_idempotent`
- `create_daily_work_plan`
- `create_shipment`
- `create_shipment_for_customer` (both inspected overloads)
- `create_work_order`
- `detach_daily_work_stop_shipment_stop`
- `finish_trip` (also has a separate manager-versus-assigned-driver check)
- `link_shipment_customer`
- `reassign_shipment_vehicle`
- `record_daily_load_operation`
- `record_shipment_stop_result`
- `refresh_work_order_line_price_from_list`
- `release_work_order_line_allocation`
- `save_task`
- `skip_daily_work_stop` (also has a separate assigned-driver path)
- `start_daily_work_plan_trip` (also validates driver assignment)
- `start_trip_with_inspection` (also validates driver assignment)

Dispatcher inclusion is operation-specific: this list is not a blanket dispatcher entitlement to all customer, work-order or shipment data. Each RPC still needs its own same-fleet, parent/child, status, assignment and quantity validation.

## Driver-specific paths

Several RPCs combine a manager allowlist with an assigned-driver path rather than granting `driver` as a manager role:
- `start_trip_with_inspection`: owner/fleet_manager/dispatcher or the driver account linked to the task's assigned active driver.
- `start_daily_work_plan_trip`: fleet membership plus manager or assigned-driver validation in the function body.
- `finish_trip`: owner/fleet_manager/dispatcher or the trip's assigned driver.
- `complete_delivery_document`: owner/fleet_manager/dispatcher or the active assigned fleet driver.
- `skip_daily_work_stop`: owner/fleet_manager/dispatcher or the assigned driver.
- `record_shipment_stop_result`: manager path or active assigned fleet driver.

The helper `is_active_assigned_fleet_driver` binds fleet, driver, current user, driver role and active driver status. The individual RPC bodies still need review for when and how they call it and whether they snapshot/revalidate assignments under the correct locks.

## High-priority follow-up findings

1. **No finance_manager role today.** A future role requires coordinated schema constraint, invitation/role assignment, RPC allowlists, RLS, Storage, server actions, reports and audit changes. Do not add it to a broad shared allowlist.
2. **No safety_manager in these 44 allowlists.** Verify safety-domain RPCs and compliance-document review/revocation paths separately; do not infer that UI access alone authorizes the database operation.
3. **Assigned-driver checks are mixed into selected RPC bodies.** Add explicit positive and negative integration tests for correct assigned driver, wrong driver, inactive driver, driver from another fleet, revoked membership and changed assignment during a concurrent write.
4. **The helper membership check has no status column to test.** In this schema snapshot, membership is present/absent and role-valued. Any future suspension/expiry semantics must be represented explicitly and applied consistently to helper functions and RLS.
5. **SECURITY DEFINER advisor warning remains.** It is expected for intentional RPCs only if every RPC is explicitly authorized and scoped. The warning is not resolved by the structural checks above; review each signature and keep service-only/legacy overloads non-executable by anon/authenticated.
6. **Function source checks are not behavior tests.** Add role matrix tests that invoke each sensitive RPC with allowed and denied identities, including cross-fleet IDs, stale membership, malformed payloads, terminal states and concurrency.

## No changes made

This inventory is documentation only. No SQL, schema, function, grant, RLS, Storage, Auth, user, business data, Edge Function, deployment, merge or Production change was performed.
