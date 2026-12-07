-- Persist one-time device-reported delivery GPS metadata without claiming verified presence.
-- Candidate/isolated rollout only. No freshness or accuracy thresholds are assumed here.
alter table public.delivery_proofs
 add column if not exists gps_fix_at timestamptz,
 add column if not exists gps_accuracy_m numeric(12,3),
 add column if not exists gps_received_at timestamptz,
 add column if not exists gps_evidence_status text not null default 'reported_unverified'
  check(gps_evidence_status='reported_unverified'),
 add column if not exists gps_evidence_reason text not null default 'legacy_record_unverified';

-- Existing proof rows are immutable. Their new reason is intentionally a
-- neutral legacy marker; do not backfill or rewrite issued delivery records.

comment on column public.delivery_proofs.gps_fix_at is 'Device-reported browser GPS fix time; untrusted input, not server receipt time.';
comment on column public.delivery_proofs.gps_accuracy_m is 'Device-reported horizontal accuracy radius in metres; untrusted input.';
comment on column public.delivery_proofs.gps_received_at is 'Server-generated receipt time for the submitted coordinate pair.';
comment on column public.delivery_proofs.gps_evidence_status is 'Always reported_unverified until an approved validation policy and independent evidence exist.';
comment on column public.delivery_proofs.gps_evidence_reason is 'Server-derived explanation for why the GPS evidence remains unverified.';

