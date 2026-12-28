-- Serialize customer-site creation against customer archival.
-- Site creation takes FOR SHARE; archival takes FOR UPDATE before checking sites.
-- This closes the check-then-insert race without serializing concurrent site creates.

CREATE OR REPLACE FUNCTION public.create_customer_site(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_site_name text,
  p_address text,
  p_city text DEFAULT NULL::text,
  p_postal_code text DEFAULT NULL::text,
  p_contact_name text DEFAULT NULL::text,
  p_contact_phone text DEFAULT NULL::text,
  p_delivery_instructions text DEFAULT NULL::text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_site_id uuid;
  v_locked_customer_id uuid;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(
    p_fleet_id,
    ARRAY['owner','fleet_manager','dispatcher']::text[]
  ) THEN
    RAISE EXCEPTION 'Not authorized to create customer sites in this fleet';
  END IF;
  IF p_site_name IS NULL OR length(btrim(p_site_name)) NOT BETWEEN 1 AND 160
     OR p_address IS NULL OR length(btrim(p_address)) NOT BETWEEN 1 AND 300 THEN
    RAISE EXCEPTION 'A valid site name and delivery address are required';
  END IF;

  -- FOR SHARE conflicts with archive_customer's FOR UPDATE. Keep the parent
  -- lock until the site insert commits, so archival cannot pass its site check
  -- while a site creation that already checked "active" is still in flight.
  SELECT c.id
    INTO v_locked_customer_id
  FROM public.customers c
  WHERE c.id = p_customer_id
    AND c.fleet_id = p_fleet_id
    AND c.status = 'active'
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer is not active in this fleet';
  END IF;

  INSERT INTO public.customer_sites(
    fleet_id, customer_id, site_name, address, city, postal_code,
    contact_name, contact_phone, delivery_instructions, created_by
  )
  VALUES (
    p_fleet_id, p_customer_id, btrim(p_site_name), btrim(p_address),
    nullif(btrim(coalesce(p_city,'')), ''),
    nullif(btrim(coalesce(p_postal_code,'')), ''),
    nullif(btrim(coalesce(p_contact_name,'')), ''),
    nullif(btrim(coalesce(p_contact_phone,'')), ''),
    nullif(btrim(coalesce(p_delivery_instructions,'')), ''),
    v_actor
  )
  RETURNING id INTO v_site_id;

  INSERT INTO public.customer_audit_events(
    fleet_id, customer_id, event_type, actor_id, details
  )
  VALUES (
    p_fleet_id, p_customer_id, 'site_created', v_actor,
    jsonb_build_object('site_id', v_site_id)
  );

  RETURN v_site_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.archive_customer(
  p_fleet_id uuid,
  p_customer_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_locked_customer_id uuid;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(
    p_fleet_id,
    ARRAY['owner','fleet_manager']::text[]
  ) THEN
    RAISE EXCEPTION 'Only an owner or fleet manager may archive customers';
  END IF;

  -- Lock the customer BEFORE checking for active sites. This is the same
  -- serialization row used by create_customer_site(FOR SHARE).
  SELECT c.id
    INTO v_locked_customer_id
  FROM public.customers c
  WHERE c.fleet_id = p_fleet_id
    AND c.id = p_customer_id
    AND c.status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active customer was not found in this fleet';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.customer_sites s
    WHERE s.fleet_id = p_fleet_id
      AND s.customer_id = p_customer_id
      AND s.is_active
  ) THEN
    RAISE EXCEPTION 'Archive active customer sites before archiving this customer';
  END IF;

  UPDATE public.customers
  SET status = 'archived', updated_at = now()
  WHERE fleet_id = p_fleet_id
    AND id = p_customer_id
    AND status = 'active';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active customer was not found in this fleet';
  END IF;

  INSERT INTO public.customer_audit_events(
    fleet_id, customer_id, event_type, actor_id, details
  )
  VALUES (
    p_fleet_id, p_customer_id, 'customer_archived', v_actor,
    jsonb_build_object('status', 'archived')
  );
END;
$function$;
