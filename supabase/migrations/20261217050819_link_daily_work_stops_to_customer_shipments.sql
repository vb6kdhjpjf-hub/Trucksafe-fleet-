-- Multi-customer distribution runs reuse the existing daily work plan as the
-- vehicle/driver run and preserve one customer-specific shipment stop per proof.
-- A physical unload stop may serve multiple customer shipment stops at the same address.
begin;

create table public.daily_work_stop_shipment_stops (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  daily_work_stop_id uuid not null,
  shipment_id uuid not null,
  shipment_stop_id uuid not null,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint daily_work_stop_shipment_stops_fleet_id_id_key unique (fleet_id,id),
  constraint daily_work_stop_shipment_stops_daily_stop_fkey
    foreign key (fleet_id,daily_work_stop_id)
    references public.daily_work_stops(fleet_id,id) on delete restrict,
  constraint daily_work_stop_shipment_stops_shipment_stop_fkey
    foreign key (fleet_id,shipment_id,shipment_stop_id)
    references public.shipment_stops(fleet_id,shipment_id,id) on delete restrict,
  constraint daily_work_stop_shipment_stops_unique_stop_key
    unique (fleet_id,shipment_stop_id)
);

create index daily_work_stop_shipment_stops_plan_idx
  on public.daily_work_stop_shipment_stops(fleet_id,daily_work_stop_id);
create index daily_work_stop_shipment_stops_shipment_idx
  on public.daily_work_stop_shipment_stops(fleet_id,shipment_id);

create table public.daily_work_stop_shipment_events (
  id bigint generated always as identity primary key,
  fleet_id uuid not null,
  daily_work_stop_id uuid not null,
  shipment_id uuid not null,
  shipment_stop_id uuid not null,
  event_type text not null check (event_type in ('shipment_stop_attached','shipment_stop_detached')),
  actor_id uuid not null references auth.users(id) on delete restrict,
  reason text check (reason is null or length(btrim(reason)) between 8 and 500),
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details)='object'),
  created_at timestamptz not null default now(),
  constraint daily_work_stop_shipment_events_daily_stop_fkey
    foreign key (fleet_id,daily_work_stop_id)
    references public.daily_work_stops(fleet_id,id) on delete restrict,
  constraint daily_work_stop_shipment_events_shipment_stop_fkey
    foreign key (fleet_id,shipment_id,shipment_stop_id)
    references public.shipment_stops(fleet_id,shipment_id,id) on delete restrict
);

create index daily_work_stop_shipment_events_stop_idx
  on public.daily_work_stop_shipment_events(fleet_id,daily_work_stop_id,created_at desc);
create index daily_work_stop_shipment_events_shipment_idx
  on public.daily_work_stop_shipment_events(fleet_id,shipment_id,created_at desc);

alter table public.daily_work_stop_shipment_stops enable row level security;
alter table public.daily_work_stop_shipment_stops force row level security;
alter table public.daily_work_stop_shipment_events enable row level security;
alter table public.daily_work_stop_shipment_events force row level security;

create policy daily_work_stop_shipment_stops_select_members
on public.daily_work_stop_shipment_stops for select to authenticated
using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
    select 1
    from public.daily_work_stops dws
    join public.daily_work_plans dwp on dwp.id=dws.plan_id and dwp.fleet_id=dws.fleet_id
    join public.drivers d on d.id=dwp.driver_id and d.fleet_id=dwp.fleet_id
    where dws.id=daily_work_stop_shipment_stops.daily_work_stop_id
      and dws.fleet_id=daily_work_stop_shipment_stops.fleet_id
      and d.user_id=(select auth.uid())
  )
);

create policy daily_work_stop_shipment_events_select_managers
on public.daily_work_stop_shipment_events for select to authenticated
using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));

revoke all on public.daily_work_stop_shipment_stops,public.daily_work_stop_shipment_events
  from public,anon,authenticated;
grant select on public.daily_work_stop_shipment_stops,public.daily_work_stop_shipment_events
  to authenticated;

create or replace function private.reject_daily_work_stop_shipment_event_mutation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  raise exception 'Daily work shipment assignment events are immutable';
end;
$function$;

revoke all on function private.reject_daily_work_stop_shipment_event_mutation() from public,anon,authenticated;
create trigger daily_work_stop_shipment_events_immutable
before update or delete on public.daily_work_stop_shipment_events
for each row execute function private.reject_daily_work_stop_shipment_event_mutation();

