-- Persist device-reported trip GPS fix metadata and enforce the existing
-- 60-second freshness / 500-metre accuracy limits at the database boundary.
-- Coordinates and device metadata remain reported evidence, not proof of presence.

alter table public.trip_locations
  add column gps_fix_at timestamptz,
  add column gps_accuracy_m numeric(12,3),
  add column gps_received_at timestamptz,
  add column gps_evidence_status text not null default 'legacy_unverified'
    check (gps_evidence_status in ('legacy_unverified','reported_unverified')),
  add column gps_evidence_reason text not null default 'point_without_device_fix_metadata';

alter table public.trip_locations
  add constraint trip_locations_gps_evidence_pair_check
    check (
      (gps_fix_at is null and gps_accuracy_m is null)
      or (
        gps_fix_at is not null
        and gps_accuracy_m is not null
        and gps_accuracy_m > 0
        and gps_accuracy_m <= 500
      )
    );

comment on column public.trip_locations.gps_fix_at is
  'Device-reported GeolocationPosition timestamp; untrusted input, freshness enforced by INSERT policy.';
comment on column public.trip_locations.gps_accuracy_m is
  'Device-reported horizontal accuracy radius in metres; untrusted input, bounded by INSERT policy.';
comment on column public.trip_locations.gps_received_at is
  'Database-generated receipt timestamp; never supplied by the client.';
comment on column public.trip_locations.gps_evidence_status is
  'Reported GPS metadata is never independently verified by this field.';
comment on column public.trip_locations.gps_evidence_reason is
  'Server-derived explanation for the evidence classification.';

create or replace function private.stamp_trip_location_gps_evidence()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_received_at timestamptz := pg_catalog.clock_timestamp();
begin
  -- Do not trust a client-supplied recorded_at or receipt timestamp.
  new.recorded_at := v_received_at;
  new.gps_received_at := v_received_at;

  if new.gps_fix_at is not null and new.gps_accuracy_m is not null then
    new.gps_evidence_status := 'reported_unverified';
    new.gps_evidence_reason := 'device_reported_metadata_not_independently_verified';
  else
    new.gps_evidence_status := 'legacy_unverified';
    new.gps_evidence_reason := 'missing_device_fix_metadata';
  end if;

  return new;
end;
$function$;

revoke all on function private.stamp_trip_location_gps_evidence()
  from public, anon, authenticated;

drop trigger if exists trip_locations_stamp_gps_evidence on public.trip_locations;
create trigger trip_locations_stamp_gps_evidence
before insert on public.trip_locations
for each row execute function private.stamp_trip_location_gps_evidence();

-- Preserve the existing active-trip / assigned-driver tenant guard and add
-- server-side validation matching the client contract: <=60 seconds old,
-- no more than 30 seconds in the future, and accuracy <=500 metres.
alter policy trip_locations_insert_authorized on public.trip_locations
with check (
  exists (
    select 1
    from public.trips t
    join public.drivers d
      on d.id = t.driver_id
     and d.fleet_id = t.fleet_id
    where t.id = trip_locations.trip_id
      and t.status = 'active'
      and t.driver_id = trip_locations.driver_id
      and d.user_id = (select auth.uid())
      and d.status = 'active'
      and private.is_fleet_member(t.fleet_id)
  )
  and trip_locations.latitude between 29 and 34
  and trip_locations.longitude between 34 and 36
  and trip_locations.gps_fix_at is not null
  and trip_locations.gps_accuracy_m > 0
  and trip_locations.gps_accuracy_m <= 500
  and trip_locations.gps_fix_at >= statement_timestamp() - interval '60 seconds'
  and trip_locations.gps_fix_at <= statement_timestamp() + interval '30 seconds'
);

-- The client may provide only the device-reported fix timestamp and accuracy.
-- Server receipt time and evidence classification are set by the trigger.
grant insert (gps_fix_at, gps_accuracy_m)
  on public.trip_locations to authenticated;
