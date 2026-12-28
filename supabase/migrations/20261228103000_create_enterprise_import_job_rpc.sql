-- First authenticated enterprise-import job creation RPC.
-- The browser can request a fleet selection, but the RPC re-checks owner
-- membership from auth.uid() before any privileged write. No file upload,
-- worker, staging write, or cutover is enabled by this migration.

alter table public.enterprise_import_jobs
  add column idempotency_key text;

alter table public.enterprise_import_jobs
  add constraint enterprise_import_jobs_idempotency_key_check
  check (
    idempotency_key is null
    or idempotency_key ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
  );

create unique index enterprise_import_jobs_fleet_idempotency_idx
  on public.enterprise_import_jobs(fleet_id,idempotency_key)
  where idempotency_key is not null;

comment on column public.enterprise_import_jobs.idempotency_key is
  'Client-generated request UUID used only for retry-safe job creation; unique within a fleet.';

create or replace function public.create_enterprise_import_job(
  p_fleet_id uuid,
  p_source_type text,
  p_source_label text,
  p_dataset_keys text[],
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_idempotency_key text;
  v_existing public.enterprise_import_jobs%rowtype;
  v_existing_keys text[];
  v_requested_keys text[];
  v_unique_count integer;
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner']::text[]) then
    raise exception 'Only the fleet owner may create an enterprise import job' using errcode='42501';
  end if;
  if p_source_type is distinct from 'file_bundle' then
    raise exception 'This import source is not enabled' using errcode='22023';
  end if;
  if p_source_label is not null and (
    length(btrim(p_source_label)) > 120
    or p_source_label ~ '[[:cntrl:]]'
  ) then
    raise exception 'Invalid source label' using errcode='22023';
  end if;
  if p_idempotency_key is null or p_idempotency_key !~*
    '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' then
    raise exception 'A valid idempotency UUID is required' using errcode='22023';
  end if;
  v_idempotency_key := pg_catalog.lower(p_idempotency_key);

  if p_dataset_keys is null or cardinality(p_dataset_keys) not between 1 and 12
     or exists(select 1 from unnest(p_dataset_keys) as requested(dataset_key) where dataset_key is null) then
    raise exception 'Select between one and twelve supported datasets' using errcode='22023';
  end if;

  select count(distinct requested.dataset_key)
    into v_unique_count
  from unnest(p_dataset_keys) as requested(dataset_key);
  if v_unique_count <> cardinality(p_dataset_keys) then
    raise exception 'Duplicate dataset selections are not allowed' using errcode='22023';
  end if;
  if exists (
    select 1
    from unnest(p_dataset_keys) as requested(dataset_key)
    where requested.dataset_key not in (
      'drivers','vehicles','customers','jobs','trips','delivery_documents',
      'fuel_transactions','expenses','maintenance_records','invoices','payments','documents'
    )
  ) then
    raise exception 'Unsupported enterprise import dataset' using errcode='22023';
  end if;

  select array_agg(requested.dataset_key order by requested.dataset_key)
    into v_requested_keys
  from unnest(p_dataset_keys) as requested(dataset_key);

  -- Unique-index arbitration serializes retries across concurrent requests.
  insert into public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,idempotency_key
  ) values (
    p_fleet_id,v_actor,'file_bundle',nullif(btrim(coalesce(p_source_label,'')),''),
    'draft',1,v_idempotency_key
  )
  on conflict (fleet_id,idempotency_key) where idempotency_key is not null
  do nothing
  returning id into v_job_id;

  if v_job_id is null then
    select j.* into v_existing
    from public.enterprise_import_jobs j
    where j.fleet_id=p_fleet_id and j.idempotency_key=v_idempotency_key
    for update;
    if not found then
      raise exception 'Import job idempotency conflict could not be resolved' using errcode='40001';
    end if;

    select array_agg(d.dataset_key order by d.dataset_key)
      into v_existing_keys
    from public.enterprise_import_datasets d
    where d.fleet_id=p_fleet_id and d.job_id=v_existing.id;

    if v_existing.created_by is distinct from v_actor
       or v_existing.source_type is distinct from 'file_bundle'
       or v_existing.source_label is distinct from nullif(btrim(coalesce(p_source_label,'')),'')
       or v_existing_keys is distinct from v_requested_keys then
      raise exception 'Idempotency key was already used with different import data' using errcode='22023';
    end if;

    return jsonb_build_object(
      'job_id',v_existing.id,
      'state',v_existing.state,
      'revision',v_existing.revision,
      'dataset_keys',to_jsonb(v_existing_keys),
      'replayed',true
    );
  end if;

  insert into public.enterprise_import_datasets(fleet_id,job_id,dataset_key)
  select p_fleet_id,v_job_id,requested.dataset_key
  from unnest(v_requested_keys) as requested(dataset_key)
  order by requested.dataset_key;

  insert into public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  ) values (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','file_bundle','dataset_keys',to_jsonb(v_requested_keys)),
    v_idempotency_key
  );

  return jsonb_build_object(
    'job_id',v_job_id,
    'state','draft',
    'revision',1,
    'dataset_keys',to_jsonb(v_requested_keys),
    'replayed',false
  );
end;
$function$;

revoke all on function public.create_enterprise_import_job(uuid,text,text,text[],text)
  from public,anon;
grant execute on function public.create_enterprise_import_job(uuid,text,text,text[],text)
  to authenticated;
