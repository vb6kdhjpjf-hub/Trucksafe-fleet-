# Trip and live-map authorization review — 7 December 2026

Status: read-only catalog inspection of the dedicated TruckSafe Fleet Test project, plus source review. No SQL writes, schema changes, hosted Test mutations, Production access, merge, or deployment were performed.

## Scope and method

- Project: `TruckSafe Fleet Test` (`yxxrgblpqzhnnyojbwcr`), reported `ACTIVE_HEALTHY` at inspection.
- Queried PostgreSQL catalogs only: `pg_class`, `pg_policies`, `pg_proc`, `pg_namespace`, and effective function privileges.
- Reviewed candidate source at PR #29 head `d5bdfdcc82c40f03147f3ab5d23130e0126db268`, especially `app/map/page.js` and the trip/map RPC migration.
- This is evidence for Test only. Production policy equivalence is not established.

## Observed table policies in Test

| Table | RLS | SELECT policy | INSERT policy |
|---|---|---|---|
| `trips` | enabled; not forced | `trips_select_member`: owner, fleet_manager, dispatcher, safety_manager; or the driver whose `drivers.user_id = auth.uid()` is assigned to that trip | no authenticated INSERT policy observed |
| `trip_locations` | enabled; not forced | `trip_locations_select_member`: same four fleet roles; or the authenticated user assigned as the trip's driver | `trip_locations_insert_authorized`: active trip, matching trip driver, active driver row, driver user equals `auth.uid()`, and active fleet membership |
| `drivers` | enabled; not forced | the four fleet roles, or a fleet member reading their own driver row | manager-only |
| `vehicles` | enabled; not forced | the four fleet roles, or a driver whose vehicle is assigned directly or through an active task | manager-only |

For `trips` and `trip_locations`, no authenticated UPDATE or DELETE policy was observed. Authenticated table grants exist, but RLS has no matching write policy for those operations; the grant alone does not bypass RLS for ordinary authenticated users.

The role arrays in the observed policies are explicit. The `driver` role is not included in the fleet-wide role list; it receives access only through the assigned-driver branch.

## Map/history RPCs

The following functions were present and inspected:

- `get_active_trip_map_data(uuid)`
- `get_latest_trip_locations(uuid)`
- `get_trip_history_data(uuid, uuid[])`

All three were observed as SECURITY INVOKER (not SECURITY DEFINER), with an empty configured search path. Effective privileges in Test:
- `anon`: EXECUTE denied
- `authenticated`: EXECUTE allowed

Because these functions execute as the caller, their table reads remain subject to the same underlying RLS policies. The anon revocation is consistent with the tracked hardening migration `20261128175432_revoke_anon_execute_trip_map_history_rpcs.sql`.

## Candidate map page review

`app/map/page.js`:
- obtains the signed-in session and resolves a single verified fleet workspace before loading records;
- queries active trips with an explicit `fleet_id` and `status = active` filter;
- queries GPS history/latest point by the selected trip ID, not by an unscoped fleet-wide location query;
- selects only the fields needed for map display;
- clears cached GPS state on logout/account change and rejects stale auth/fleet/request generations;
- labels road events as demonstration-only and does not represent them as verified traffic or safe-route guidance.

The database RLS is the actual authorization boundary. Client-side fleet filters and UI visibility are defense-in-depth, not substitutes for RLS.

## Findings and disposition

**No cross-driver GPS disclosure was demonstrated in the inspected Test catalog.** The observed policy design gives fleet-wide visibility to the four named management roles and assignment-scoped visibility to drivers. GPS insertion is restricted to the active assigned driver.

**No speculative policy changes were made.** In particular, do not broaden the driver role or convert the RPCs to SECURITY DEFINER.

Remaining release gates:
1. Capture the same catalog/policy/function-privilege inventory from Production using an approved read-only connection and compare exact definitions before release.
2. Run signed-user behavioral tests for owner, fleet_manager, dispatcher, safety_manager, assigned driver, and unassigned driver against isolated fixtures. Verify that the assigned driver sees only their trip and location history, and that an unassigned driver cannot read another driver's trip, GPS points, or history RPC output.
3. Keep Production untouched until a separate reviewed migration/reconciliation plan and explicit approval exist.
4. Complete real-device iPhone GPS permission, stale-location, offline, and logout/account-switch acceptance.

**Conclusion:** Test's current RLS and invoker RPC setup is consistent with the intended fleet-manager versus assigned-driver visibility model. This is not a Production security certification and does not change the routing gate.
