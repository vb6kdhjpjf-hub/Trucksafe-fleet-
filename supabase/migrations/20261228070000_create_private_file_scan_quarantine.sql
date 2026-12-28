-- TruckSafe private malware-scan quarantine foundation.
-- No existing evidence bucket policies or user-facing upload paths are changed here.
create table if not exists private.file_scan_jobs (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  created_by uuid references auth.users(id) on delete set null,
  target_bucket text not null check (target_bucket in (
    'vehicle-registrations',
    'fleet-compliance-documents',
    'incident-photos',
    'delivery-proof-private'
  )),
  target_path text not null check (length(target_path) between 1 and 1024),
  quarantine_path text not null unique check (length(quarantine_path) between 1 and 1024),
  expected_size bigint not null check (expected_size between 1 and 10485760),
  expected_mime text not null check (expected_mime in (
    'application/pdf', 'image/jpeg', 'image/png', 'image/webp'
  )),
  sha256 text check (sha256 is null or sha256 ~ '^[0-9a-f]{64}$'),
  state text not null default 'pending_upload' check (state in (
    'pending_upload', 'uploaded', 'scanning', 'clean', 'infected',
    'retryable_error', 'expired'
  )),
  worker_id uuid,
  lease_expires_at timestamptz,
  attempt_count integer not null default 0 check (attempt_count between 0 and 20),
  scanner_version text,
  error_code text check (error_code is null or length(error_code) <= 80),
  created_at timestamptz not null default now(),
  uploaded_at timestamptz,
  scanned_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (fleet_id, target_bucket, target_path)
);

create index if not exists file_scan_jobs_claim_idx
  on private.file_scan_jobs (state, lease_expires_at, created_at);
create index if not exists file_scan_jobs_fleet_created_idx
  on private.file_scan_jobs (fleet_id, created_at desc);

alter table private.file_scan_jobs enable row level security;
revoke all on table private.file_scan_jobs from public, anon, authenticated;
grant usage on schema private to service_role;
grant select, insert, update, delete on table private.file_scan_jobs to service_role;

-- A private bucket with no authenticated Storage policies: only trusted
-- server-side service credentials can write/read quarantine objects.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'truck-safe-quarantine',
  'truck-safe-quarantine',
  false,
  10485760,
  array['application/pdf', 'image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do nothing;

-- Workers atomically claim pending jobs. Expired leases can be reclaimed.
create or replace function private.claim_file_scan_jobs(
  p_worker_id uuid,
  p_limit integer default 10,
  p_lease_seconds integer default 120
)
returns setof private.file_scan_jobs
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_worker_id is null then
    raise exception 'worker_id_required' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select j.id
    from private.file_scan_jobs j
    where (
      j.state in ('uploaded', 'retryable_error')
      or (j.state = 'scanning' and j.lease_expires_at < pg_catalog.now())
    )
      and j.attempt_count < 5
    order by j.created_at, j.id
    for update skip locked
    limit greatest(1, least(coalesce(p_limit, 10), 20))
  )
  update private.file_scan_jobs j
  set state = 'scanning',
      worker_id = p_worker_id,
      lease_expires_at = pg_catalog.now()
        + pg_catalog.make_interval(secs => greatest(30, least(coalesce(p_lease_seconds, 120), 600))),
      attempt_count = j.attempt_count + 1,
      updated_at = pg_catalog.now()
  from candidates c
  where j.id = c.id
  returning j.*;
end;
$$;

revoke all on function private.claim_file_scan_jobs(uuid, integer, integer) from public, anon, authenticated;
grant execute on function private.claim_file_scan_jobs(uuid, integer, integer) to service_role;

-- Narrow boolean helper for future final-bucket read policies. This migration
-- deliberately does not attach it to existing policies until legacy files
-- have been scanned and the upload/read routes are switched over.
create or replace function private.file_scan_is_clean(p_bucket text, p_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from private.file_scan_jobs j
    where j.target_bucket = p_bucket
      and j.target_path = p_path
      and j.state = 'clean'
      and j.sha256 is not null
  );
$$;

revoke all on function private.file_scan_is_clean(text, text) from public, anon;
grant execute on function private.file_scan_is_clean(text, text) to authenticated, service_role;
