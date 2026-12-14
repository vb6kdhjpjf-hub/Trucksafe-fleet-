-- Restrict fleet-wide trip/map reads to management roles.
-- Drivers may read only their own assigned trips while their fleet membership exists.
-- Keep membership revocation immediate for trip, GPS, driver and roster visibility.

drop policy if exists trips_select_member on public.trips;
create policy trips_select_member
on public.trips
for select
to authenticated
using (
  private.has_fleet_role(
    fleet_id,
    array['owner', 'fleet_manager', 'dispatcher', 'safety_manager']::text[]
  )
  or (
    private.is_fleet_member(fleet_id)
    and exists (
      select 1
      from public.drivers d
      where d.id = trips.driver_id
        and d.fleet_id = trips.fleet_id
        and d.user_id = (select auth.uid())
    )
  )
);

drop policy if exists trip_locations_select_member on public.trip_locations;
create policy trip_locations_select_member
on public.trip_locations
for select
to authenticated
using (
  exists (
    select 1
    from public.trips t
    where t.id = trip_locations.trip_id
      and t.driver_id = trip_locations.driver_id
      and (
        private.has_fleet_role(
          t.fleet_id,
          array['owner', 'fleet_manager', 'dispatcher', 'safety_manager']::text[]
        )
        or (
          private.is_fleet_member(t.fleet_id)
          and exists (
            select 1
            from public.drivers d
            where d.id = t.driver_id
              and d.fleet_id = t.fleet_id
              and d.user_id = (select auth.uid())
          )
        )
      )
  )
);

-- Do not expose every driver's personal/operational record to all fleet members.
drop policy if exists drivers_select_member on public.drivers;
create policy drivers_select_member
on public.drivers
for select
to authenticated
using (
  private.has_fleet_role(
    fleet_id,
    array['owner', 'fleet_manager', 'dispatcher', 'safety_manager']::text[]
  )
  or (
    private.is_fleet_member(fleet_id)
    and user_id = (select auth.uid())
  )
);

-- Full membership rosters are limited to owners and fleet managers.
-- Every member can still resolve their own membership row.
drop policy if exists fleet_members_select_member on public.fleet_members;
create policy fleet_members_select_member
on public.fleet_members
for select
to authenticated
using (
  private.has_fleet_role(
    fleet_id,
    array['owner', 'fleet_manager']::text[]
  )
  or user_id = (select auth.uid())
);
