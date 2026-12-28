-- Distinguish newly uploaded quarantine objects from legacy objects already
-- stored in their final private bucket, so one worker can safely backfill both.
alter table private.file_scan_jobs
  add column source_type text not null default 'upload'
  check (source_type in ('upload', 'legacy'));

create or replace function public.create_legacy_file_scan_job(
  p_fleet_id uuid,
  p_created_by uuid,
  p_request_id uuid,
  p_target_bucket text,
  p_target_path text,
  p_expected_size bigint,
  p_expected_mime text
)
returns table(job_id uuid, state text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing private.file_scan_jobs%rowtype;
  v_id uuid;
  v_quarantine_path text;
  v_object_size bigint;
  v_object_mime text;
begin
  if (select auth.jwt() ->> 'role') is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_fleet_id is null or p_created_by is null or p_request_id is null then
    raise exception 'legacy_job_identity_required' using errcode = '22023';
  end if;
  if p_target_bucket is null or p_target_bucket not in (
    'vehicle-registrations','fleet-compliance-documents',
    'incident-photos','delivery-proof-private'
  ) then
    raise exception 'invalid_target_bucket' using errcode = '22023';
  end if;
  if p_target_path is null or length(p_target_path) > 1024
     or left(p_target_path, length(p_fleet_id::text) + 1) <> p_fleet_id::text || '/' then
    raise exception 'invalid_target_path' using errcode = '22023';
  end if;
  if p_expected_size is null or p_expected_size < 1 or p_expected_size > 10485760
     or p_expected_mime is null or p_expected_mime not in ('application/pdf','image/jpeg','image/png','image/webp') then
    raise exception 'invalid_legacy_file_metadata' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_target_bucket || ':' || p_target_path, 0)
  );

  select j.* into v_existing
  from private.file_scan_jobs j
  where j.fleet_id = p_fleet_id
    and j.target_bucket = p_target_bucket
    and j.target_path = p_target_path
  for update;
  if found then
    if v_existing.source_type <> 'legacy' then
      raise exception 'target_already_has_upload_job' using errcode = '23505';
    end if;
    return query select v_existing.id, v_existing.state;
    return;
  end if;

  select
    case when (o.metadata ->> 'size') ~ '^[0-9]+$'
      then (o.metadata ->> 'size')::bigint else null end,
    o.metadata ->> 'mimetype'
  into v_object_size, v_object_mime
  from storage.objects o
  where o.bucket_id = p_target_bucket and o.name = p_target_path;

  if not found then
    raise exception 'legacy_object_not_found' using errcode = 'P0002';
  end if;
  if v_object_size is distinct from p_expected_size
     or v_object_mime is distinct from p_expected_mime then
    raise exception 'legacy_object_metadata_mismatch' using errcode = '22023';
  end if;

  select j.* into v_existing
  from private.file_scan_jobs j
  where j.created_by = p_created_by and j.request_id = p_request_id
  for update;
  if found then
    if v_existing.fleet_id <> p_fleet_id
       or v_existing.target_bucket <> p_target_bucket
       or v_existing.target_path <> p_target_path
       or v_existing.source_type <> 'legacy' then
      raise exception 'idempotency_key_conflict' using errcode = '23505';
    end if;
    return query select v_existing.id, v_existing.state;
    return;
  end if;

  v_id := gen_random_uuid();
  v_quarantine_path := p_fleet_id::text || '/' || v_id::text || '/legacy';
  insert into private.file_scan_jobs (
    id, fleet_id, created_by, request_id, source_type,
    target_bucket, target_path, quarantine_path,
    expected_size, expected_mime, state, uploaded_at
  ) values (
    v_id, p_fleet_id, p_created_by, p_request_id, 'legacy',
    p_target_bucket, p_target_path, v_quarantine_path,
    p_expected_size, p_expected_mime, 'uploaded', pg_catalog.now()
  );

  return query select v_id, 'uploaded'::text;
end;
$$;

revoke all on function public.create_legacy_file_scan_job(uuid,uuid,uuid,text,text,bigint,text)
  from public, anon, authenticated;
grant execute on function public.create_legacy_file_scan_job(uuid,uuid,uuid,text,text,bigint,text)
  to service_role;

drop function public.claim_file_scan_jobs(uuid, integer, integer);
create function public.claim_file_scan_jobs(
  p_worker_id uuid,
  p_limit integer default 10,
  p_lease_seconds integer default 120
)
returns table(
  id uuid,
  fleet_id uuid,
  target_bucket text,
  target_path text,
  quarantine_path text,
  expected_size bigint,
  expected_mime text,
  attempt_count integer,
  lease_expires_at timestamptz,
  source_type text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select auth.jwt() ->> 'role') is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return query
  select j.id, j.fleet_id, j.target_bucket, j.target_path,
         j.quarantine_path, j.expected_size, j.expected_mime,
         j.attempt_count, j.lease_expires_at, j.source_type
  from private.claim_file_scan_jobs(p_worker_id, p_limit, p_lease_seconds) j;
end;
$$;
revoke all on function public.claim_file_scan_jobs(uuid,integer,integer)
  from public, anon, authenticated;
grant execute on function public.claim_file_scan_jobs(uuid,integer,integer)
  to service_role;

create or replace function public.list_legacy_file_scan_objects(
  p_after_bucket text default '',
  p_after_path text default '',
  p_limit integer default 100
)
returns table(
  bucket_id text,
  object_path text,
  fleet_id uuid,
  created_by uuid,
  expected_size bigint,
  expected_mime text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select auth.jwt() ->> 'role') is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return query
  select o.bucket_id, o.name, f.id, coalesce(u.id, f.owner_user_id),
         case when (o.metadata ->> 'size') ~ '^[0-9]+$'
           then (o.metadata ->> 'size')::bigint else null end,
         o.metadata ->> 'mimetype'
  from storage.objects o
  join public.fleets f on f.id::text = split_part(o.name, '/', 1)
  left join auth.users u on u.id::text = o.owner_id
  where o.bucket_id in (
    'vehicle-registrations','fleet-compliance-documents',
    'incident-photos','delivery-proof-private'
  )
    and coalesce(u.id, f.owner_user_id) is not null
    and case when (o.metadata ->> 'size') ~ '^[0-9]+$'
      then (o.metadata ->> 'size')::bigint else null end between 1 and 10485760
    and (o.metadata ->> 'mimetype') in (
      'application/pdf','image/jpeg','image/png','image/webp'
    )
    and (o.bucket_id, o.name) > (coalesce(p_after_bucket, ''), coalesce(p_after_path, ''))
    and not exists (
      select 1 from private.file_scan_jobs j
      where j.fleet_id = f.id
        and j.target_bucket = o.bucket_id
        and j.target_path = o.name
    )
  order by o.bucket_id, o.name
  limit greatest(1, least(coalesce(p_limit, 100), 500));
end;
$$;
revoke all on function public.list_legacy_file_scan_objects(text,text,integer)
  from public, anon, authenticated;
grant execute on function public.list_legacy_file_scan_objects(text,text,integer)
  to service_role;
