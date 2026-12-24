-- Fleet compliance document center and first-class trailers.
-- Test-first migration: additive only; no existing records are deleted or rewritten.
begin;

create table if not exists public.trailers (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete cascade,
  registration_number text not null,
  make text,
  model text,
  year integer,
  trailer_type text not null default 'general',
  assigned_vehicle_id uuid,
  gross_weight_kg numeric,
  tare_weight_kg numeric,
  length_cm numeric,
  width_cm numeric,
  height_cm numeric,
  axle_count integer,
  test_due_at date,
  insurance_due_at date,
  registration_due_at date,
  status text not null default 'available'
    check (status in ('available','assigned','in_use','maintenance','inactive')),
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (fleet_id,id),
  unique (fleet_id,registration_number),
  constraint trailers_assigned_vehicle_same_fleet_fkey
    foreign key (fleet_id,assigned_vehicle_id)
    references public.vehicles(fleet_id,id) on delete restrict,
  constraint trailers_positive_dimensions check (
    (gross_weight_kg is null or gross_weight_kg > 0) and
    (tare_weight_kg is null or tare_weight_kg >= 0) and
    (length_cm is null or length_cm > 0) and
    (width_cm is null or width_cm > 0) and
    (height_cm is null or height_cm > 0) and
    (axle_count is null or axle_count > 0) and
    (year is null or year between 1950 and 2100)
  )
);

create index if not exists trailers_fleet_status_idx on public.trailers(fleet_id,status);
create index if not exists trailers_assigned_vehicle_idx on public.trailers(fleet_id,assigned_vehicle_id);

alter table public.trailers enable row level security;
drop policy if exists trailers_select_members on public.trailers;
create policy trailers_select_members on public.trailers
for select to authenticated using (private.is_fleet_member(fleet_id));
drop policy if exists trailers_insert_managers on public.trailers;
create policy trailers_insert_managers on public.trailers
for insert to authenticated with check (private.has_fleet_role(fleet_id,array['owner','fleet_manager']));
drop policy if exists trailers_update_managers on public.trailers;
create policy trailers_update_managers on public.trailers
for update to authenticated using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']))
with check (private.has_fleet_role(fleet_id,array['owner','fleet_manager']));
drop policy if exists trailers_delete_managers on public.trailers;
create policy trailers_delete_managers on public.trailers
for delete to authenticated using (private.has_fleet_role(fleet_id,array['owner','fleet_manager']));

create table if not exists public.fleet_compliance_documents (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete cascade,
  entity_type text not null check (entity_type in ('vehicle','driver','trailer','maintenance','equipment')),
  vehicle_id uuid,
  driver_id uuid,
  trailer_id uuid,
  maintenance_record_id uuid references public.maintenance_records(id) on delete restrict,
  document_type text not null check (document_type in (
    'vehicle_registration','vehicle_test','vehicle_insurance',
    'driver_license','driver_permit','driver_medical_certificate',
    'trailer_registration','trailer_test','trailer_insurance',
    'maintenance_invoice','maintenance_warranty',
    'equipment_manual','equipment_certificate','other'
  )),
  title text not null,
  file_path text not null unique,
  original_filename text not null,
  mime_type text not null,
  file_size_bytes bigint not null check (file_size_bytes between 1 and 10485760),
  document_number text,
  issued_at date,
  expires_at date,
  verification_status text not null default 'pending'
    check (verification_status in ('pending','verified','rejected','expired')),
  verified_at timestamptz,
  verified_by uuid references auth.users(id) on delete set null,
  verification_note text,
  rejection_reason text,
  uploaded_by uuid not null references auth.users(id),
  uploaded_at timestamptz not null default now(),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fleet_documents_exactly_one_entity check (
    num_nonnulls(vehicle_id,driver_id,trailer_id,maintenance_record_id)=1
  ),
  constraint fleet_documents_entity_type_matches check (
    (entity_type='vehicle' and vehicle_id is not null) or
    (entity_type='driver' and driver_id is not null) or
    (entity_type='trailer' and trailer_id is not null) or
    (entity_type='maintenance' and maintenance_record_id is not null) or
    (entity_type='equipment' and vehicle_id is not null)
  ),
  constraint fleet_documents_verification_metadata check (
    verification_status <> 'verified' or
    (verified_at is not null and verified_by is not null and nullif(btrim(verification_note),'') is not null)
  ),
  constraint fleet_documents_rejection_metadata check (
    verification_status <> 'rejected' or nullif(btrim(rejection_reason),'') is not null
  ),
  constraint fleet_documents_expiry_order check (
    issued_at is null or expires_at is null or expires_at >= issued_at
  ),
  constraint fleet_documents_vehicle_same_fleet_fkey
    foreign key (fleet_id,vehicle_id) references public.vehicles(fleet_id,id) on delete restrict,
  constraint fleet_documents_driver_same_fleet_fkey
    foreign key (fleet_id,driver_id) references public.drivers(fleet_id,id) on delete restrict,
  constraint fleet_documents_trailer_same_fleet_fkey
    foreign key (fleet_id,trailer_id) references public.trailers(fleet_id,id) on delete restrict
);

create index if not exists fleet_documents_fleet_expiry_idx
  on public.fleet_compliance_documents(fleet_id,expires_at)
  where archived_at is null;
create index if not exists fleet_documents_vehicle_type_idx
  on public.fleet_compliance_documents(fleet_id,vehicle_id,document_type)
  where archived_at is null;
create index if not exists fleet_documents_driver_type_idx
  on public.fleet_compliance_documents(fleet_id,driver_id,document_type)
  where archived_at is null;
