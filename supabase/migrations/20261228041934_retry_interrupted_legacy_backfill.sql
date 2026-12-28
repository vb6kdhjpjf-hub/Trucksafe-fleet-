-- Backfill retries must include legacy jobs whose quarantine copy may not
-- have completed. Terminal jobs are excluded; active jobs are safe to resume
-- because the quarantine upload is content-hash checked and non-upserting.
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
        and j.state in ('clean','infected','expired')
    )
    and not exists (
      select 1 from private.file_scan_jobs j
      where j.fleet_id = f.id
        and j.target_bucket = o.bucket_id
        and j.target_path = o.name
        and j.source_type <> 'legacy'
    )
  order by o.bucket_id, o.name
  limit greatest(1, least(coalesce(p_limit, 100), 500));
end;
$$;
revoke all on function public.list_legacy_file_scan_objects(text,text,integer)
  from public, anon, authenticated;
grant execute on function public.list_legacy_file_scan_objects(text,text,integer)
  to service_role;
