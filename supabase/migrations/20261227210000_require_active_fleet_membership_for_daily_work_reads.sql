begin;

-- A driver assignment is not, by itself, an active authorization.
-- Keep driver-visible daily-work data scoped to current fleet membership.
drop policy if exists daily_load_events_select_member on public.daily_load_events;
create policy daily_load_events_select_member
 on public.daily_load_events for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or (
   private.is_fleet_member(fleet_id)
   and exists (
    select 1
    from public.daily_work_plans p
    join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
    where p.id=daily_load_events.plan_id
      and p.fleet_id=daily_load_events.fleet_id
      and d.user_id=(select auth.uid())
   )
  )
 );

drop policy if exists daily_work_plan_tasks_select_member on public.daily_work_plan_tasks;
create policy daily_work_plan_tasks_select_member
 on public.daily_work_plan_tasks for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or (
   private.is_fleet_member(fleet_id)
   and exists (
    select 1
    from public.daily_work_plans p
    join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
    where p.id=daily_work_plan_tasks.plan_id
      and p.fleet_id=daily_work_plan_tasks.fleet_id
      and d.user_id=(select auth.uid())
   )
  )
 );

drop policy if exists daily_work_plans_select_member on public.daily_work_plans;
create policy daily_work_plans_select_member
 on public.daily_work_plans for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or (
   private.is_fleet_member(fleet_id)
   and exists (
    select 1 from public.drivers d
    where d.id=daily_work_plans.driver_id
      and d.fleet_id=daily_work_plans.fleet_id
      and d.user_id=(select auth.uid())
   )
  )
 );

drop policy if exists daily_work_stop_shipment_stops_select_members on public.daily_work_stop_shipment_stops;
create policy daily_work_stop_shipment_stops_select_members
 on public.daily_work_stop_shipment_stops for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or (
   private.is_fleet_member(fleet_id)
   and exists (
    select 1
    from public.daily_work_stops dws
    join public.daily_work_plans dwp
      on dwp.id=dws.plan_id and dwp.fleet_id=dws.fleet_id
    join public.drivers d
      on d.id=dwp.driver_id and d.fleet_id=dwp.fleet_id
    where dws.id=daily_work_stop_shipment_stops.daily_work_stop_id
      and dws.fleet_id=daily_work_stop_shipment_stops.fleet_id
      and d.user_id=(select auth.uid())
   )
  )
 );

drop policy if exists daily_work_stop_status_events_select_authorized on public.daily_work_stop_status_events;
create policy daily_work_stop_status_events_select_authorized
 on public.daily_work_stop_status_events for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or (
   private.is_fleet_member(fleet_id)
   and exists (
    select 1
    from public.daily_work_plans p
    join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
    where p.id=daily_work_stop_status_events.plan_id
      and p.fleet_id=daily_work_stop_status_events.fleet_id
      and d.user_id=(select auth.uid())
   )
  )
 );

drop policy if exists daily_work_stops_select_member on public.daily_work_stops;
create policy daily_work_stops_select_member
 on public.daily_work_stops for select to authenticated
 using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or (
   private.is_fleet_member(fleet_id)
   and exists (
    select 1
    from public.daily_work_plans p
    join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
    where p.id=daily_work_stops.plan_id
      and p.fleet_id=daily_work_stops.fleet_id
      and d.user_id=(select auth.uid())
   )
  )
 );

commit;
