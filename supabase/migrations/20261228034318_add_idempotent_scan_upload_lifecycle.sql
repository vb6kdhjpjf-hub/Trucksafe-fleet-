alter table private.file_scan_jobs
  add column request_id uuid;
alter table private.file_scan_jobs
  alter column created_by set not null;
alter table private.file_scan_jobs
  alter column request_id set not null;
create unique index file_scan_jobs_actor_request_uidx
  on private.file_scan_jobs (created_by, request_id);

create or replace function public.create_file_scan_job(
 p_fleet_id uuid,
 p_created_by uuid,
 p_request_id uuid,
 p_target_bucket text,
 p_target_path text,
 p_expected_size bigint,
 p_expected_mime text
)
returns table(job_id uuid, quarantine_path text, state text)
language plpgsql security definer set search_path=''
as $$
declare
 v_existing private.file_scan_jobs%rowtype;
 v_id uuid;
 v_quarantine_path text;
begin
 if (select auth.jwt()->>'role') is distinct from 'service_role' then
  raise exception 'service_role_required' using errcode='42501';
 end if;
 if p_fleet_id is null or p_created_by is null or p_request_id is null then
  raise exception 'job_identity_required' using errcode='22023';
 end if;
 if p_target_bucket not in ('vehicle-registrations','fleet-compliance-documents','incident-photos','delivery-proof-private') then
  raise exception 'invalid_target_bucket' using errcode='22023';
 end if;
 if p_target_path is null or length(p_target_path)>1024 or left(p_target_path,length(p_fleet_id::text)+1)<>p_fleet_id::text||'/' then
  raise exception 'invalid_target_path' using errcode='22023';
 end if;
 if p_expected_size is null or p_expected_size<1 or p_expected_size>10485760 then
  raise exception 'invalid_file_size' using errcode='22023';
 end if;
 if p_expected_mime not in ('application/pdf','image/jpeg','image/png','image/webp') then
  raise exception 'invalid_file_mime' using errcode='22023';
 end if;
 select j.* into v_existing from private.file_scan_jobs j
 where j.created_by=p_created_by and j.request_id=p_request_id
 for update;
 if found then
  if v_existing.fleet_id<>p_fleet_id or v_existing.target_bucket<>p_target_bucket
    or v_existing.target_path<>p_target_path or v_existing.expected_size<>p_expected_size
    or v_existing.expected_mime<>p_expected_mime then
   raise exception 'idempotency_key_conflict' using errcode='23505';
  end if;
  return query select v_existing.id,v_existing.quarantine_path,v_existing.state;
  return;
 end if;
 v_id:=gen_random_uuid();
 v_quarantine_path:=p_fleet_id::text||'/'||v_id::text||'/upload';
 insert into private.file_scan_jobs(
  id,fleet_id,created_by,request_id,target_bucket,target_path,quarantine_path,
  expected_size,expected_mime,state
 ) values (
  v_id,p_fleet_id,p_created_by,p_request_id,p_target_bucket,p_target_path,
  v_quarantine_path,p_expected_size,p_expected_mime,'pending_upload'
 );
 return query select v_id,v_quarantine_path,'pending_upload'::text;
end;
$$;
revoke all on function public.create_file_scan_job(uuid,uuid,uuid,text,text,bigint,text) from public,anon,authenticated;
grant execute on function public.create_file_scan_job(uuid,uuid,uuid,text,text,bigint,text) to service_role;

create or replace function public.mark_file_scan_uploaded(p_job_id uuid,p_created_by uuid)
returns text
language plpgsql security definer set search_path=''
as $$
declare v_state text;
begin
 if (select auth.jwt()->>'role') is distinct from 'service_role' then
  raise exception 'service_role_required' using errcode='42501';
 end if;
 update private.file_scan_jobs j
 set state='uploaded',uploaded_at=pg_catalog.now(),updated_at=pg_catalog.now()
 where j.id=p_job_id and j.created_by=p_created_by and j.state='pending_upload'
 returning j.state into v_state;
 if v_state is not null then return v_state; end if;
 select j.state into v_state from private.file_scan_jobs j
 where j.id=p_job_id and j.created_by=p_created_by;
 if v_state is null then raise exception 'scan_job_not_found' using errcode='P0002'; end if;
 if v_state in ('uploaded','scanning','clean','infected') then return v_state; end if;
 raise exception 'scan_job_not_uploadable' using errcode='55000';
end;
$$;
revoke all on function public.mark_file_scan_uploaded(uuid,uuid) from public,anon,authenticated;
grant execute on function public.mark_file_scan_uploaded(uuid,uuid) to service_role;

create or replace function public.get_file_scan_job(p_job_id uuid)
returns jsonb
language plpgsql security definer set search_path=''
as $$
declare v_job jsonb;
begin
 if (select auth.jwt()->>'role') is distinct from 'service_role' then
  raise exception 'service_role_required' using errcode='42501';
 end if;
 select pg_catalog.to_jsonb(j) into v_job from private.file_scan_jobs j where j.id=p_job_id;
 if v_job is null then raise exception 'scan_job_not_found' using errcode='P0002'; end if;
 return v_job;
end;
$$;
revoke all on function public.get_file_scan_job(uuid) from public,anon,authenticated;
grant execute on function public.get_file_scan_job(uuid) to service_role;

create or replace function public.expire_pending_file_scan_job(p_job_id uuid,p_created_by uuid)
returns text
language plpgsql security definer set search_path=''
as $$
declare v_state text;
begin
 if (select auth.jwt()->>'role') is distinct from 'service_role' then
  raise exception 'service_role_required' using errcode='42501';
 end if;
 update private.file_scan_jobs j set state='expired',updated_at=pg_catalog.now()
 where j.id=p_job_id and j.created_by=p_created_by and j.state='pending_upload'
 returning j.state into v_state;
 if v_state is not null then return v_state; end if;
 select j.state into v_state from private.file_scan_jobs j where j.id=p_job_id and j.created_by=p_created_by;
 if v_state is null then raise exception 'scan_job_not_found' using errcode='P0002'; end if;
 return v_state;
end;
$$;
revoke all on function public.expire_pending_file_scan_job(uuid,uuid) from public,anon,authenticated;
grant execute on function public.expire_pending_file_scan_job(uuid,uuid) to service_role;
