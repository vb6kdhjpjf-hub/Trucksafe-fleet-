-- Keep legacy jobs invisible to the scanner worker until their quarantine copy is complete.
-- Interrupted backfills remain pending and can safely resume the same deterministic object path.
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
    p_expected_size, p_expected_mime, 'pending_upload', null
  );

  return query select v_id, 'pending_upload'::text;
end;
$$;
revoke all on function public.create_legacy_file_scan_job(uuid,uuid,uuid,text,text,bigint,text)
  from public, anon, authenticated;
grant execute on function public.create_legacy_file_scan_job(uuid,uuid,uuid,text,text,bigint,text)
  to service_role;
