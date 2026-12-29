#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS auth;
DO $$ BEGIN CREATE ROLE anon; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE ROLE authenticated; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE
AS $$ SELECT 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid $$;

CREATE TABLE public.delivery_proofs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fleet_id uuid NOT NULL,
  shipment_id uuid NOT NULL,
  event_key uuid NOT NULL,
  stop_id uuid NOT NULL,
  performed_by uuid NOT NULL,
  UNIQUE (shipment_id,event_key)
);
CREATE TABLE public.delivery_notes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fleet_id uuid NOT NULL,
  shipment_id uuid NOT NULL,
  proof_id uuid NOT NULL REFERENCES public.delivery_proofs(id),
  note_number text NOT NULL
);

CREATE OR REPLACE FUNCTION public.complete_delivery_document(
 p_fleet_id uuid,p_shipment_id uuid,p_stop_id uuid,p_event_key uuid,
 p_recipient_name text,p_signature_object_path text,p_photo_object_paths text[],
 p_gps_latitude numeric,p_gps_longitude numeric,p_recipient_note text,
 p_exception_reason text,p_pallets_delivered numeric,p_pallets_received numeric,p_pallets_damaged numeric,
 p_gps_fix_timestamp_ms bigint,p_gps_accuracy_m numeric
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
 v_actor uuid:=auth.uid();
 v_existing jsonb;
 v_existing_matches boolean;
 v_proof_id uuid;
BEGIN
 SELECT jsonb_build_object('note_id',n.id,'note_number',n.note_number),p.performed_by=v_actor
 INTO v_existing,v_existing_matches
 FROM public.delivery_notes n
 JOIN public.delivery_proofs p ON p.id=n.proof_id AND p.fleet_id=n.fleet_id
 WHERE n.shipment_id=p_shipment_id AND p.event_key=p_event_key;
 IF v_existing IS NOT NULL THEN
   IF NOT coalesce(v_existing_matches,false) THEN
     RAISE EXCEPTION 'Idempotency key was already used with different delivery data';
   END IF;
   RETURN v_existing;
 END IF;
 INSERT INTO public.delivery_proofs(fleet_id,shipment_id,event_key,stop_id,performed_by)
 VALUES(p_fleet_id,p_shipment_id,p_event_key,p_stop_id,v_actor)
 RETURNING id INTO v_proof_id;
 INSERT INTO public.delivery_notes(fleet_id,shipment_id,proof_id,note_number)
 VALUES(p_fleet_id,p_shipment_id,v_proof_id,'TEST-1');
 RETURN jsonb_build_object('created',true);
END;
$function$;
SQL

psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261228110337_bind_delivery_proof_replay_to_stop.sql

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
DECLARE
 v_result jsonb;
 v_error text;
BEGIN
 INSERT INTO public.delivery_proofs(id,fleet_id,shipment_id,event_key,stop_id,performed_by)
 VALUES('11111111-1111-1111-1111-111111111111',
        '22222222-2222-2222-2222-222222222222',
        '33333333-3333-3333-3333-333333333333',
        '44444444-4444-4444-4444-444444444444',
        '55555555-5555-5555-5555-555555555555',
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
 INSERT INTO public.delivery_notes(fleet_id,shipment_id,proof_id,note_number)
 VALUES('22222222-2222-2222-2222-222222222222',
        '33333333-3333-3333-3333-333333333333',
        '11111111-1111-1111-1111-111111111111','TEST-ORIGINAL');

 v_result:=public.complete_delivery_document(
  '22222222-2222-2222-2222-222222222222',
  '33333333-3333-3333-3333-333333333333',
  '55555555-5555-5555-5555-555555555555',
  '44444444-4444-4444-4444-444444444444',
  NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL
 );
 IF v_result->>'note_number' IS DISTINCT FROM 'TEST-ORIGINAL' THEN
   RAISE EXCEPTION 'Same-stop retry did not replay the original delivery note';
 END IF;

 BEGIN
  PERFORM public.complete_delivery_document(
   '22222222-2222-2222-2222-222222222222',
   '33333333-3333-3333-3333-333333333333',
   '66666666-6666-6666-6666-666666666666',
   '44444444-4444-4444-4444-444444444444',
   NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL
  );
  RAISE EXCEPTION 'Cross-stop replay unexpectedly succeeded';
 EXCEPTION WHEN raise_exception THEN
   GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
   IF v_error IS DISTINCT FROM 'Idempotency key was already used with different delivery data' THEN
     RAISE;
   END IF;
 END;
END;
$test$;

SELECT (count(*)=1) FROM public.delivery_proofs;
SQL
psql -X -v ON_ERROR_STOP=1 -Atc "SELECT count(*)=1 FROM public.delivery_proofs" | grep -qx t
echo "Delivery-proof same-stop replay and cross-stop rejection fixture passed."
