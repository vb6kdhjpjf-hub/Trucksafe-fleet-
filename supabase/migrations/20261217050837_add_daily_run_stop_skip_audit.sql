-- Allow an assigned driver or dispatcher to explicitly skip a physical run
-- stop with a reason, and require every stop to be completed or skipped before
-- the GPS trip can close the distribution run.
begin;

alter table public.daily_work_stops
  add column if not exists skipped_reason text,
  add column if not exists skipped_at timestamptz,
  add column if not exists skipped_by uuid references auth.users(id) on delete restrict;

create unique index if not exists daily_work_stops_fleet_plan_id_uidx
  on public.daily_work_stops(fleet_id,plan_id,id);

create table public.daily_work_stop_status_events (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  plan_id uuid not null,
  stop_id uuid not null,
  event_type text not null check (event_type='stop_skipped'),
  reason text not null check (length(btrim(reason)) between 8 and 500),
  actor_id uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique (fleet_id,id),
  foreign key (fleet_id,plan_id)
    references public.daily_work_plans(fleet_id,id) on delete restrict,
  foreign key (fleet_id,stop_id)
    references public.daily_work_stops(fleet_id,id) on delete restrict,
  foreign key (fleet_id,plan_id,stop_id)
    references public.daily_work_stops(fleet_id,plan_id,id) on delete restrict
);

create index daily_work_stop_status_events_plan_idx
  on public.daily_work_stop_status_events(fleet_id,plan_id,created_at desc);

alter table public.daily_work_stop_status_events enable row level security;
alter table public.daily_work_stop_status_events force row level security;

create policy daily_work_stop_status_events_select_authorized
on public.daily_work_stop_status_events
for select to authenticated
using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
    select 1
    from public.daily_work_plans p
    join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
    where p.id=daily_work_stop_status_events.plan_id
      and p.fleet_id=daily_work_stop_status_events.fleet_id
      and d.user_id=(select auth.uid())
  )
);

revoke all on public.daily_work_stop_status_events from public,anon,authenticated;
grant select on public.daily_work_stop_status_events to authenticated;

create or replace function private.reject_daily_work_stop_status_event_mutation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  raise exception 'Daily work stop status audit events are immutable';
end;
$function$;

revoke all on function private.reject_daily_work_stop_status_event_mutation() from public,anon,authenticated;

create trigger daily_work_stop_status_events_immutable
before update or delete on public.daily_work_stop_status_events
for each row execute function private.reject_daily_work_stop_status_event_mutation();

create or replace function public.skip_daily_work_stop(
  p_fleet_id uuid,
  p_plan_id uuid,
  p_stop_id uuid,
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
  v_stop public.daily_work_stops%rowtype;
  v_candidate_driver_id uuid;
  v_is_manager boolean;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or p_plan_id is null or p_stop_id is null then
    raise exception 'Missing daily run stop identifiers';
  end if;
  if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then
    raise exception 'A skip reason between 8 and 500 characters is required';
  end if;
  if not private.is_fleet_member(p_fleet_id) then
    raise exception 'Only an active fleet member may skip a run stop';
  end if;

  v_is_manager:=private.has_fleet_role(
    p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]
  );

  select p.driver_id into v_candidate_driver_id
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;
  if not found then raise exception 'Daily work plan not found in this fleet'; end if;

  if not v_is_manager then
    perform 1 from public.drivers d
    where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for share;
    if not found then
      raise exception 'Only the active assigned driver or an authorized fleet manager may skip this stop';
    end if;
  end if;

  select p.* into v_plan
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  if not found or v_plan.status<>'active'
     or v_plan.driver_id is distinct from v_candidate_driver_id then
    raise exception 'Only a stop in an active daily run with unchanged assignment can be skipped';
  end if;

  select s.* into v_stop
  from public.daily_work_stops s
  where s.id=p_stop_id and s.fleet_id=p_fleet_id and s.plan_id=p_plan_id
  for update;
  if not found or v_stop.status<>'pending' then
    raise exception 'Only a pending physical run stop can be skipped';
  end if;

  if exists (
    select 1 from public.daily_load_events e
    where e.fleet_id=p_fleet_id and e.plan_id=p_plan_id and e.stop_id=p_stop_id
  ) then
    raise exception 'A stop with a recorded weight measurement cannot be skipped';
  end if;

  if exists (
    select 1
    from public.daily_work_stop_shipment_stops a
    join public.shipment_stops ss
      on ss.fleet_id=a.fleet_id and ss.shipment_id=a.shipment_id and ss.id=a.shipment_stop_id
    where a.fleet_id=p_fleet_id and a.daily_work_stop_id=p_stop_id
      and ss.status in ('in_progress','completed','partially_completed')
  ) then
    raise exception 'A physical stop with completed customer deliveries cannot be skipped';
  end if;

  update public.daily_work_stops
  set status='skipped',
      skipped_reason=btrim(p_reason),
      skipped_at=now(),
      skipped_by=v_actor,
      updated_at=now()
  where id=p_stop_id and fleet_id=p_fleet_id and plan_id=p_plan_id;

  insert into public.daily_work_stop_status_events(
    fleet_id,plan_id,stop_id,event_type,reason,actor_id
  ) values(
    p_fleet_id,p_plan_id,p_stop_id,'stop_skipped',btrim(p_reason),v_actor
  );
  return p_stop_id;
end;
$function$;

revoke all on function public.skip_daily_work_stop(uuid,uuid,uuid,text) from public,anon;
grant execute on function public.skip_daily_work_stop(uuid,uuid,uuid,text) to authenticated;

create or replace function private.reject_daily_work_plan_completion_with_pending_stops()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.status='completed' and exists (
    select 1 from public.daily_work_stops s
    where s.fleet_id=new.fleet_id and s.plan_id=new.id and s.status='pending'
  ) then
    raise exception 'Complete or explicitly skip every physical run stop before closing the GPS trip';
  end if;
  return new;
end;
$function$;

revoke all on function private.reject_daily_work_plan_completion_with_pending_stops() from public,anon,authenticated;

drop trigger if exists daily_work_plan_completion_requires_resolved_stops on public.daily_work_plans;
create trigger daily_work_plan_completion_requires_resolved_stops
before update of status on public.daily_work_plans
for each row execute function private.reject_daily_work_plan_completion_with_pending_stops();

comment on column public.daily_work_stops.skipped_reason is
  'Required operational explanation when an assigned driver or manager skips a physical stop.';
comment on table public.daily_work_stop_status_events is
  'Append-only audit history for physical daily-run stops skipped with an explicit reason.';

commit;