create or replace function public.attach_daily_work_stop_shipment_stops(
  p_fleet_id uuid,
  p_plan_id uuid,
  p_assignments jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_plan public.daily_work_plans%rowtype;
  v_daily_stop public.daily_work_stops%rowtype;
  v_shipment public.shipments%rowtype;
  v_shipment_stop public.shipment_stops%rowtype;
  v_assignment jsonb;
  v_daily_work_stop_id uuid;
  v_shipment_stop_id uuid;
  v_count integer := 0;
  v_seen uuid[] := array[]::uuid[];
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may attach customer shipments to a daily run';
  end if;
  if p_assignments is null or jsonb_typeof(p_assignments)<>'array'
     or jsonb_array_length(p_assignments)<1 or jsonb_array_length(p_assignments)>60 then
    raise exception 'Provide between 1 and 60 shipment-stop assignments';
  end if;

  select p.* into v_plan
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  if not found or v_plan.status<>'planned' then
    raise exception 'Only a planned daily work run can be edited';
  end if;

  for v_assignment in select value from jsonb_array_elements(p_assignments)
  loop
    begin
      v_daily_work_stop_id := (v_assignment->>'daily_work_stop_id')::uuid;
      v_shipment_stop_id := (v_assignment->>'shipment_stop_id')::uuid;
    exception when others then
      raise exception 'An assignment contains an invalid stop identifier';
    end;
    if v_daily_work_stop_id is null or v_shipment_stop_id is null
       or v_shipment_stop_id=any(v_seen) then
      raise exception 'Assignments contain a missing or duplicate shipment stop';
    end if;
    v_seen := array_append(v_seen,v_shipment_stop_id);

    select dws.* into v_daily_stop
    from public.daily_work_stops dws
    where dws.id=v_daily_work_stop_id and dws.fleet_id=p_fleet_id and dws.plan_id=p_plan_id
    for update;
    if not found or v_daily_stop.operation_kind<>'unload' or v_daily_stop.status<>'pending' then
      raise exception 'The selected daily stop must be a pending unload stop in this run';
    end if;

    select st.* into v_shipment_stop
    from public.shipment_stops st
    where st.id=v_shipment_stop_id and st.fleet_id=p_fleet_id
    for update;
    if not found or v_shipment_stop.stop_type<>'delivery' or v_shipment_stop.status<>'pending' then
      raise exception 'The selected customer shipment stop is not a pending delivery stop in this fleet';
    end if;

    select s.* into v_shipment
    from public.shipments s
    where s.id=v_shipment_stop.shipment_id and s.fleet_id=p_fleet_id
    for update;
    if not found or v_shipment.customer_id is null
       or v_shipment.status not in ('planned','assigned')
       or v_shipment.assigned_driver_id is distinct from v_plan.driver_id
       or v_shipment.assigned_vehicle_id is distinct from v_plan.vehicle_id then
      raise exception 'Shipment must belong to a customer and be assigned to this run driver and vehicle';
    end if;
    if v_shipment.scheduled_at is not null
       and (v_shipment.scheduled_at at time zone 'Asia/Jerusalem')::date is distinct from v_plan.work_date then
      raise exception 'Customer shipment scheduled date must match the daily run date';
    end if;

    if lower(regexp_replace(btrim(v_shipment_stop.address),'\s+',' ','g'))
       is distinct from lower(regexp_replace(btrim(v_daily_stop.address),'\s+',' ','g')) then
      raise exception 'Customer shipment stop address must match the selected physical run stop';
    end if;

    insert into public.daily_work_stop_shipment_stops(
      fleet_id,daily_work_stop_id,shipment_id,shipment_stop_id,created_by
    ) values (
      p_fleet_id,v_daily_work_stop_id,v_shipment.id,v_shipment_stop.id,v_actor
    );

    insert into public.daily_work_stop_shipment_events(
      fleet_id,daily_work_stop_id,shipment_id,shipment_stop_id,event_type,actor_id,details
    ) values (
      p_fleet_id,v_daily_work_stop_id,v_shipment.id,v_shipment_stop.id,
      'shipment_stop_attached',v_actor,
      jsonb_build_object('customer_id',v_shipment.customer_id,'customer_name_snapshot',v_shipment.customer_name,
        'plan_id',p_plan_id,'sequence_no',v_daily_stop.sequence_no)
    );
    v_count := v_count+1;
  end loop;
  return v_count;
end;
$function$;

create or replace function public.detach_daily_work_stop_shipment_stop(
  p_fleet_id uuid,
  p_plan_id uuid,
  p_assignment_id uuid,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_plan public.daily_work_plans%rowtype;
  v_assignment public.daily_work_stop_shipment_stops%rowtype;
  v_daily_stop public.daily_work_stops%rowtype;
  v_shipment public.shipments%rowtype;
  v_shipment_stop public.shipment_stops%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may detach a customer shipment from a daily run';
  end if;
  if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then
    raise exception 'A reason between 8 and 500 characters is required';
  end if;

  select p.* into v_plan from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id for update;
  if not found or v_plan.status not in ('planned','cancelled','completed') then
    raise exception 'Only a planned, cancelled or completed daily work run can release a pending customer stop';
  end if;

  select a.* into v_assignment
  from public.daily_work_stop_shipment_stops a
  where a.id=p_assignment_id and a.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'Shipment assignment was not found in this fleet'; end if;

  select dws.* into v_daily_stop from public.daily_work_stops dws
  where dws.id=v_assignment.daily_work_stop_id and dws.plan_id=p_plan_id and dws.fleet_id=p_fleet_id
  for update;
  if not found then
    raise exception 'The physical run stop was not found in this daily run';
  end if;

  select s.* into v_shipment from public.shipments s
  where s.id=v_assignment.shipment_id and s.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'Customer shipment was not found in this fleet'; end if;
  select st.* into v_shipment_stop from public.shipment_stops st
  where st.id=v_assignment.shipment_stop_id and st.shipment_id=v_assignment.shipment_id
    and st.fleet_id=p_fleet_id for update;
  if not found or v_shipment.status not in ('planned','assigned','delivery_exception','cancelled')
     or v_shipment_stop.status not in ('pending','skipped','delivery_exception') then
    raise exception 'A shipment stop that has been delivered or is currently being executed cannot be detached from a run';
  end if;

  delete from public.daily_work_stop_shipment_stops
  where id=p_assignment_id and fleet_id=p_fleet_id;

  insert into public.daily_work_stop_shipment_events(
    fleet_id,daily_work_stop_id,shipment_id,shipment_stop_id,event_type,actor_id,reason,details
  ) values (
    p_fleet_id,v_assignment.daily_work_stop_id,v_assignment.shipment_id,v_assignment.shipment_stop_id,
    'shipment_stop_detached',v_actor,btrim(p_reason),
    jsonb_build_object('plan_id',p_plan_id,'previous_assignment_id',p_assignment_id)
  );
  return p_assignment_id;
end;
$function$;

-- An active daily work plan may now own several customer-specific shipments.
-- Unlinked shipments and shipments linked to another plan remain conflicting work.
create or replace function private.reject_daily_plan_if_other_work_active()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.status is distinct from 'active' then return new; end if;

  perform 1 from public.vehicles v
  where v.fleet_id=new.fleet_id and v.id=new.vehicle_id
  for update;
  if not found then raise exception 'Daily work plan vehicle does not belong to this fleet'; end if;

  if exists (
    select 1 from public.shipments s
    where s.fleet_id=new.fleet_id
      and s.assigned_vehicle_id=new.vehicle_id
      and s.status in ('planned','assigned','in_transit','partially_delivered','delivery_exception')
      and (
        s.assigned_driver_id is distinct from new.driver_id
        or not exists (
          select 1
          from public.daily_work_stop_shipment_stops a
          join public.daily_work_stops dws
            on dws.id=a.daily_work_stop_id and dws.fleet_id=a.fleet_id
          where a.fleet_id=s.fleet_id and a.shipment_id=s.id
            and dws.plan_id=new.id
        )
        or exists (
          select 1
          from public.shipment_stops pending_stop
          where pending_stop.fleet_id=s.fleet_id
            and pending_stop.shipment_id=s.id
            and pending_stop.stop_type='delivery'
            and pending_stop.status='pending'
            and not exists (
              select 1
              from public.daily_work_stop_shipment_stops a
              join public.daily_work_stops dws
                on dws.id=a.daily_work_stop_id and dws.fleet_id=a.fleet_id
              where a.fleet_id=pending_stop.fleet_id
                and a.shipment_id=pending_stop.shipment_id
                and a.shipment_stop_id=pending_stop.id
                and dws.plan_id=new.id
            )
        )
      )
  ) then
    raise exception 'Cannot activate daily work plan while an open shipment is not attached to this run';
  end if;

  if exists (
    select 1 from public.tasks t
    where t.fleet_id=new.fleet_id and t.assigned_vehicle_id=new.vehicle_id
      and t.status in ('assigned','in_progress')
  ) then
    raise exception 'Cannot activate daily work plan while the vehicle has an assigned or in-progress task';
  end if;

  if exists (
    select 1 from public.trips tr
    where tr.fleet_id=new.fleet_id and tr.vehicle_id=new.vehicle_id
      and tr.status in ('planned','active')
  ) then
    raise exception 'Cannot activate daily work plan while the vehicle has a planned or active trip';
  end if;

  if exists (
    select 1 from public.daily_work_plans p
    where p.fleet_id=new.fleet_id and p.vehicle_id=new.vehicle_id
      and p.status='active' and p.id is distinct from new.id
  ) then
    raise exception 'Vehicle already has another active daily work plan';
  end if;
  return new;
end;
$function$;

-- Ensure the daily-plan activation guard is installed even on Test schemas
-- that provisioned the tables without replaying the earlier workflow migration.
drop trigger if exists z_daily_work_plans_reject_other_work_active on public.daily_work_plans;
create trigger z_daily_work_plans_reject_other_work_active
before insert or update of fleet_id,vehicle_id,status
on public.daily_work_plans
for each row execute function private.reject_daily_plan_if_other_work_active();

revoke all on function private.reject_daily_plan_if_other_work_active() from public,anon,authenticated;

-- Let an attached shipment progress through its own stop/proof lifecycle while
-- the daily plan reserves the truck. A new/unlinked shipment cannot bypass it.
create or replace function private.reject_shipment_if_daily_plan_active()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.id is not null and exists (
    select 1
    from public.daily_work_stop_shipment_stops a
    join public.daily_work_stops dws
      on dws.id=a.daily_work_stop_id and dws.fleet_id=a.fleet_id
    join public.daily_work_plans p
      on p.id=dws.plan_id and p.fleet_id=dws.fleet_id
    where a.fleet_id=new.fleet_id and a.shipment_id=new.id
      and p.status in ('planned','active')
      and (p.driver_id is distinct from new.assigned_driver_id
        or p.vehicle_id is distinct from new.assigned_vehicle_id)
  ) then
    raise exception 'Shipment driver and vehicle must remain assigned to its distribution run';
  end if;

  if new.assigned_vehicle_id is null
     or new.status not in ('planned','assigned','in_transit','partially_delivered','delivery_exception') then
    return new;
  end if;

  perform 1 from public.vehicles v
  where v.fleet_id=new.fleet_id and v.id=new.assigned_vehicle_id
  for update;
  if not found then raise exception 'Shipment vehicle does not belong to this fleet'; end if;

  if exists (
    select 1 from public.daily_work_plans p
    where p.fleet_id=new.fleet_id and p.vehicle_id=new.assigned_vehicle_id
      and p.status='active'
      and not exists (
        select 1
        from public.daily_work_stop_shipment_stops a
        join public.daily_work_stops dws
          on dws.id=a.daily_work_stop_id and dws.fleet_id=a.fleet_id
        where a.fleet_id=new.fleet_id and a.shipment_id=new.id
          and dws.plan_id=p.id
          and p.driver_id=new.assigned_driver_id
      )
  ) then
    raise exception 'Vehicle is committed to an active daily work plan';
  end if;
  return new;
end;
$function$;

drop trigger if exists z_shipments_reject_active_daily_plan on public.shipments;
create trigger z_shipments_reject_active_daily_plan
before insert or update of fleet_id,assigned_driver_id,assigned_vehicle_id,status
on public.shipments
for each row execute function private.reject_shipment_if_daily_plan_active();

revoke all on function public.attach_daily_work_stop_shipment_stops(uuid,uuid,jsonb) from public,anon;
revoke all on function public.detach_daily_work_stop_shipment_stop(uuid,uuid,uuid,text) from public,anon;
grant execute on function public.attach_daily_work_stop_shipment_stops(uuid,uuid,jsonb) to authenticated;
grant execute on function public.detach_daily_work_stop_shipment_stop(uuid,uuid,uuid,text) to authenticated;

comment on table public.daily_work_stop_shipment_stops is
  'Links physical truck-run stops to one or more customer-specific shipment stops. Each shipment stop belongs to one run at a time.';
comment on table public.daily_work_stop_shipment_events is
  'Append-only audit history for attaching and detaching customer shipment stops to a daily truck run.';

commit;
