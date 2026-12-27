-- Prevent allocating shared trip costs when a linked customer stop has no cargo-line snapshot
-- or a partial-delivery result whose remaining physical cargo is not modeled safely.
begin;
do $patch$
declare
 v_definition text;
 v_updated text;
 v_anchor text;
 v_guard text;
begin
 v_definition:=pg_get_functiondef('public.allocate_trip_cost_by_route_distance(uuid,uuid)'::regprocedure);
 if position('Every linked customer delivery must contain at least one cargo line' in v_definition)>0 then
  return;
 end if;
 v_anchor:=E' if exists(select 1 from public.daily_work_stop_shipment_stops a\\n   join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id\\n   join public.shipment_stop_lines sl';
 v_guard:=E' if exists(\\n  select 1 from public.daily_work_stop_shipment_stops a\\n  join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id\\n  join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id and ss.shipment_id=a.shipment_id\\n  where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id and ss.status=''partially_completed''\\n ) then\\n  raise exception ''Automatic cost allocation is blocked for partial deliveries until the remaining physical cargo can be verified'';\\n end if;\\n if exists(\\n  select 1 from public.daily_work_stop_shipment_stops a\\n  join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id\\n  join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id and ss.shipment_id=a.shipment_id\\n  where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id\\n   and not exists(\\n    select 1 from public.shipment_stop_lines sl\\n    where sl.fleet_id=a.fleet_id and sl.shipment_id=a.shipment_id and sl.stop_id=a.shipment_stop_id\\n   )\\n ) then\\n  raise exception ''Every linked customer delivery must contain at least one cargo line before automatic cost allocation'';\\n end if;\\n';
 v_updated:=replace(v_definition,v_anchor,v_guard||v_anchor);
 if v_updated=v_definition then
  raise exception 'Could not locate cargo-weight validation in trip cost allocation function';
 end if;
 execute v_updated;
end;
$patch$;
commit;
