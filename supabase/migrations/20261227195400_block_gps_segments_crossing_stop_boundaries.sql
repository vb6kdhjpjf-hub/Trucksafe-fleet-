-- Fail closed when a GPS segment crosses a customer-stop boundary.
-- The current allocator assigns a whole segment to the leg containing its endpoint.
-- Until interpolation is implemented, reject boundary-crossing segments rather than misstate customer distance.
begin;
do $patch$
declare
 v_definition text;
 v_updated text;
 v_anchor text;
 v_anchor_count integer;
 v_guard text;
begin
 v_definition:=pg_get_functiondef('public.allocate_trip_cost_by_route_distance(uuid,uuid)'::regprocedure);
 if position('GPS segment crosses a customer-stop boundary' in v_definition)>0 then
  return;
 end if;
 v_anchor:=' if not private.trip_cost_gps_coverage_ok(v_trip.id,v_plan.id,v_trip.started_at,v_trip.ended_at) then';
 v_anchor_count:=regexp_count(v_definition,' if not private[.]trip_cost_gps_coverage_ok[(]v_trip[.]id,v_plan[.]id,v_trip[.]started_at,v_trip[.]ended_at[)] then');
 if v_anchor_count<>1 then
  raise exception 'Expected exactly one GPS coverage guard in trip cost allocation function';
 end if;
 v_guard:=
 E' if exists(\n'
 || E'  with gps_pairs as (\n'
 || E'   select recorded_at,lag(recorded_at) over(order by recorded_at,id) previous_at\n'
 || E'   from public.trip_locations where trip_id=v_trip.id\n'
 || E'  )\n'
 || E'  select 1 from gps_pairs p\n'
 || E'  join public.daily_work_stops d on d.fleet_id=p_fleet_id and d.plan_id=v_plan.id\n'
 || E'  where p.previous_at<d.completed_at and p.recorded_at>d.completed_at\n'
 || E' ) then\n'
 || E'  raise exception ''GPS segment crosses a customer-stop boundary; automatic allocation is blocked to avoid assigning distance to the wrong customer'';\n'
 || E' end if;\n';
 v_updated:=replace(v_definition,v_anchor,v_guard||v_anchor);
 if v_updated=v_definition then
  raise exception 'Could not add GPS stop-boundary validation';
 end if;
 execute v_updated;
end;
$patch$;
commit;
