-- Full-to-full fuel consumption and cost model. Test-only until reviewed and merged.
begin;

alter table public.fuel_entries
  add column if not exists tank_fill_status text;

alter table public.fuel_entries
  add constraint fuel_entries_tank_fill_status_check
  check (tank_fill_status is null or tank_fill_status in ('full','partial'));

create index if not exists fuel_entries_vehicle_fuel_time_idx
  on public.fuel_entries(vehicle_id,fuel_type,occurred_at,id);

create or replace view public.vehicle_fuel_efficiency
with (security_invoker = true)
as
with full_fills as (
  select
    f.id,
    f.fleet_id,
    f.vehicle_id,
    f.fuel_type,
    f.occurred_at,
    f.odometer_km,
    lag(f.id) over w as previous_full_fill_id,
    lag(f.occurred_at) over w as previous_full_fill_at,
    lag(f.odometer_km) over w as previous_full_odometer_km
  from public.fuel_entries f
  where f.tank_fill_status='full'
    and f.fuel_type in ('diesel','gasoline')
  window w as (partition by f.vehicle_id,f.fuel_type order by f.occurred_at,f.id)
),
closed_periods as (
  select *
  from full_fills
  where previous_full_fill_id is not null
),
period_totals as (
  select
    p.id as closing_full_fill_id,
    p.fleet_id,
    p.vehicle_id,
    p.fuel_type,
    p.previous_full_fill_id as opening_full_fill_id,
    p.previous_full_fill_at as period_start_at,
    p.occurred_at as period_end_at,
    p.previous_full_odometer_km as start_odometer_km,
    p.odometer_km as end_odometer_km,
    count(f.id)::integer as fill_count,
    coalesce(sum(f.liters),0)::numeric(16,3) as consumed_liters,
    coalesce(sum(f.total_amount),0)::numeric(16,2) as fuel_cost_ils,
    count(*) filter (where f.tank_fill_status is null)::integer as unclassified_fill_count,
    count(*) filter (where f.odometer_km<p.previous_full_odometer_km or f.odometer_km>p.odometer_km)::integer as out_of_range_odometer_count
  from closed_periods p
  join public.fuel_entries f
    on f.vehicle_id=p.vehicle_id
   and f.fuel_type=p.fuel_type
   and f.occurred_at>p.previous_full_fill_at
   and f.occurred_at<=p.occurred_at
  group by p.id,p.fleet_id,p.vehicle_id,p.fuel_type,p.previous_full_fill_id,
    p.previous_full_fill_at,p.occurred_at,p.previous_full_odometer_km,p.odometer_km
)
select
  closing_full_fill_id,
  opening_full_fill_id,
  fleet_id,
  vehicle_id,
  fuel_type,
  period_start_at,
  period_end_at,
  start_odometer_km,
  end_odometer_km,
  (end_odometer_km-start_odometer_km)::numeric(14,3) as distance_km,
  fill_count,
  consumed_liters,
  fuel_cost_ils,
  case when end_odometer_km>start_odometer_km
    then round(consumed_liters*100/(end_odometer_km-start_odometer_km),3) end as liters_per_100km,
  case when end_odometer_km>start_odometer_km
    then round(fuel_cost_ils/(end_odometer_km-start_odometer_km),4) end as fuel_cost_per_km_ils,
  unclassified_fill_count,
  out_of_range_odometer_count,
  case
    when period_end_at<=period_start_at then 'invalid_time_range'
    when end_odometer_km<=start_odometer_km then 'invalid_odometer'
    when unclassified_fill_count>0 then 'needs_review'
    when out_of_range_odometer_count>0 then 'invalid_odometer'
    else 'verified'
  end as data_quality
from period_totals;

comment on view public.vehicle_fuel_efficiency is
  'Full-to-full fuel efficiency by vehicle and fuel type. Includes every fill after the opening full tank through and including the closing full tank. Historical unclassified fills are flagged for review.';

revoke all on public.vehicle_fuel_efficiency from anon,authenticated;
grant select on public.vehicle_fuel_efficiency to authenticated;

commit;
