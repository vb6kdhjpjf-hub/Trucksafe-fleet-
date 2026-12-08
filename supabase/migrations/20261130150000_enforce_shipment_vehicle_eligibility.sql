-- Enforce shipment vehicle eligibility at the database boundary, including direct table writes.
-- Demo, maintenance, on-trip and otherwise unavailable vehicles must never be assigned to shipments.

CREATE OR REPLACE FUNCTION private.assert_shipment_vehicle_eligible(
  p_fleet_id uuid,
  p_vehicle_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_status text;
  v_is_demo boolean;
BEGIN
  SELECT v.status, v.is_demo
    INTO v_status, v_is_demo
  FROM public.vehicles v
  WHERE v.fleet_id = p_fleet_id
    AND v.id = p_vehicle_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Assigned vehicle does not belong to this fleet';
  END IF;

  IF v_is_demo IS TRUE THEN
    RAISE EXCEPTION 'Demo vehicles cannot be assigned to shipments';
  END IF;

  IF v_status NOT IN ('available', 'assigned') THEN
    RAISE EXCEPTION 'Assigned vehicle is not available for shipment operations';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION private.validate_shipment_vehicle_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.assigned_vehicle_id IS NOT NULL THEN
    PERFORM private.assert_shipment_vehicle_eligible(NEW.fleet_id, NEW.assigned_vehicle_id);
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.assert_shipment_vehicle_eligible(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.validate_shipment_vehicle_eligibility()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS validate_shipment_vehicle_eligibility ON public.shipments;
CREATE TRIGGER validate_shipment_vehicle_eligibility
BEFORE INSERT OR UPDATE OF fleet_id, assigned_vehicle_id
ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION private.validate_shipment_vehicle_eligibility();
