begin;

create table public.vehicle_non_distribution_usage (
 id uuid primary key default gen_random_uuid(),
 fleet_id uuid not null references public.fleets(id) on delete cascade,
 vehicle_id uuid not null,
 activity_type text not null check (activity_type in ('workshop','refuelling','personal','operational','other')),
 started_at timestamptz not null,
 ended_at timestamptz not null,
 odometer_start_km numeric(14,3) not null,
 odometer_end_km numeric(14,3) not null,
 distance_km numeric(14,3) generated always as (odometer_end_km-odometer_start_km) stored,
 description text not null check (length(btrim(description)) between 3 and 500),
 status text not null default 'active' check (status in ('active','voided')),
 created_by uuid not null references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(),
 idempotency_key uuid not null,
 voided_by uuid references auth.users(id) on delete restrict,
 voided_at timestamptz,
 void_reason text,
 unique(fleet_id,id),
 unique(fleet_id,created_by,idempotency_key),
 foreign key(fleet_id,vehicle_id) references public.vehicles(fleet_id,id) on delete restrict,
 check(ended_at>started_at),
 check(odometer_start_km>=0 and odometer_end_km>odometer_start_km),
 check(distance_km<=100000),
 check((status='active' and voided_by is null and voided_at is null and void_reason is null)
    or (status='voided' and voided_by is not null and voided_at is not null and length(btrim(void_reason)) between 8 and 500))
);

create table public.vehicle_non_distribution_usage_audit (
 id bigint generated always as identity primary key,
 fleet_id uuid not null,
 usage_id uuid not null,
 event_type text not null check(event_type in ('usage_recorded','usage_voided')),
 actor_id uuid not null references auth.users(id) on delete restrict,
 details jsonb not null default '{}'::jsonb,
 created_at timestamptz not null default now(),
 foreign key(fleet_id,usage_id) references public.vehicle_non_distribution_usage(fleet_id,id) on delete restrict
);

create index vehicle_non_distribution_usage_vehicle_odometer_idx
 on public.vehicle_non_distribution_usage(fleet_id,vehicle_id,odometer_start_km,odometer_end_km)
 where status='active';
create index vehicle_non_distribution_usage_vehicle_time_idx
 on public.vehicle_non_distribution_usage(fleet_id,vehicle_id,started_at desc);

create or replace function private.prevent_overlapping_non_distribution_odometer()
returns trigger language plpgsql set search_path=''
as $function$
begin
 perform pg_advisory_xact_lock(hashtextextended(new.vehicle_id::text,0));
 if new.status='active' and exists(
  select 1 from public.vehicle_non_distribution_usage u
  where u.fleet_id=new.fleet_id and u.vehicle_id=new.vehicle_id and u.status='active'
   and u.id is distinct from new.id
   and u.odometer_start_km<new.odometer_end_km
   and u.odometer_end_km>new.odometer_start_km
 ) then
  raise exception 'Odometer range overlaps another active non-distribution usage record';
 end if;
 return new;
end;
$function$;

create trigger vehicle_non_distribution_usage_no_overlap
before insert or update of fleet_id,vehicle_id,odometer_start_km,odometer_end_km,status
on public.vehicle_non_distribution_usage
for each row execute function private.prevent_overlapping_non_distribution_odometer();

alter table public.vehicle_non_distribution_usage enable row level security;
alter table public.vehicle_non_distribution_usage force row level security;
alter table public.vehicle_non_distribution_usage_audit enable row level security;
alter table public.vehicle_non_distribution_usage_audit force row level security;

create policy vehicle_non_distribution_usage_select_managers
on public.vehicle_non_distribution_usage for select to authenticated
using(private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));
create policy vehicle_non_distribution_usage_audit_select_managers
on public.vehicle_non_distribution_usage_audit for select to authenticated
using(private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));

revoke all on public.vehicle_non_distribution_usage,public.vehicle_non_distribution_usage_audit from anon,authenticated;
grant select on public.vehicle_non_distribution_usage,public.vehicle_non_distribution_usage_audit to authenticated;

