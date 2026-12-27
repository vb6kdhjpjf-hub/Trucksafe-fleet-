-- Prevent allocating shared trip costs when a linked customer stop has no cargo-line snapshot
-- or has a partial-delivery result whose remaining physical cargo is not modeled safely.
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
 -- Match the live function independent of pg_get_functiondef whitespace formatting.
 v_anchor:='(^|[[:space:]])(if exists[[:space:]]*[(][[:space:]]*select 1 from public.daily_work_stop_shipment_stops a[[:space:]]+join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id[[:space:]]+join public.shipment_stop_lines sl)';
 if regexp_count(v_definition,v_anchor)<>1 then
  raise exception 'Expected exactly one cargo-weight validation anchor in trip cost allocation function';
 end if;
 v_guard:=E' if exists(\n  select 1 from public.daily_work_stop_shipment_stops a\n  join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id\n  join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id and ss.shipment_id=a.shipment_id\n  where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id and ss.status=''partially_completed''\n ) then\n  raise exception ''Automatic cost allocation is blocked for partial deliveries until the remaining physical cargo can be verified'';\n end if;\n if exists(\n  select 1 from public.daily_work_stop_shipment_stops a\n  join public.daily_work_stops d on d.fleet_id=a.fleet_id and d.id=a.daily_work_stop_id\n  join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id and ss.shipment_id=a.shipment_id\n  where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id\n   and not exists(\n    select 1 from public.shipment_stop_lines sl\n    where sl.fleet_id=a.fleet_id and sl.shipment_id=a.shipment_id and sl.stop_id=a.shipment_stop_id\n   )\n ) then\n  raise exception ''Every linked customer delivery must contain at least one cargo line before automatic cost allocation'';\n end if;\n';
 v_updated:=regexp_replace(v_definition,v_anchor,E'\\1'||v_guard||E'\\2');
 if v_updated=v_definition or position('Every linked customer delivery must contain at least one cargo line' in v_updated)=0 then
  raise exception 'Could not insert cargo-line validation into trip cost allocation function';
 end if;
 execute v_updated;
end;
$patch$;
commit;