create index if not exists fleet_documents_trailer_type_idx
  on public.fleet_compliance_documents(fleet_id,trailer_id,document_type)
  where archived_at is null;

alter table public.fleet_compliance_documents enable row level security;
drop policy if exists fleet_documents_read_scoped on public.fleet_compliance_documents;
create policy fleet_documents_read_scoped on public.fleet_compliance_documents
for select to authenticated using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','safety_manager']) or
  (entity_type='driver' and exists (
    select 1 from public.drivers d
    where d.id=driver_id and d.fleet_id=fleet_id and d.user_id=(select auth.uid())
  ))
);
drop policy if exists fleet_documents_insert_managers on public.fleet_compliance_documents;
create policy fleet_documents_insert_managers on public.fleet_compliance_documents
for insert to authenticated with check (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','safety_manager'])
  and uploaded_by=(select auth.uid())
);
drop policy if exists fleet_documents_update_reviewers on public.fleet_compliance_documents;
create policy fleet_documents_update_reviewers on public.fleet_compliance_documents
for update to authenticated
using (private.has_fleet_role(fleet_id,array['owner','fleet_manager','safety_manager']))
with check (private.has_fleet_role(fleet_id,array['owner','fleet_manager','safety_manager']));
-- Deliberately no DELETE policy: records are archived, not erased.

create table if not exists public.fleet_compliance_document_audit (
  id bigint generated always as identity primary key,
  fleet_id uuid not null references public.fleets(id) on delete cascade,
  document_id uuid not null references public.fleet_compliance_documents(id) on delete restrict,
  event_type text not null check (event_type in ('uploaded','metadata_updated','verified','rejected','archived')),
  actor_id uuid references auth.users(id) on delete set null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists fleet_document_audit_doc_idx
  on public.fleet_compliance_document_audit(fleet_id,document_id,created_at desc);
alter table public.fleet_compliance_document_audit enable row level security;
drop policy if exists fleet_document_audit_read_managers on public.fleet_compliance_document_audit;
create policy fleet_document_audit_read_managers on public.fleet_compliance_document_audit
for select to authenticated using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','safety_manager'])
);

create or replace function public.audit_fleet_compliance_document()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_event text;
  v_details jsonb;
begin
  if v_actor is null or not private.has_fleet_role(new.fleet_id,array['owner','fleet_manager','safety_manager']) then
    raise exception 'Only authorized fleet compliance reviewers may change document records';
  end if;
  if tg_op='INSERT' then
    v_event := 'uploaded';
    v_details := jsonb_build_object('document_type',new.document_type,'entity_type',new.entity_type,'verification_status',new.verification_status);
  else
    if old.fleet_id is distinct from new.fleet_id or old.file_path is distinct from new.file_path
       or old.entity_type is distinct from new.entity_type
       or old.vehicle_id is distinct from new.vehicle_id
       or old.driver_id is distinct from new.driver_id
       or old.trailer_id is distinct from new.trailer_id then
      raise exception 'Document ownership and storage path are immutable';
    end if;
    v_event := case
      when old.verification_status is distinct from new.verification_status and new.verification_status='verified' then 'verified'
      when old.verification_status is distinct from new.verification_status and new.verification_status='rejected' then 'rejected'
      when old.archived_at is null and new.archived_at is not null then 'archived'
      else 'metadata_updated'
    end;
    v_details := jsonb_build_object(
      'document_type',new.document_type,
      'verification_status',new.verification_status,
      'previous_verification_status',old.verification_status,
      'expires_at',new.expires_at
    );
  end if;
  insert into public.fleet_compliance_document_audit(fleet_id,document_id,event_type,actor_id,details)
  values(new.fleet_id,new.id,v_event,v_actor,v_details);
  return new;
end;
$$;
revoke all on function public.audit_fleet_compliance_document() from public,anon,authenticated;
drop trigger if exists fleet_compliance_document_audit_trigger on public.fleet_compliance_documents;
create trigger fleet_compliance_document_audit_trigger
after insert or update on public.fleet_compliance_documents
for each row execute function public.audit_fleet_compliance_document();

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('fleet-compliance-documents','fleet-compliance-documents',false,10485760,
  array['application/pdf','image/jpeg','image/png','image/webp'])
on conflict(id) do nothing;

drop policy if exists fleet_compliance_documents_upload on storage.objects;
create policy fleet_compliance_documents_upload on storage.objects
for insert to authenticated with check (
  bucket_id='fleet-compliance-documents'
  and array_length(storage.foldername(name),1)=4
  and (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and (storage.foldername(name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and private.has_fleet_role(((storage.foldername(name))[1])::uuid,array['owner','fleet_manager','safety_manager'])
);
drop policy if exists fleet_compliance_documents_read on storage.objects;
create policy fleet_compliance_documents_read on storage.objects
for select to authenticated using (
  bucket_id='fleet-compliance-documents'
  and exists (
    select 1 from public.fleet_compliance_documents d
    where d.file_path=name and d.archived_at is null
      and (
        private.has_fleet_role(d.fleet_id,array['owner','fleet_manager','safety_manager']) or
        (d.entity_type='driver' and exists (
          select 1 from public.drivers dr
          where dr.id=d.driver_id and dr.fleet_id=d.fleet_id and dr.user_id=(select auth.uid())
        ))
      )
  )
);
drop policy if exists fleet_compliance_documents_delete_unreferenced on storage.objects;
create policy fleet_compliance_documents_delete_unreferenced on storage.objects
for delete to authenticated using (
  bucket_id='fleet-compliance-documents'
  and private.has_fleet_role(((storage.foldername(name))[1])::uuid,array['owner','fleet_manager'])
  and not exists (select 1 from public.fleet_compliance_documents d where d.file_path=name)
);

commit;