create or replace function public.create_vehicle_non_distribution_usage(
 p_fleet_id uuid,p_vehicle_id uuid,p_activity_type text,p_started_at timestamptz,p_ended_at timestamptz,
 p_odometer_start_km numeric,p_odometer_end_km numeric,p_description text,p_idempotency_key uuid
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_existing public.vehicle_non_distribution_usage%rowtype; v_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers may record non-distribution mileage'; end if;
 if p_idempotency_key is null then raise exception 'Idempotency key is required'; end if;
 if p_activity_type not in ('workshop','refuelling','personal','operational','other')
  or p_started_at is null or p_ended_at is null or p_ended_at<=p_started_at
  or p_odometer_start_km is null or p_odometer_end_km is null
  or p_odometer_start_km<0 or p_odometer_end_km<=p_odometer_start_km
  or p_odometer_end_km-p_odometer_start_km>100000
  or p_odometer_start_km<>round(p_odometer_start_km,3)
  or p_odometer_end_km<>round(p_odometer_end_km,3)
  or p_description is null or length(btrim(p_description)) not between 3 and 500 then
  raise exception 'Non-distribution mileage details are invalid';
 end if;
 if not exists(select 1 from public.vehicles v where v.fleet_id=p_fleet_id and v.id=p_vehicle_id) then
  raise exception 'Vehicle does not belong to this fleet';
 end if;
 select * into v_existing from public.vehicle_non_distribution_usage
 where fleet_id=p_fleet_id and created_by=v_actor and idempotency_key=p_idempotency_key for update;
 if found then
  if v_existing.vehicle_id<>p_vehicle_id or v_existing.activity_type<>p_activity_type
   or v_existing.started_at<>p_started_at or v_existing.ended_at<>p_ended_at
   or v_existing.odometer_start_km<>p_odometer_start_km or v_existing.odometer_end_km<>p_odometer_end_km
   or v_existing.description<>btrim(p_description) then
   raise exception 'Idempotency key was already used for a different mileage record';
  end if;
  return v_existing.id;
 end if;
 insert into public.vehicle_non_distribution_usage(
  fleet_id,vehicle_id,activity_type,started_at,ended_at,odometer_start_km,odometer_end_km,description,created_by,idempotency_key
 ) values(
  p_fleet_id,p_vehicle_id,p_activity_type,p_started_at,p_ended_at,p_odometer_start_km,p_odometer_end_km,btrim(p_description),v_actor,p_idempotency_key
 ) returning id into v_id;
 insert into public.vehicle_non_distribution_usage_audit(fleet_id,usage_id,event_type,actor_id,details)
 values(p_fleet_id,v_id,'usage_recorded',v_actor,jsonb_build_object(
  'vehicle_id',p_vehicle_id,'activity_type',p_activity_type,'distance_km',p_odometer_end_km-p_odometer_start_km,
  'odometer_start_km',p_odometer_start_km,'odometer_end_km',p_odometer_end_km
 ));
 return v_id;
end;
$function$;

create or replace function public.void_vehicle_non_distribution_usage(p_fleet_id uuid,p_usage_id uuid,p_reason text)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_usage public.vehicle_non_distribution_usage%rowtype;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers may void mileage records'; end if;
 if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then raise exception 'A void reason between 8 and 500 characters is required'; end if;
 select * into v_usage from public.vehicle_non_distribution_usage
 where fleet_id=p_fleet_id and id=p_usage_id for update;
 if not found or v_usage.status<>'active' then raise exception 'Active mileage record was not found'; end if;
 update public.vehicle_non_distribution_usage
 set status='voided',voided_by=v_actor,voided_at=now(),void_reason=btrim(p_reason)
 where fleet_id=p_fleet_id and id=p_usage_id;
 insert into public.vehicle_non_distribution_usage_audit(fleet_id,usage_id,event_type,actor_id,details)
 values(p_fleet_id,p_usage_id,'usage_voided',v_actor,jsonb_build_object('reason',btrim(p_reason),'distance_km',v_usage.distance_km));
end;
$function$;

revoke all on function public.create_vehicle_non_distribution_usage(uuid,uuid,text,timestamptz,timestamptz,numeric,numeric,text,uuid) from public,anon;
grant execute on function public.create_vehicle_non_distribution_usage(uuid,uuid,text,timestamptz,timestamptz,numeric,numeric,text,uuid) to authenticated;
revoke all on function public.void_vehicle_non_distribution_usage(uuid,uuid,text) from public,anon;
grant execute on function public.void_vehicle_non_distribution_usage(uuid,uuid,text) to authenticated;

create or replace view public.vehicle_unassigned_operational_costs
with (security_invoker=true)
as
select u.id usage_id,u.fleet_id,u.vehicle_id,u.activity_type,u.started_at,u.ended_at,
 u.odometer_start_km,u.odometer_end_km,u.distance_km,u.description,u.status,
 count(e.closing_full_fill_id)::integer matching_fuel_period_count,
 case when count(e.closing_full_fill_id)=1 and min(e.data_quality)='verified'
  then round(u.distance_km*min(e.fuel_cost_per_km_ils),2) end as estimated_fuel_cost_ils,
 case when count(e.closing_full_fill_id)=0 then 'no_matching_fuel_period'
  when count(e.closing_full_fill_id)>1 then 'ambiguous_fuel_period'
  when min(e.data_quality)<>'verified' then 'fuel_period_needs_review'
  else 'verified_estimate' end as cost_quality
from public.vehicle_non_distribution_usage u
left join public.vehicle_fuel_efficiency e
 on e.fleet_id=u.fleet_id and e.vehicle_id=u.vehicle_id
 and u.odometer_start_km>=e.start_odometer_km and u.odometer_end_km<=e.end_odometer_km
 and e.start_odometer_km is not null and e.end_odometer_km is not null
where u.status='active'
group by u.id,u.fleet_id,u.vehicle_id,u.activity_type,u.started_at,u.ended_at,
 u.odometer_start_km,u.odometer_end_km,u.distance_km,u.description,u.status;

revoke all on public.vehicle_unassigned_operational_costs from anon,authenticated;
grant select on public.vehicle_unassigned_operational_costs to authenticated;
comment on view public.vehicle_unassigned_operational_costs is
 'Estimated non-distribution fuel cost only when exactly one verified full-to-full fuel interval contains the complete odometer range. Never allocated to customer shipments.';

commit;