create or replace function public.complete_delivery_document(
 p_fleet_id uuid,p_shipment_id uuid,p_stop_id uuid,p_event_key uuid,
 p_recipient_name text,p_signature_object_path text,p_photo_object_paths text[],
 p_gps_latitude numeric,p_gps_longitude numeric,p_recipient_note text,
 p_exception_reason text,p_pallets_delivered numeric,p_pallets_received numeric,p_pallets_damaged numeric,
 p_gps_fix_timestamp_ms bigint,p_gps_accuracy_m numeric
)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid();
 v_is_manager boolean;
 v_can_override boolean;
 v_shipment public.shipments%rowtype;
 v_stop public.shipment_stops%rowtype;
 v_settings public.delivery_note_settings%rowtype;
 v_fleet_name text;
 v_prefix text;
 v_number bigint;
 v_note_number text;
 v_proof_id uuid;
 v_note_id uuid;
 v_now timestamptz:=now();
 v_object_prefix text;
 v_photo text;
 v_lines jsonb;
 v_snapshot jsonb;
 v_existing jsonb;
 v_existing_matches boolean;
 v_photos text[]:=coalesce(p_photo_object_paths,'{}'::text[]);
 v_photo_bytes bigint:=0;
 v_gps_fix_at timestamptz;
 v_gps_received_at timestamptz:=clock_timestamp();
 v_gps_accuracy numeric(12,3);
 v_gps_reason text;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if p_event_key is null or p_fleet_id is null or p_shipment_id is null or p_stop_id is null then
  raise exception 'Missing delivery document identifiers';
 end if;
  if (p_gps_latitude is null) <> (p_gps_longitude is null)
  or (p_gps_latitude is not null and (p_gps_latitude not between -90 and 90 or p_gps_longitude not between -180 and 180)) then
  raise exception 'GPS coordinates must be supplied as a valid pair';
 end if;
 if p_gps_latitude is null and (p_gps_fix_timestamp_ms is not null or p_gps_accuracy_m is not null) then
  raise exception 'GPS fix metadata cannot be supplied without coordinates';
 end if;
 if p_gps_fix_timestamp_ms is not null and
  (p_gps_fix_timestamp_ms<0 or p_gps_fix_timestamp_ms>253402300799999) then
  raise exception 'GPS fix timestamp is outside the supported timestamp range';
 end if;
 if p_gps_accuracy_m is not null and
  (p_gps_accuracy_m::text in ('NaN','Infinity','-Infinity') or p_gps_accuracy_m<=0 or p_gps_accuracy_m>999999999.999) then
  raise exception 'GPS horizontal accuracy must be a finite positive value';
 end if;
 if p_gps_fix_timestamp_ms is not null then
  v_gps_fix_at:=to_timestamp(p_gps_fix_timestamp_ms::double precision/1000.0);
 end if;
 if p_gps_accuracy_m is not null then
  v_gps_accuracy:=round(p_gps_accuracy_m,3);
 end if;
 if p_gps_latitude is null then
  v_gps_reason:='not_captured';
 elsif p_gps_fix_timestamp_ms is null or p_gps_accuracy_m is null then
  v_gps_reason:='missing_fix_metadata';
 else
  v_gps_reason:='not_independently_verified';
 end if;
 if p_gps_latitude is not null then
  -- Match NUMERIC(9,6) storage precision before snapshotting and comparing
  -- idempotent retries, even when a caller supplies higher precision.
  p_gps_latitude:=round(p_gps_latitude,6);
  p_gps_longitude:=round(p_gps_longitude,6);
 end if;
 v_is_manager:=private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]);
 v_can_override:=private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]);
 select s.* into v_shipment from public.shipments s
 where s.id=p_shipment_id and s.fleet_id=p_fleet_id for update;
 if not found or v_shipment.status='cancelled' then raise exception 'Shipment is unavailable'; end if;
 if not v_is_manager and not exists(
  select 1 from public.drivers d where d.id=v_shipment.assigned_driver_id and d.fleet_id=p_fleet_id and d.user_id=v_actor
 ) then raise exception 'Only the assigned driver or an authorized dispatcher may record delivery proof'; end if;
 select jsonb_build_object('note_id',n.id,'note_number',n.note_number,'proof_status',p.proof_status),
  p.performed_by=v_actor
  and p.recipient_name is not distinct from nullif(btrim(coalesce(p_recipient_name,'')),'')
  and p.signature_object_path is not distinct from p_signature_object_path
  and p.photo_object_paths is not distinct from v_photos
  and p.gps_latitude is not distinct from p_gps_latitude
  and p.gps_longitude is not distinct from p_gps_longitude
  and p.gps_fix_at is not distinct from v_gps_fix_at
  and p.gps_accuracy_m is not distinct from v_gps_accuracy
  and p.recipient_note is not distinct from nullif(btrim(coalesce(p_recipient_note,'')),'')
  and p.exception_reason is not distinct from nullif(btrim(coalesce(p_exception_reason,'')),'')
  and p.pallets_delivered=coalesce(p_pallets_delivered,0)
  and p.pallets_received=coalesce(p_pallets_received,0)
  and p.pallets_damaged=coalesce(p_pallets_damaged,0)
 into v_existing,v_existing_matches
 from public.delivery_notes n join public.delivery_proofs p on p.id=n.proof_id and p.fleet_id=n.fleet_id
 where n.shipment_id=p_shipment_id and p.event_key=p_event_key;
 if v_existing is not null then
  if not coalesce(v_existing_matches,false) then
   raise exception 'Idempotency key was already used with different delivery data';
  end if;
  return v_existing;
 end if;
 select st.* into v_stop from public.shipment_stops st
 where st.id=p_stop_id and st.shipment_id=p_shipment_id and st.fleet_id=p_fleet_id for update;
 if not found or v_stop.status not in ('completed','partially_completed') then
  raise exception 'The stop must be completed before issuing a delivery note';
 end if;
 if exists(select 1 from public.delivery_notes n where n.fleet_id=p_fleet_id and n.stop_id=p_stop_id)
  or exists(select 1 from public.delivery_proofs p where p.fleet_id=p_fleet_id and p.stop_id=p_stop_id) then
  raise exception 'A delivery document already exists for this stop';
 end if;

 if least(coalesce(p_pallets_delivered,0),coalesce(p_pallets_received,0),coalesce(p_pallets_damaged,0))<0
  or coalesce(p_pallets_damaged,0)>coalesce(p_pallets_received,0) then
  raise exception 'Invalid pallet exchange quantities';
 end if;
 v_object_prefix:=p_fleet_id::text||'/'||p_shipment_id::text||'/'||p_stop_id::text||'/';
 if p_signature_object_path is not null then
  if p_recipient_name is null or length(btrim(p_recipient_name)) not between 1 and 160
   or left(p_signature_object_path,length(v_object_prefix))<>v_object_prefix
   or p_signature_object_path like '%..%' or not exists(
    select 1 from storage.objects o where o.bucket_id='delivery-proof-private' and o.name=p_signature_object_path
   ) then raise exception 'A valid uploaded signature and recipient name are required'; end if;
  if nullif(btrim(coalesce(p_exception_reason,'')),'') is not null then
   raise exception 'Do not combine a signature with a missing-signature exception';
  end if;
 else
  if not v_can_override or length(btrim(coalesce(p_exception_reason,'')))<5 then
   raise exception 'A recipient signature is required unless an authorized manager records a documented exception';
  end if;
 end if;
 if cardinality(v_photos)>8 then raise exception 'No more than eight delivery photos may be attached'; end if;
 foreach v_photo in array v_photos loop
  if v_photo is null or left(v_photo,length(v_object_prefix))<>v_object_prefix or v_photo like '%..%'
   or not exists(select 1 from storage.objects o where o.bucket_id='delivery-proof-private' and o.name=v_photo) then
   raise exception 'A delivery photo is missing or outside this shipment stop';
  end if;
 end loop;

 -- Enforce the client-side per-file and aggregate limits at the trusted DB boundary too.
 if p_signature_object_path is not null and not exists(
  select 1 from storage.objects o
  where o.bucket_id='delivery-proof-private' and o.name=p_signature_object_path
   and o.metadata->>'mimetype'='image/png'
   and (o.metadata->>'size')::bigint between 1 and 10485760
 ) then
  raise exception 'Signature file must be a PNG no larger than 10 MiB';
 end if;
 if exists(
  select 1 from unnest(v_photos) as p(path)
  left join storage.objects o on o.bucket_id='delivery-proof-private' and o.name=p.path
  where o.id is null
   or coalesce(o.metadata->>'mimetype','') not in ('image/png','image/jpeg','image/webp')
   or coalesce((o.metadata->>'size')::bigint,0) not between 1 and 10485760
 ) then
  raise exception 'Each delivery photo must be PNG, JPEG or WEBP and no larger than 10 MiB';
 end if;
 select coalesce(sum((o.metadata->>'size')::bigint),0) into v_photo_bytes
 from storage.objects o
 where o.bucket_id='delivery-proof-private' and o.name=any(v_photos);
 if v_photo_bytes>41943040 then
  raise exception 'Combined delivery photos cannot exceed 40 MiB';
 end if;

 insert into public.delivery_note_settings(fleet_id,issuer_name,number_prefix)
 select p_fleet_id,f.name,'DL' from public.fleets f where f.id=p_fleet_id
 on conflict(fleet_id) do nothing;
 select ds.* into v_settings from public.delivery_note_settings ds where ds.fleet_id=p_fleet_id for update;
 if not found then raise exception 'Delivery note issuer settings are unavailable'; end if;
 update public.delivery_note_settings set next_number=next_number+1,updated_at=v_now
 where fleet_id=p_fleet_id returning next_number-1 into v_number;
 v_note_number:=v_settings.number_prefix||'-'||lpad(v_number::text,7,'0');

 insert into public.delivery_proofs(
  fleet_id,shipment_id,stop_id,event_key,proof_status,recipient_name,signature_object_path,
  photo_object_paths,gps_latitude,gps_longitude,gps_fix_at,gps_accuracy_m,
  gps_received_at,gps_evidence_status,gps_evidence_reason,recipient_note,exception_reason,
  pallets_delivered,pallets_received,pallets_damaged,performed_by
 ) values(
  p_fleet_id,p_shipment_id,p_stop_id,p_event_key,
  case when p_signature_object_path is null then 'authorized_exception' else 'signed' end,
  nullif(btrim(coalesce(p_recipient_name,'')),''),p_signature_object_path,v_photos,
  p_gps_latitude,p_gps_longitude,v_gps_fix_at,v_gps_accuracy,
  case when p_gps_latitude is null then null else v_gps_received_at end,
  'reported_unverified',v_gps_reason,nullif(btrim(coalesce(p_recipient_note,'')),''),
  nullif(btrim(coalesce(p_exception_reason,'')),''),coalesce(p_pallets_delivered,0),
  coalesce(p_pallets_received,0),coalesce(p_pallets_damaged,0),v_actor
 ) returning id into v_proof_id;

 select coalesce(jsonb_agg(jsonb_build_object(
  'line_number',l.line_no,'item_code',l.item_code,'description',l.description,'unit',l.unit,
  'planned_quantity',sl.planned_quantity,'delivered_quantity',sl.delivered_quantity,
  'damaged_quantity',sl.damaged_quantity,'rejected_quantity',sl.rejected_quantity,
  'returned_quantity',sl.returned_quantity
 ) order by l.line_no),'[]'::jsonb) into v_lines
 from public.shipment_stop_lines sl join public.shipment_lines l
  on l.id=sl.shipment_line_id and l.fleet_id=sl.fleet_id and l.shipment_id=sl.shipment_id
 where sl.fleet_id=p_fleet_id and sl.shipment_id=p_shipment_id and sl.stop_id=p_stop_id;
 select f.name into v_fleet_name from public.fleets f where f.id=p_fleet_id;
 v_snapshot:=jsonb_build_object(
  'document_type','delivery_note','note_number',v_note_number,'issued_at',v_now,
  'issuer',jsonb_build_object('name',v_settings.issuer_name,'business_id',v_settings.issuer_business_id,
   'address',v_settings.issuer_address,'phone',v_settings.issuer_phone,'email',v_settings.issuer_email),
  'fleet_name',v_fleet_name,
  'customer',jsonb_build_object('name',v_shipment.customer_name,'reference',v_shipment.customer_reference,
   'delivery_reference',v_shipment.delivery_reference),
  'shipment',jsonb_build_object('id',p_shipment_id,'scheduled_at',v_shipment.scheduled_at),
  'stop',jsonb_build_object('id',p_stop_id,'sequence_no',v_stop.sequence_no,'type',v_stop.stop_type,'address',v_stop.address,
   'completed_at',v_stop.completed_at,'status',v_stop.status,'exception_reason',v_stop.exception_reason),
  'cargo_lines',v_lines,
  'pallet_exchange',jsonb_build_object('delivered',coalesce(p_pallets_delivered,0),
   'received',coalesce(p_pallets_received,0),'damaged',coalesce(p_pallets_damaged,0),
   'outstanding',coalesce(p_pallets_delivered,0)-coalesce(p_pallets_received,0),'unit','pallet'),
  'proof',jsonb_build_object('status',case when p_signature_object_path is null then 'authorized_exception' else 'signed' end,
   'recipient_name',nullif(btrim(coalesce(p_recipient_name,'')),''),'signature_object_path',p_signature_object_path,
   'photo_object_paths',to_jsonb(v_photos),'gps_latitude',p_gps_latitude,'gps_longitude',p_gps_longitude,
   'gps_fix_at',v_gps_fix_at,'gps_accuracy_m',v_gps_accuracy,
   'gps_received_at',case when p_gps_latitude is null then null else v_gps_received_at end,
   'gps_evidence_status','reported_unverified','gps_evidence_reason',v_gps_reason,
   'recipient_note',nullif(btrim(coalesce(p_recipient_note,'')),''),
   'exception_reason',nullif(btrim(coalesce(p_exception_reason,'')),'')),
  'legal_notice','Delivery note; not a tax invoice.'
 );
 insert into public.delivery_notes(fleet_id,shipment_id,stop_id,proof_id,note_number,document_snapshot,issued_at,issued_by)
 values(p_fleet_id,p_shipment_id,p_stop_id,v_proof_id,v_note_number,v_snapshot,v_now,v_actor)
 returning id into v_note_id;
 return jsonb_build_object('note_id',v_note_id,'note_number',v_note_number,
  'proof_status',case when p_signature_object_path is null then 'authorized_exception' else 'signed' end);
end;
$function$;

revoke all on function public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric) from public,anon;
grant execute on function public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric) to authenticated;

-- Preserve compatibility for older clients while routing all writes through the new evidence-aware implementation.
create or replace function public.complete_delivery_document(
 p_fleet_id uuid,p_shipment_id uuid,p_stop_id uuid,p_event_key uuid,
 p_recipient_name text,p_signature_object_path text,p_photo_object_paths text[],
 p_gps_latitude numeric,p_gps_longitude numeric,p_recipient_note text,
 p_exception_reason text,p_pallets_delivered numeric,p_pallets_received numeric,p_pallets_damaged numeric
)
returns jsonb language plpgsql security definer set search_path=''
as $function$
begin
 return public.complete_delivery_document(
  p_fleet_id,p_shipment_id,p_stop_id,p_event_key,p_recipient_name,p_signature_object_path,
  p_photo_object_paths,p_gps_latitude,p_gps_longitude,p_recipient_note,p_exception_reason,
  p_pallets_delivered,p_pallets_received,p_pallets_damaged,null,null
 );
end;
$function$;
revoke all on function public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric) from public,anon;
grant execute on function public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric) to authenticated;
