-- Ensure customer-link shipment updates follow the same parent-first lock order
-- as trip completion, vehicle reassignment, and shipment stop-result writes.
-- The shipment UPDATE trigger also locks the assigned vehicle; acquiring the
-- shipment row first here could deadlock against finish_trip (vehicle -> shipment).

CREATE OR REPLACE FUNCTION public.link_shipment_customer(
  p_fleet_id uuid,
  p_shipment_id uuid,
  p_customer_id uuid,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_previous_customer_id uuid;
  v_candidate_driver_id uuid;
  v_candidate_vehicle_id uuid;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(
    p_fleet_id, ARRAY['owner','fleet_manager','dispatcher']::text[]
  ) THEN
    RAISE EXCEPTION 'Not authorized to link a customer to shipments in this fleet';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 8 AND 500 THEN
    RAISE EXCEPTION 'A reason between 8 and 500 characters is required';
  END IF;

  -- Preserve the customer-before-shipment ordering used by customer creation.
  PERFORM 1
  FROM public.customers c
  WHERE c.id=p_customer_id AND c.fleet_id=p_fleet_id AND c.status='active'
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer is not active in this fleet';
  END IF;

  -- Read assignment without locking the shipment, then lock parents first.
  SELECT s.assigned_driver_id,s.assigned_vehicle_id
    INTO v_candidate_driver_id,v_candidate_vehicle_id
  FROM public.shipments s
  WHERE s.id=p_shipment_id AND s.fleet_id=p_fleet_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Shipment was not found in this fleet';
  END IF;

  IF v_candidate_driver_id IS NOT NULL THEN
    PERFORM 1
    FROM public.drivers d
    WHERE d.id=v_candidate_driver_id AND d.fleet_id=p_fleet_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Shipment driver was not found in this fleet';
    END IF;
  END IF;

  IF v_candidate_vehicle_id IS NOT NULL THEN
    PERFORM 1
    FROM public.vehicles v
    WHERE v.id=v_candidate_vehicle_id AND v.fleet_id=p_fleet_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Shipment vehicle was not found in this fleet';
    END IF;
  END IF;

  -- Only now lock the shipment and verify that the snapshot is still current.
  PERFORM 1
  FROM public.shipments s
  WHERE s.id=p_shipment_id AND s.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Shipment was not found in this fleet';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    WHERE s.id=p_shipment_id AND s.fleet_id=p_fleet_id
      AND (s.assigned_driver_id IS DISTINCT FROM v_candidate_driver_id
        OR s.assigned_vehicle_id IS DISTINCT FROM v_candidate_vehicle_id)
  ) THEN
    RAISE EXCEPTION 'Shipment assignment changed concurrently; reload and retry'
      USING ERRCODE='40001';
  END IF;

  SELECT s.customer_id INTO v_previous_customer_id
  FROM public.shipments s
  WHERE s.id=p_shipment_id AND s.fleet_id=p_fleet_id;

  IF v_previous_customer_id IS NOT DISTINCT FROM p_customer_id THEN
    RAISE EXCEPTION 'Shipment is already linked to this customer';
  END IF;

  UPDATE public.shipments
  SET customer_id=p_customer_id,updated_at=now()
  WHERE id=p_shipment_id AND fleet_id=p_fleet_id;

  INSERT INTO public.customer_audit_events(
    fleet_id,customer_id,shipment_id,event_type,actor_id,reason,details
  ) VALUES (
    p_fleet_id,p_customer_id,p_shipment_id,'shipment_customer_linked',v_actor,p_reason,
    jsonb_build_object('previous_customer_id',v_previous_customer_id,'customer_id',p_customer_id)
  );

  RETURN p_shipment_id;
END;
$function$;
