-- TruckSafe Enterprise Import schema proposal.
-- REVIEW ONLY: not a hosted migration. Requires baseline reconciliation and security review.
-- No direct authenticated INSERT/UPDATE/DELETE grants are intentionally provided.
-- Controlled writes must be implemented through reviewed RPCs / server workers.

begin;

create table if not exists public.enterprise_import_jobs (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  created_by uuid not null references auth.users(id) on delete restrict,
  source_type text not null check (source_type in ('file_bundle','adapter')),
  source_label text,
  state text not null default 'draft' check (state in (
    'draft','uploaded','quarantined','validating','needs_review','ready',
    'committing','reconciling','cutover_pending','completed','failed','cancelled'
  )),
  revision bigint not null default 1 check (revision > 0),
  manifest_version integer not null default 1 check (manifest_version > 0),
  mapping_fingerprint text,
  schema_fingerprint text,
  source_checksum text,
  approved_by uuid references auth.users(id) on delete restrict,
  approved_at timestamptz,
  approval_revision bigint,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, fleet_id),
  constraint enterprise_import_jobs_approval_consistency check (
    (approved_by is null and approved_at is null and approval_revision is null)
    or (approved_by is not null and approved_at is not null and approval_revision is not null)
  )
);

create table if not exists public.enterprise_import_datasets (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  job_id uuid not null,
  dataset_key text not null check (dataset_key in (
    'drivers','vehicles','customers','jobs','trips','delivery_documents',
    'fuel_transactions','expenses','maintenance_records','invoices','payments','documents'
  )),
  state text not null default 'pending' check (state in (
    'pending','discovered','validating','staged','applying','reconciled','failed','skipped'
  )),
  source_dataset_id text,
  mapping_version integer not null default 1,
  discovered_count bigint not null default 0 check (discovered_count >= 0),
  accepted_count bigint not null default 0 check (accepted_count >= 0),
  rejected_count bigint not null default 0 check (rejected_count >= 0),
  duplicate_count bigint not null default 0 check (duplicate_count >= 0),
  review_required_count bigint not null default 0 check (review_required_count >= 0),
  checkpoint jsonb not null default '{}'::jsonb check (jsonb_typeof(checkpoint) = 'object'),
  safe_error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (job_id, fleet_id) references public.enterprise_import_jobs(id, fleet_id) on delete cascade,
  unique (fleet_id, job_id, dataset_key),
  unique (id, fleet_id, job_id)
);

create table if not exists public.enterprise_import_files (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  job_id uuid not null,
  dataset_id uuid,
  intent_nonce_hash text not null unique,
  object_key text not null unique,
  original_name text not null,
  declared_mime text not null,
  detected_mime text,
  expected_bytes bigint not null check (expected_bytes > 0),
  actual_bytes bigint check (actual_bytes > 0),
  sha256 text,
  state text not null default 'intent' check (state in (
    'intent','uploaded','quarantined','scanning','clean','rejected','expired','deleted'
  )),
  intent_expires_at timestamptz not null,
  scan_completed_at timestamptz,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  foreign key (job_id, fleet_id) references public.enterprise_import_jobs(id, fleet_id) on delete cascade,
  foreign key (dataset_id, fleet_id, job_id)
    references public.enterprise_import_datasets(id, fleet_id, job_id) on delete restrict
);

create table if not exists public.enterprise_import_staging (
  id bigint generated always as identity primary key,
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  job_id uuid not null,
  dataset_id uuid not null,
  source_record_id text not null,
  source_record_hash text not null,
  normalized_record jsonb not null check (jsonb_typeof(normalized_record) = 'object'),
  validation_state text not null check (validation_state in ('accepted','rejected','review_required','duplicate')),
  validation_codes text[] not null default '{}',
  chunk_id uuid not null,
  staged_at timestamptz not null default now(),
  applied_at timestamptz,
  destination_record_id text,
  unique (fleet_id, job_id, dataset_id, source_record_id),
  foreign key (job_id, fleet_id) references public.enterprise_import_jobs(id, fleet_id) on delete cascade,
  foreign key (dataset_id, fleet_id, job_id)
    references public.enterprise_import_datasets(id, fleet_id, job_id) on delete restrict
);

