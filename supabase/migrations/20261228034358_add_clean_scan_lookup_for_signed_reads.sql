create or replace function public.get_clean_file_scan_job_by_path(p_fleet_id uuid,p_target_bucket text,p_target_path text)
returns jsonb
language plpgsql security definer set search_path=''
as $$
declare v_job jsonb;
begin
 if (select auth.jwt()->>'role') is distinct from 'service_role' then
  raise exception 'service_role_required' using errcode='42501';
 end if;
 select pg_catalog.to_jsonb(j) into v_job
 from private.file_scan_jobs j
 where j.fleet_id=p_fleet_id and j.target_bucket=p_target_bucket
   and j.target_path=p_target_path and j.state='clean' and j.sha256 is not null;
 return v_job;
end;
$$;
revoke all on function public.get_clean_file_scan_job_by_path(uuid,text,text) from public,anon,authenticated;
grant execute on function public.get_clean_file_scan_job_by_path(uuid,text,text) to service_role;