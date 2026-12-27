-- Guard completion of a multi-customer route against directly attached shipments
-- that are not members of an explicitly attached route task.
begin;

create or replace function private.require_route_shipments_delivered_before_trip_completion()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.daily_work_plan_id is null
     or old.status is distinct from 'active'
     or new.status is distinct from 'completed' then
    return new;
  end if;

  -- Lock every shipment attached to a physical stop on this route, including
  -- shipments that have no task or whose task was not added to the route.
  perform 1
  from public.shipments s
  join public.daily_work_stop_shipment_stops a
    on a.fleet_id=s.fleet_id and a.shipment_id=s.id
  join public.daily_work_stops dws
    on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
  where s.fleet_id=new.fleet_id and dws.plan_id=new.daily_work_plan_id
  order by s.id
  for update of s;

  perform 1
  from public.shipment_stops st
  join public.daily_work_stop_shipment_stops a
    on a.fleet_id=st.fleet_id
   and a.shipment_id=st.shipment_id
   and a.shipment_stop_id=st.id
  join public.daily_work_stops dws
    on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
  where st.fleet_id=new.fleet_id and dws.plan_id=new.daily_work_plan_id
  order by st.shipment_id,st.sequence_no,st.id
  for update of st;

  perform 1
  from public.delivery_proofs dp
  join public.daily_work_stop_shipment_stops a
    on a.fleet_id=dp.fleet_id and a.shipment_id=dp.shipment_id and a.shipment_stop_id=dp.stop_id
  join public.daily_work_stops dws
    on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
  where dp.fleet_id=new.fleet_id and dws.plan_id=new.daily_work_plan_id
  order by dp.id
  for update of dp;

  perform 1
  from public.delivery_notes dn
  join public.daily_work_stop_shipment_stops a
    on a.fleet_id=dn.fleet_id and a.shipment_id=dn.shipment_id and a.shipment_stop_id=dn.stop_id
  join public.daily_work_stops dws
    on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
  where dn.fleet_id=new.fleet_id and dws.plan_id=new.daily_work_plan_id
  order by dn.id
  for update of dn;

  if exists (
    select 1
    from public.daily_work_stop_shipment_stops a
    join public.daily_work_stops dws
      on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
    join public.shipments s
      on s.fleet_id=a.fleet_id and s.id=a.shipment_id
    where a.fleet_id=new.fleet_id and dws.plan_id=new.daily_work_plan_id
      and (
        s.customer_id is null
        or s.assigned_driver_id is distinct from new.driver_id
        or s.assigned_vehicle_id is distinct from new.vehicle_id
        or s.status not in ('delivered','partially_delivered')
        or not exists (
          select 1 from public.shipment_stops st
          where st.fleet_id=s.fleet_id and st.shipment_id=s.id
            and st.stop_type='delivery'
        )
        or exists (
          select 1
          from public.shipment_stops st
          left join public.delivery_proofs dp
            on dp.fleet_id=st.fleet_id
           and dp.shipment_id=st.shipment_id
           and dp.stop_id=st.id
          left join public.delivery_notes dn
            on dn.fleet_id=st.fleet_id
           and dn.shipment_id=st.shipment_id
           and dn.stop_id=st.id
           and dn.proof_id=dp.id
          where st.fleet_id=s.fleet_id and st.shipment_id=s.id
            and st.stop_type='delivery'
            and (
              st.status not in ('completed','partially_completed')
              or dp.id is null
              or dn.id is null
              or not exists (
                select 1
                from public.daily_work_stop_shipment_stops assigned
                join public.daily_work_stops physical
                  on physical.fleet_id=assigned.fleet_id and physical.id=assigned.daily_work_stop_id
                where assigned.fleet_id=st.fleet_id
                  and assigned.shipment_id=st.shipment_id
                  and assigned.shipment_stop_id=st.id
                  and physical.plan_id=new.daily_work_plan_id
              )
            )
        )
      )
  ) then
    raise exception 'Cannot complete route: every directly attached customer shipment must have completed delivery evidence and a delivery note';
  end if;

  return new;
end;
$function$;

revoke all on function private.require_route_shipments_delivered_before_trip_completion() from public,anon,authenticated;

drop trigger if exists trips_require_route_shipment_delivery_evidence on public.trips;
create trigger trips_require_route_shipment_delivery_evidence
before update of status on public.trips
for each row
when (old.status is distinct from new.status and new.status='completed' and new.daily_work_plan_id is not null)
execute function private.require_route_shipments_delivered_before_trip_completion();

commit;
