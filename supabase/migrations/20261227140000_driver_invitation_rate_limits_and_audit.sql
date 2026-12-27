-- Durable, fleet-scoped invitation throttling and privacy-preserving audit.
begin;

create table if not exists public.driver_invitation_rate_limit_events (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  actor_id uuid not null,
  email_hash text not null check (email_hash ~ '^[0-9a-f]{64}$'),
  event_type text not null check (event_type in ('attempt','rate_limited')),
  created_at timestamptz not null default now()
);

create index if not exists driver_invitation_rate_actor_window_idx
  on public.driver_invitation_rate_limit_events(fleet_id,actor_id,created_at desc);
create index if not exists driver_invitation_rate_email_window_idx
  on public.driver_invitation_rate_limit_events(email_hash,created_at desc);

alter table public.driver_invitation_rate_limit_events enable row level security;
revoke all on public.driver_invitation_rate_limit_events from public,anon,authenticated;
grant select,insert,delete on public.driver_invitation_rate_limit_events to service_role;

create table if not exists public.driver_invitation_audit (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null,
  fleet_id uuid not null,
  driver_id uuid,
  actor_id uuid not null,
  email_hash text not null check (email_hash ~ '^[0-9a-f]{64}$'),
  event_type text not null check (event_type in ('started','success','invite_failed','membership_failed','link_failed','cleanup_failed','rate_limited')),
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists driver_invitation_audit_fleet_created_idx
  on public.driver_invitation_audit(fleet_id,created_at desc);
create index if not exists driver_invitation_audit_driver_created_idx
  on public.driver_invitation_audit(driver_id,created_at desc);

alter table public.driver_invitation_audit enable row level security;
revoke all on public.driver_invitation_audit from public,anon,authenticated;
grant select,insert on public.driver_invitation_audit to service_role;
grant select on public.driver_invitation_audit to authenticated;
drop policy if exists driver_invitation_audit_read_managers on public.driver_invitation_audit;
create policy driver_invitation_audit_read_managers
  on public.driver_invitation_audit
  for select
  to authenticated
  using (
    private.has_fleet_role(
      driver_invitation_audit.fleet_id,
      array['owner','fleet_manager']::text[]
    )
  );

create or replace function public.consume_driver_invitation_quota(
  p_fleet_id uuid,
  p_actor_id uuid,
  p_email_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_count integer;
  v_email_count integer;
begin
  if p_fleet_id is null or p_actor_id is null or p_email_hash is null or p_email_hash !~ '^[0-9a-f]{64}
    return jsonb_build_object('allowed',false,'reason','invalid_quota_request');
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_fleet_id::text || ':' || p_actor_id::text,0));
  perform pg_advisory_xact_lock(hashtextextended('driver-invite-email:' || p_email_hash,0));

  delete from public.driver_invitation_rate_limit_events
  where created_at < now() - interval '30 days';

  select count(*) into v_actor_count
  from public.driver_invitation_rate_limit_events
  where fleet_id=p_fleet_id
    and actor_id=p_actor_id
    and event_type='attempt'
    and created_at >= now() - interval '15 minutes';

  select count(*) into v_email_count
  from public.driver_invitation_rate_limit_events
  where email_hash=p_email_hash
    and event_type='attempt'
    and created_at >= now() - interval '24 hours';

  if v_actor_count >= 5 then
    insert into public.driver_invitation_rate_limit_events(fleet_id,actor_id,email_hash,event_type)
    values(p_fleet_id,p_actor_id,p_email_hash,'rate_limited');
    return jsonb_build_object('allowed',false,'reason','actor_rate_limited');
  end if;

  if v_email_count >= 3 then
    insert into public.driver_invitation_rate_limit_events(fleet_id,actor_id,email_hash,event_type)
    values(p_fleet_id,p_actor_id,p_email_hash,'rate_limited');
    return jsonb_build_object('allowed',false,'reason','email_rate_limited');
  end if;

  insert into public.driver_invitation_rate_limit_events(fleet_id,actor_id,email_hash,event_type)
  values(p_fleet_id,p_actor_id,p_email_hash,'attempt');

  return jsonb_build_object('allowed',true,'reason',null);
end;
$$;

revoke all on function public.consume_driver_invitation_quota(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.consume_driver_invitation_quota(uuid,uuid,text) to service_role;

commit;
 then
    return jsonb_build_object('allowed',false,'reason','invalid_quota_request');
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_fleet_id::text || ':' || p_actor_id::text,0));
  perform pg_advisory_xact_lock(hashtextextended('driver-invite-email:' || p_email_hash,0));

  delete from public.driver_invitation_rate_limit_events
  where created_at < now() - interval '30 days';

  select count(*) into v_actor_count
  from public.driver_invitation_rate_limit_events
  where fleet_id=p_fleet_id
    and actor_id=p_actor_id
    and event_type='attempt'
    and created_at >= now() - interval '15 minutes';

  select count(*) into v_email_count
  from public.driver_invitation_rate_limit_events
  where email_hash=p_email_hash
    and event_type='attempt'
    and created_at >= now() - interval '24 hours';

  if v_actor_count >= 5 then
    insert into public.driver_invitation_rate_limit_events(fleet_id,actor_id,email_hash,event_type)
    values(p_fleet_id,p_actor_id,p_email_hash,'rate_limited');
    return jsonb_build_object('allowed',false,'reason','actor_rate_limited');
  end if;

  if v_email_count >= 3 then
    insert into public.driver_invitation_rate_limit_events(fleet_id,actor_id,email_hash,event_type)
    values(p_fleet_id,p_actor_id,p_email_hash,'rate_limited');
    return jsonb_build_object('allowed',false,'reason','email_rate_limited');
  end if;

  insert into public.driver_invitation_rate_limit_events(fleet_id,actor_id,email_hash,event_type)
  values(p_fleet_id,p_actor_id,p_email_hash,'attempt');

  return jsonb_build_object('allowed',true,'reason',null);
end;
$$;

revoke all on function public.consume_driver_invitation_quota(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.consume_driver_invitation_quota(uuid,uuid,text) to service_role;

commit;
