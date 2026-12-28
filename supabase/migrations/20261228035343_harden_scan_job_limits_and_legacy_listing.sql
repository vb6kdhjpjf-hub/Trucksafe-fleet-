create or replace function public.create_file_scan_job(
 p_fleet_id uuid,p_created_by uuid,p_request_id uuid,p_target_bucket text,
 p_target_path text,p_expected_size bigint,p_expected_mime text
)
returns table(job_id uuid,quarantine_path text,state text)
language plpgsql security definer set search_path=''
as $$
declare
 v_existing private.file_scan_jobs%rowtype;
 v_id uuid;
 v_quarantine_path text;
 v_active integer;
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

 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_created_by::text,0));
 select j.* into v_existing from private.file_scan_jobs j
 where j.created_by=p_created_by and j.request_id=p_request_id for update;
 if found then
  if v_existing.fleet_id<>p_fleet_id or v_existing.target_bucket<>p_target_bucket
   or v_existing.target_path<>p_target_path or v_existing.expected_size<>p_expected_size
   or v_existing.expected_mime<>p_expected_mime then
   raise exception 'idempotency_key_conflict' using errcode='23505';
  end if;
  return query select v_existing.id,v_existing.quarantine_path,v_existing.state;
  return;
 end if;

 update private.file_scan_jobs j
 set state='expired',error_code='upload_expired',updated_at=pg_catalog.now()
 where j.created_by=p_created_by and j.state='pending_upload'
   and j.created_at < pg_catalog.now()-interval '2 hours';

 select count(*) into v_active from private.file_scan_jobs j
 where j.created_by=p_created_by
   and j.state in ('pending_upload','uploaded','scanning','retryable_error');
 if v_active>=10 then
  raise exception 'active_scan_job_limit' using errcode='54000';
 end if;

 v_id:=gen_random_uuid();
 v_quarantine_path:=p_fleet_id::text||'/'||v_id::text||'/upload';
 insert into private.file_scan_jobs(id,fleet_id,created_by,request_id,target_bucket,target_path,
   quarantine_path,expected_size,expected_mime,state)
 values(v_id,p_fleet_id,p_created_by,p_request_id,p_target_bucket,p_target_path,
   v_quarantine_path,p_expected_size,p_expected_mime,'pending_upload');
 return query select v_id,v_quarantine_path,'pending_upload'::text;
end;
$$;
revoke all on function public.create_file_scan_job(uuid,uuid,uuid,text,text,bigint,text) from public,anon,authenticated;
grant execute on function public.create_file_scan_job(uuid,uuid,uuid,text,text,bigint,text) to service_role;

create or replace function private.claim_file_scan_jobs(p_worker_id uuid,p_limit integer default 10,p_lease_seconds integer default 120)
returns setof private.file_scan_jobs
language plpgsql security definer set search_path=''
as $$
begin
 if p_worker_id is null then raise exception 'worker_id_required' using errcode='22023'; end if;
 update private.file_scan_jobs j
 set state='expired',error_code='upload_expired',updated_at=pg_catalog.now()
 where j.state='pending_upload' and j.created_at<pg_catalog.now()-interval '2 hours';
 return query
 with candidates as (
  select j.id from private.file_scan_jobs j
  where (j.state in ('uploaded','retryable_error') or (j.state='scanning' and j.lease_expires_at<pg_catalog.now()))
   and j.attempt_count<5
  order by j.created_at,j.id
  for update skip locked
  limit greatest(1,least(coalesce(p_limit,10),20))
 )
 update private.file_scan_jobs j
 set state='scanning',worker_id=p_worker_id,
  lease_expires_at=pg_catalog.now()+pg_catalog.make_interval(secs=>greatest(30,least(coalesce(p_lease_seconds,120),600))),
  attempt_count=j.attempt_count+1,updated_at=pg_catalog.now()
 from candidates c where j.id=c.id returning j.*;
end;
$$;
revoke all on function private.claim_file_scan_jobs(uuid,integer,integer) from public,anon,authenticated;
grant execute on function private.claim_file_scan_jobs(uuid,integer,integer) to service_role;

create or replace function public.list_legacy_file_scan_objects(
 p_after_bucket text default '',p_after_path text default '',p_limit integer default 100
)
returns table(bucket_id text,object_path text,fleet_id uuid,created_by uuid,expected_size bigint,expected_mime text)
language plpgsql security definer set search_path=''
as $$
begin
 if (select auth.jwt()->>'role') is distinct from 'service_role' then
  raise exception 'service_role_required' using errcode='42501';
 end if;
 return query
 select o.bucket_id,o.name,f.id,coalesce(u.id,f.owner_user_id),
  case when (o.metadata->>'size') ~ '^[0-9]+$' then (o.metadata->>'size')::bigint else null end,
  o.metadata->>'mimetype'
 from storage.objects o
 join public.fleets f on f.id::text=split_part(o.name,'/',1)
 left join auth.users u on u.id::text=o.owner_id
 where o.bucket_id in ('vehicle-registrations','fleet-compliance-documents','incident-photos','delivery-proof-private')
  and coalesce(u.id,f.owner_user_id) is not null
  and case when (o.metadata->>'size') ~ '^[0-9]+$' then (o.metadata->>'size')::bigint else null end between 1 and 10485760
  and (o.metadata->>'mimetype') in ('application/pdf','image/jpeg','image/png','image/webp')
  and (o.bucket_id,o.name)>(coalesce(p_after_bucket,''),coalesce(p_after_path,''))
  and not exists (
   select 1 from private.file_scan_jobs j
   where j.fleet_id=f.id and j.target_bucket=o.bucket_id and j.target_path=o.name
    and j.state<>'pending_upload'
  )
 order by o.bucket_id,o.name
 limit greatest(1,least(coalesce(p_limit,100),500));
end;
$$;
revoke all on function public.list_legacy_file_scan_objects(text,text,integer) from public,anon,authenticated;
grant execute on function public.list_legacy_file_scan_objects(text,text,integer) to service_role;