-- Bind delivery-proof idempotent replay to the original shipment stop.
-- delivery_proofs_event_key is unique per (shipment_id,event_key), so the same
-- key reused on a different stop must be rejected, never replay another stop's note.

DO $migration$
DECLARE
  v_definition text;
  v_old_match text := 'p.performed_by=v_actor';
  v_new_match text := 'p.stop_id=p_stop_id and p.performed_by=v_actor';
BEGIN
  SELECT pg_get_functiondef(
    'public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_match IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_match,''))<>length(v_old_match) THEN
    RAISE EXCEPTION 'Expected single delivery-proof idempotency actor predicate was not found; refusing to patch an unexpected function definition';
  END IF;

  v_definition := replace(v_definition,v_old_match,v_new_match);
  EXECUTE v_definition;
END;
$migration$;
