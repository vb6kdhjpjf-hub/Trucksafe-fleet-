create or replace function private.file_scan_is_clean(p_bucket text,p_path text)
returns boolean language sql stable security definer set search_path=''
as $$
  select (select auth.uid()) is not null
     and exists (
       select 1 from private.file_scan_jobs j
       where j.target_bucket=p_bucket and j.target_path=p_path
         and j.state='clean' and j.sha256 is not null
     );
$$;
revoke all on function private.file_scan_is_clean(text,text) from public,anon;
grant execute on function private.file_scan_is_clean(text,text) to authenticated,service_role;
