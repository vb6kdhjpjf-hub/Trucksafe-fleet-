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

The inspected financial/commercial tables all have RLS enabled and forced. They have no direct authenticated INSERT, UPDATE, or DELETE table privileges; mutations are routed through SECURITY DEFINER RPCs. Their current SELECT policies are:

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
