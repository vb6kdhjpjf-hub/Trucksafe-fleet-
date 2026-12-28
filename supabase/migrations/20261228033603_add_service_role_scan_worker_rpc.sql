create or replace function public.claim_file_scan_jobs(
  p_worker_id uuid,p_limit integer default 10,p_lease_seconds integer default 120
)
returns table (
  id uuid,fleet_id uuid,target_bucket text,target_path text,quarantine_path text,
  expected_size bigint,expected_mime text,attempt_count integer,lease_expires_at timestamptz
)
language plpgsql security definer set search_path=''
as $$
begin
  if (select auth.jwt() ->> 'role') is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode='42501';
  end if;
  return query
  select j.id,j.fleet_id,j.target_bucket,j.target_path,j.quarantine_path,
         j.expected_size,j.expected_mime,j.attempt_count,j.lease_expires_at
  from private.claim_file_scan_jobs(p_worker_id,p_limit,p_lease_seconds) j;
end;
$$;
revoke all on function public.claim_file_scan_jobs(uuid,integer,integer) from public,anon,authenticated;
grant execute on function public.claim_file_scan_jobs(uuid,integer,integer) to service_role;

create or replace function public.finish_file_scan_job(
  p_job_id uuid,p_worker_id uuid,p_verdict text,p_sha256 text default null,
  p_scanner_version text default null,p_error_code text default null
)
returns text language plpgsql security definer set search_path=''
as $$
declare v_state text;
begin
  if (select auth.jwt() ->> 'role') is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode='42501';
  end if;
  if p_verdict is null or p_verdict not in ('clean','infected','retryable_error') then
    raise exception 'invalid_verdict' using errcode='22023';
  end if;
  if p_job_id is null or p_worker_id is null then
    raise exception 'job_and_worker_required' using errcode='22023';
  end if;
  if p_verdict in ('clean','infected') and
     (p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$') then
    raise exception 'valid_sha256_required' using errcode='22023';
  end if;
  if p_scanner_version is not null and length(p_scanner_version)>100 then
    raise exception 'scanner_version_too_long' using errcode='22023';
  end if;
  if p_error_code is not null and length(p_error_code)>80 then
    raise exception 'error_code_too_long' using errcode='22023';
  end if;
  update private.file_scan_jobs j
  set state=p_verdict,
      sha256=case when p_verdict in ('clean','infected') then p_sha256 else j.sha256 end,
      scanner_version=coalesce(p_scanner_version,j.scanner_version),
      error_code=case when p_verdict='retryable_error' then p_error_code else null end,
      scanned_at=case when p_verdict in ('clean','infected') then pg_catalog.now() else j.scanned_at end,
      worker_id=null,lease_expires_at=null,updated_at=pg_catalog.now()
  where j.id=p_job_id and j.worker_id=p_worker_id and j.state='scanning'
    and j.lease_expires_at >= pg_catalog.now()
  returning j.state into v_state;
  if v_state is null then raise exception 'scan_job_lease_lost' using errcode='40001'; end if;
  return v_state;
end;
$$;
revoke all on function public.finish_file_scan_job(uuid,uuid,text,text,text,text) from public,anon,authenticated;
grant execute on function public.finish_file_scan_job(uuid,uuid,text,text,text,text) to service_role;