create table if not exists public.enterprise_import_audit_events (
  id bigint generated always as identity primary key,
  fleet_id uuid not null references public.fleets(id) on delete restrict,
  job_id uuid not null,
  actor_id uuid references auth.users(id) on delete restrict,
  actor_kind text not null check (actor_kind in ('user','worker','system')),
  event_type text not null,
  revision bigint,
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object'),
  request_id text,
  created_at timestamptz not null default now(),
  foreign key (job_id, fleet_id) references public.enterprise_import_jobs(id, fleet_id) on delete cascade
);

create index if not exists enterprise_import_jobs_fleet_created_idx
  on public.enterprise_import_jobs (fleet_id, created_at desc);
create index if not exists enterprise_import_jobs_fleet_state_idx
  on public.enterprise_import_jobs (fleet_id, state, updated_at desc);
create index if not exists enterprise_import_datasets_job_idx
  on public.enterprise_import_datasets (fleet_id, job_id, state);
create index if not exists enterprise_import_files_job_idx
  on public.enterprise_import_files (fleet_id, job_id, state);
create index if not exists enterprise_import_staging_chunk_idx
  on public.enterprise_import_staging (fleet_id, job_id, chunk_id, id);
create index if not exists enterprise_import_staging_state_idx
  on public.enterprise_import_staging (fleet_id, job_id, validation_state, applied_at);
create index if not exists enterprise_import_audit_job_idx
  on public.enterprise_import_audit_events (fleet_id, job_id, created_at desc);

alter table public.enterprise_import_jobs enable row level security;
alter table public.enterprise_import_datasets enable row level security;
alter table public.enterprise_import_files enable row level security;
alter table public.enterprise_import_staging enable row level security;
alter table public.enterprise_import_audit_events enable row level security;

-- Owner-only read access. Data writes are deliberately withheld pending audited RPCs.
drop policy if exists enterprise_import_jobs_owner_read on public.enterprise_import_jobs;
create policy enterprise_import_jobs_owner_read on public.enterprise_import_jobs
  for select to authenticated
  using (exists (
    select 1 from public.fleet_members fm
    where fm.fleet_id = enterprise_import_jobs.fleet_id
      and fm.user_id = (select auth.uid())
      and fm.role = 'owner'
  ));

drop policy if exists enterprise_import_datasets_owner_read on public.enterprise_import_datasets;
create policy enterprise_import_datasets_owner_read on public.enterprise_import_datasets
  for select to authenticated
  using (exists (
    select 1 from public.fleet_members fm
    where fm.fleet_id = enterprise_import_datasets.fleet_id
      and fm.user_id = (select auth.uid())
      and fm.role = 'owner'
  ));

drop policy if exists enterprise_import_files_owner_read on public.enterprise_import_files;
create policy enterprise_import_files_owner_read on public.enterprise_import_files
  for select to authenticated
  using (exists (
    select 1 from public.fleet_members fm
    where fm.fleet_id = enterprise_import_files.fleet_id
      and fm.user_id = (select auth.uid())
      and fm.role = 'owner'
  ));

drop policy if exists enterprise_import_staging_owner_read on public.enterprise_import_staging;
create policy enterprise_import_staging_owner_read on public.enterprise_import_staging
  for select to authenticated
  using (exists (
    select 1 from public.fleet_members fm
    where fm.fleet_id = enterprise_import_staging.fleet_id
      and fm.user_id = (select auth.uid())
      and fm.role = 'owner'
  ));

drop policy if exists enterprise_import_audit_owner_read on public.enterprise_import_audit_events;
create policy enterprise_import_audit_owner_read on public.enterprise_import_audit_events
  for select to authenticated
  using (exists (
    select 1 from public.fleet_members fm
    where fm.fleet_id = enterprise_import_audit_events.fleet_id
      and fm.user_id = (select auth.uid())
      and fm.role = 'owner'
  ));

-- Explicitly remove any inherited/default table privileges before granting read-only access.
revoke all privileges on public.enterprise_import_jobs, public.enterprise_import_datasets,
  public.enterprise_import_files, public.enterprise_import_staging,
  public.enterprise_import_audit_events from public, anon, authenticated;

-- Explicitly grant read only; no browser-originated mutations are allowed by this proposal.
grant select on public.enterprise_import_jobs,
  public.enterprise_import_datasets,
  public.enterprise_import_files,
  public.enterprise_import_staging,
  public.enterprise_import_audit_events to authenticated;

commit;
