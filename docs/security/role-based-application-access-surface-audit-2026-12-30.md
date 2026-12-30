# Role-based application access surface audit — 2026-12-30

## Scope and evidence

Read-only inspection of the application page components on branch `docs/shipment-active-trip-binding-review-2026-12-30`. This is a sampled UI access audit, not a complete server/API/RLS authorization proof. The role model observed in the current database review contains `owner`, `fleet_manager`, `dispatcher`, `safety_manager`, and `driver`; there is no supported `finance_manager` role in the current fleet_members role constraint.

## Observed page-level role gates

| Surface | Observed UI access | Notes |
|---|---|---|
| Customers | Owner/fleet_manager/dispatcher view; owner/fleet_manager master-data edits; broader manager action set includes dispatcher | Consistent with dispatch customer operations, but edit vs create/archive actions should remain distinct server capabilities. |
| Daily work | Owner/fleet_manager/dispatcher manage plans and assignments; assigned driver can execute own plan/trip | Driver execution is deliberately narrower than plan administration. |
| Delivery acceptance | Owner/fleet_manager/dispatcher and driver can submit stop result; UI enables based on those four roles | RPC remains authoritative; active-trip binding gap separately documented in PR #120. |
| Compliance documents | Owner/fleet_manager/safety_manager manage, review and archive documents | Appropriate safety separation; active-trip revocation race is separately documented in PR #107. |
| Drivers | Owner/fleet_manager manage driver records, invitations and recovery | No dispatcher driver-master-data write in this page. |
| Fuel | Owner/fleet_manager only | Current fuel RLS also limits authenticated fuel entry reads/inserts to owner/fleet_manager; finance role is not supported. |
| Incidents | Owner/fleet_manager/safety_manager resolve incidents | Verify reporting/read access and server-side resolution RPC separately. |
| Maintenance | Owner/fleet_manager manage maintenance and financial records | Finance-related controls are currently coupled to fleet-management role; no finance-manager read/write distinction. |
| Price lists | Owner/fleet_manager/dispatcher can view; owner/fleet_manager can mutate | Dispatcher read-only is explicit in UI. |
| Reports | Owner/fleet_manager only | Potentially too restrictive for future finance/safety roles, but report data includes mixed sensitive operational/financial content; split reports by capability before broadening. |
| Shipments | Owner/fleet_manager/dispatcher manage; owner/fleet_manager can override delivery-signature exceptions and adjust/cancel issued documents | Exception/adjustment authority is narrower than dispatch operations. |
| Special equipment | Owner/fleet_manager only | Safety review and equipment assignment access should be checked against server/RPC policy. |
| Tasks | Owner/fleet_manager/dispatcher manage; assigned driver can operate own trip | UI role gate is distinct from database trip-start/finish authorization. |
| Trip costs | Owner/fleet_manager only | Financial entry and allocation are not currently exposed to a finance-manager role. |

## Key findings

1. **Finance manager is a product-role gap, not a UI-only omission.** The current database role constraint does not include `finance_manager`. Do not add the string to page allowlists alone: membership constraints, RLS policies, RPC role checks, invitation/role-management flows, report data, audit events and tests must change together.
2. **Financial access is not a single blanket capability.** Fuel entries, trip costs/allocations, maintenance financials, price lists and work orders have different sensitivity and write semantics. A future finance role should receive explicit resource/action capabilities (for example, view cost reports vs create/allocate costs vs edit price lists), not blanket access to all fleet or safety data.
3. **Dispatcher access is intentionally uneven.** Dispatchers can operate customer, task, shipment and daily-plan workflows, but cannot manage driver master data, fuel entries, maintenance financials, or trip costs in the sampled pages. Preserve these distinctions unless an explicit business requirement justifies a change.
4. **Safety manager access is narrow and domain-specific.** It is enabled for compliance-document management and incident resolution, but not generally for fleet, commercial or finance operations.
5. **Client-side gates are not security boundaries.** This review establishes only which controls/pages are hidden or blocked in the sampled components. Every sensitive read/write must still be enforced by server-side route/action authorization, SECURITY DEFINER RPC role checks, RLS and storage policies. Follow-up must trace each page's data requests to its authoritative server boundary and test cross-role denial.
6. **Reports need capability separation.** The current reports page is owner/fleet_manager only. Before granting finance or safety access, separate financial, driver, safety and operational report datasets/queries and apply least-privilege server-side filtering.

## Required follow-up before role implementation

- Inventory every app route, API route, server action, Edge Function, RPC, table policy and Storage policy; map each operation to an explicit role/action matrix.
- Confirm current database role constraint and every role-sensitive RPC predicate from live Test read-only metadata.
- Define a capability matrix for owner, fleet_manager, dispatcher, driver and safety_manager, then separately propose finance_manager capabilities by resource and action.
- Add finance role only through a coordinated migration, membership-management flow, server authorization, RLS/RPC policy changes, audit behavior and negative/positive tests.
- Add cross-role integration tests for direct RPC/API calls, not only hidden UI controls; include cross-fleet identifiers and stale/revoked membership.
- Preserve owner emergency authority and explicit audit reasons for sensitive exceptions; avoid granting finance access to safety-document or driver identity operations by implication.

## Safety and limitations

Documentation only. No application runtime, schema, policy, grant, RPC, Auth, Storage, data, Edge Function, deployment, merge or Production changes were made. The findings above are grounded in sampled UI code and the existing Test role-model review; they do not claim a complete authorization audit.


## Sampled server-boundary checks

A follow-up read-only pass inspected the central API membership helper and the four current Next.js API route files:

- `resolveFleetApiAccess` resolves an authenticated fleet membership, rejects invalid/unsupported roles, and supports explicit allowed-role lists. `SUPPORTED_FLEET_ROLES` currently contains only owner, fleet_manager, dispatcher, safety_manager and driver.
- `ptv-profile-check` and `ptv-routing-check` use the shared helper with owner/fleet_manager allowlists and apply a database-backed per-user quota before provider diagnostics.
- `truck-route` uses the shared authenticated membership gate, fleet-scoped vehicle/equipment/restriction reads and a per-user quota before provider routing. The route handler keeps HERE locked unless separately configured.
- `file-scan-upload` uses the shared membership gate, then applies target-specific role checks and same-fleet object checks for vehicle, compliance, incident and delivery-proof uploads. Signed reads require a clean scan job and a fleet-prefixed path; the final signed URL request is made with the caller's RLS-scoped client.
- `invite-driver` is the only Edge Function in the inspected repository tree. Its current code validates the JWT and owner/fleet_manager membership, but still has wildcard CORS, unbounded JSON parsing, a non-atomic Auth/member/driver saga and unchecked compensation calls. These lifecycle findings are separately detailed in PR #117; this pass did not change the Edge Function.

These samples provide positive evidence of centralized API membership checks and resource-specific upload authorization, but they do not establish complete authorization coverage for all RPCs, database policies, Storage object reads, or client-triggered operations. The route inventory and negative tests in the required follow-up remain necessary.
