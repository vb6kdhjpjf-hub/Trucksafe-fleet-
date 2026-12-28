-- Legacy backfill transfers can be interrupted for longer than the normal
-- two-hour browser upload window. Keep them pending and resumable; only expire
-- regular user uploads automatically.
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

  update private.file_scan_jobs j
  set state = 'expired',
      error_code = 'upload_expired',
      updated_at = pg_catalog.now()
  where j.state = 'pending_upload'
    and j.source_type = 'upload'
    and j.created_at < pg_catalog.now() - interval '2 hours';

  update private.file_scan_jobs j
  set state = 'expired',
      error_code = 'retry_limit_exceeded',
      worker_id = null,
      lease_expires_at = null,
      updated_at = pg_catalog.now()
  where j.state = 'scanning'
    and j.lease_expires_at < pg_catalog.now()
    and j.attempt_count >= 5;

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
      lease_expires_at = pg_catalog.now() + pg_catalog.make_interval(
        secs => greatest(30, least(coalesce(p_lease_seconds, 120), 600))
      ),
      attempt_count = j.attempt_count + 1,
      updated_at = pg_catalog.now()
  from candidates c
  where j.id = c.id
  returning j.*;
end;
$$;
revoke all on function private.claim_file_scan_jobs(uuid,integer,integer)
  from public, anon, authenticated;
grant execute on function private.claim_file_scan_jobs(uuid,integer,integer)
  to service_role;
