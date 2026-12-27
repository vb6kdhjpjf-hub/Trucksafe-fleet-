begin;

-- An inactive driver account must not retain read access merely because its
-- fleet_members row still exists. The helper verifies current membership,
-- the driver-to-user link, driver role, and active driver status.
-- Manager/safety access remains governed by the existing role checks.

drop policy if exists daily_load_events_select_member on public.daily_load_events;
create policy daily_load_events_select_member
 on public.daily_load_events for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
   select 1 from public.daily_work_plans p
   join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
   where p.id=daily_load_events.plan_id
     and p.fleet_id=daily_load_events.fleet_id
     and private.is_active_assigned_fleet_driver(p.fleet_id,d.id)
  )
 );

drop policy if exists daily_work_plan_tasks_select_member on public.daily_work_plan_tasks;
create policy daily_work_plan_tasks_select_member
 on public.daily_work_plan_tasks for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
   select 1 from public.daily_work_plans p
   join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
   where p.id=daily_work_plan_tasks.plan_id
     and p.fleet_id=daily_work_plan_tasks.fleet_id
     and private.is_active_assigned_fleet_driver(p.fleet_id,d.id)
  )
 );

drop policy if exists daily_work_plans_select_member on public.daily_work_plans;
create policy daily_work_plans_select_member
 on public.daily_work_plans for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or private.is_active_assigned_fleet_driver(fleet_id,driver_id)
 );

drop policy if exists daily_work_stop_shipment_stops_select_members on public.daily_work_stop_shipment_stops;
create policy daily_work_stop_shipment_stops_select_members
 on public.daily_work_stop_shipment_stops for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
   select 1
   from public.daily_work_stops dws
   join public.daily_work_plans dwp on dwp.id=dws.plan_id and dwp.fleet_id=dws.fleet_id
   where dws.id=daily_work_stop_shipment_stops.daily_work_stop_id
     and dws.fleet_id=daily_work_stop_shipment_stops.fleet_id
     and private.is_active_assigned_fleet_driver(dwp.fleet_id,dwp.driver_id)
  )
 );

drop policy if exists daily_work_stop_status_events_select_authorized on public.daily_work_stop_status_events;
create policy daily_work_stop_status_events_select_authorized
 on public.daily_work_stop_status_events for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
   select 1 from public.daily_work_plans p
   where p.id=daily_work_stop_status_events.plan_id
     and p.fleet_id=daily_work_stop_status_events.fleet_id
     and private.is_active_assigned_fleet_driver(p.fleet_id,p.driver_id)
  )
 );

drop policy if exists daily_work_stops_select_member on public.daily_work_stops;
create policy daily_work_stops_select_member
 on public.daily_work_stops for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
   select 1 from public.daily_work_plans p
   where p.id=daily_work_stops.plan_id
     and p.fleet_id=daily_work_stops.fleet_id
     and private.is_active_assigned_fleet_driver(p.fleet_id,p.driver_id)
  )
 );

drop policy if exists fleet_documents_read_scoped on public.fleet_compliance_documents;
create policy fleet_documents_read_scoped
 on public.fleet_compliance_documents for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','safety_manager']::text[])
  or (
   entity_type='driver' and archived_at is null and driver_id is not null
   and private.is_active_assigned_fleet_driver(fleet_id,driver_id)
  )
 );

drop policy if exists incidents_select_member on public.incidents;
create policy incidents_select_member
 on public.incidents for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
   select 1 from public.drivers d
   where d.fleet_id=incidents.fleet_id
     and private.is_active_assigned_fleet_driver(incidents.fleet_id,d.id)
     and (
      d.id=incidents.driver_id
      or incidents.created_by=(select auth.uid())
      or exists (
       select 1 from public.vehicles v
       where v.id=incidents.vehicle_id
         and v.fleet_id=incidents.fleet_id
         and v.assigned_driver_id=d.id
      )
      or exists (
       select 1 from public.tasks t
       where t.fleet_id=incidents.fleet_id
         and t.assigned_vehicle_id=incidents.vehicle_id
         and t.assigned_driver_id=d.id
         and t.status=any(array['pending','assigned','in_progress']::text[])
      )
     )
  )
 );

drop policy if exists inspections_select_member on public.inspections;
create policy inspections_select_member
 on public.inspections for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or private.is_active_assigned_fleet_driver(fleet_id,driver_id)
 );

drop policy if exists maintenance_select_member on public.maintenance_records;
create policy maintenance_select_member
 on public.maintenance_records for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
   select 1 from public.drivers d
   where d.fleet_id=maintenance_records.fleet_id
     and private.is_active_assigned_fleet_driver(maintenance_records.fleet_id,d.id)
     and (
      exists (
       select 1 from public.vehicles v
       where v.id=maintenance_records.vehicle_id
         and v.fleet_id=maintenance_records.fleet_id
         and v.assigned_driver_id=d.id
      )
      or exists (
       select 1 from public.tasks t
       where t.fleet_id=maintenance_records.fleet_id
         and t.assigned_vehicle_id=maintenance_records.vehicle_id
         and t.assigned_driver_id=d.id
         and t.status=any(array['pending','assigned','in_progress']::text[])
      )
     )
  )
 );

drop policy if exists tasks_select_member on public.tasks;
create policy tasks_select_member
 on public.tasks for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or private.is_active_assigned_fleet_driver(fleet_id,assigned_driver_id)
 );

drop policy if exists trip_locations_select_member on public.trip_locations;
create policy trip_locations_select_member
 on public.trip_locations for select to authenticated
 using (
  exists (
   select 1 from public.trips t
   where t.id=trip_locations.trip_id
     and t.driver_id=trip_locations.driver_id
     and (
      private.has_fleet_role(t.fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
      or private.is_active_assigned_fleet_driver(t.fleet_id,t.driver_id)
     )
  )
 );

drop policy if exists trips_select_member on public.trips;
create policy trips_select_member
 on public.trips for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or private.is_active_assigned_fleet_driver(fleet_id,driver_id)
 );

drop policy if exists vehicles_select_member on public.vehicles;
create policy vehicles_select_member
 on public.vehicles for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
   select 1 from public.drivers d
   where d.fleet_id=vehicles.fleet_id
     and private.is_active_assigned_fleet_driver(vehicles.fleet_id,d.id)
     and (
      d.id=vehicles.assigned_driver_id
      or exists (
       select 1 from public.tasks t
       where t.fleet_id=vehicles.fleet_id
         and t.assigned_vehicle_id=vehicles.id
         and t.assigned_driver_id=d.id
         and t.status=any(array['pending','assigned','in_progress']::text[])
      )
     )
  )
 );

commit;
