-- Refuse automatic cost allocation when GPS coverage is incomplete or contains long sampling gaps.
begin;
create or replace function private.trip_cost_gps_coverage_ok(
 p_trip_id uuid,p_plan_id uuid,p_started_at timestamptz,p_ended_at timestamptz
)
returns boolean language sql stable set search_path=''
as $function$
 with run_stops as (
  select d.sequence_no,d.completed_at from public.daily_work_stops d where d.plan_id=p_plan_id
 ),
 ordered_stops as (
  select sequence_no,completed_at,lag(completed_at) over(order by sequence_no) previous_completed_at from run_stops
 ),
 legs as (
  select coalesce(previous_completed_at,p_started_at) leg_start,completed_at leg_end from ordered_stops
  union all select max(completed_at),p_ended_at from run_stops
 ),
 gps_pairs as (
  select recorded_at,latitude,longitude,lag(recorded_at) over(order by recorded_at) previous_at,
   lag(latitude) over(order by recorded_at) previous_latitude,lag(longitude) over(order by recorded_at) previous_longitude
  from public.trip_locations where trip_id=p_trip_id
 ),
 gps_segments as (
  select recorded_at,previous_at,recorded_at-previous_at gap,
   2*6371*asin(sqrt(least(1.0,greatest(0.0,power(sin(radians(latitude-previous_latitude)/2),2)+
    cos(radians(previous_latitude))*cos(radians(latitude))*power(sin(radians(longitude-previous_longitude)/2),2))))) distance_km
  from gps_pairs where previous_at is not null
 ),
 coverage as (
  select l.leg_start,l.leg_end,count(g.recorded_at) segment_count,max(g.gap) max_gap,sum(g.distance_km) distance_km
  from legs l left join gps_segments g on g.recorded_at>l.leg_start and g.recorded_at<=l.leg_end group by l.leg_start,l.leg_end
 )
 select coalesce((select min(recorded_at)<=p_started_at+interval '10 minutes' from public.trip_locations where trip_id=p_trip_id),false)
  and coalesce((select max(recorded_at)>=p_ended_at-interval '10 minutes' from public.trip_locations where trip_id=p_trip_id),false)
  and not exists(select 1 from coverage where leg_end<=leg_start or segment_count=0 or max_gap>interval '10 minutes' or distance_km is null or distance_km<=0);
$function$;
do $patch$
declare v_definition text; v_updated text;
begin
 v_definition:=pg_get_functiondef('public.allocate_trip_cost_by_route_distance(uuid,uuid)'::regprocedure);
 if position('private.trip_cost_gps_coverage_ok(p_trip_id' in v_definition)>0 then return; end if;
 v_updated:=replace(v_definition,' with run_stops as (',
  E' if not private.trip_cost_gps_coverage_ok(v_trip.id,v_plan.id,v_trip.started_at,v_trip.ended_at) then\n  raise exception ''GPS coverage is incomplete or contains gaps longer than 10 minutes; cost was not allocated'';\n end if;\n with run_stops as (');
 if v_updated=v_definition then raise exception 'Could not locate the trip allocation CTE insertion point'; end if;
 execute v_updated;
end;
$patch$;
commit;