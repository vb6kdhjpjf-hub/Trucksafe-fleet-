-- Align report GPS distance with the trip dossier: ignore long sampling gaps and implausible jumps.
begin;

create or replace function public.get_trip_distance_summaries(p_fleet_id uuid,p_trip_ids uuid[])
returns table(trip_id uuid,distance_km double precision,point_count bigint)
language sql
stable
set search_path to ''
as $function$
  with valid_points as (
    select
      tl.trip_id,
      tl.latitude,
      tl.longitude,
      tl.recorded_at,
      lag(tl.latitude) over (partition by tl.trip_id order by tl.recorded_at,tl.id) as previous_latitude,
      lag(tl.longitude) over (partition by tl.trip_id order by tl.recorded_at,tl.id) as previous_longitude,
      lag(tl.recorded_at) over (partition by tl.trip_id order by tl.recorded_at,tl.id) as previous_recorded_at
    from public.trip_locations tl
    join public.trips t on t.id=tl.trip_id
    where t.fleet_id=p_fleet_id
      and t.id=any(coalesce(p_trip_ids,array[]::uuid[]))
      and tl.latitude between -90 and 90
      and tl.longitude between -180 and 180
      and tl.recorded_at is not null
  ),
  segments as (
    select
      trip_id,
      extract(epoch from (recorded_at-previous_recorded_at))/60.0 as gap_minutes,
      6371.0*2.0*asin(sqrt(least(1.0,greatest(0.0,
        power(sin(radians(latitude-previous_latitude)/2.0),2)
        +cos(radians(previous_latitude))*cos(radians(latitude))
        *power(sin(radians(longitude-previous_longitude)/2.0),2)
      )))) as segment_distance_km
    from valid_points
    where previous_recorded_at is not null
      and previous_latitude between -90 and 90
      and previous_longitude between -180 and 180
  ),
  accepted_segments as (
    select trip_id,segment_distance_km
    from segments
    where gap_minutes>0
      and gap_minutes<=15
      and segment_distance_km/(gap_minutes/60.0)<=160
  ),
  point_counts as (
    select trip_id,count(*)::bigint as point_count
    from valid_points
    group by trip_id
  ),
  distance_sums as (
    select trip_id,sum(segment_distance_km)::double precision as distance_km
    from accepted_segments
    group by trip_id
  )
  select
    pc.trip_id,
    case when pc.point_count>=2 then ds.distance_km else null end,
    pc.point_count
  from point_counts pc
  left join distance_sums ds on ds.trip_id=pc.trip_id;
$function$;

commit;
