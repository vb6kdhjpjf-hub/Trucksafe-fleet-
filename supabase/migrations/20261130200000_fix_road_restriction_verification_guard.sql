-- Restore safe road-restriction review semantics after the public guard replacement.
-- New records are always unverified; only review decisions require owner/manager authority.
-- The server, not the client, stamps the source check and reviewer metadata.

CREATE OR REPLACE FUNCTION public.guard_road_restriction_verification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, private, auth
AS $function$
DECLARE
  review_changed boolean;
  source_details_changed boolean;
  note_value text;
  has_point boolean;
  has_segment boolean;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.verification_status IS DISTINCT FROM 'unverified' THEN
      RAISE EXCEPTION 'New road restrictions must start unverified';
    END IF;
    RETURN NEW;
  END IF;

  review_changed :=
    ROW(NEW.verification_status, NEW.verified_at, NEW.verified_by,
        NEW.source_last_checked_at, NEW.verification_note, NEW.verification_notes)
    IS DISTINCT FROM
    ROW(OLD.verification_status, OLD.verified_at, OLD.verified_by,
        OLD.source_last_checked_at, OLD.verification_note, OLD.verification_notes);

  source_details_changed :=
    ROW(NEW.road_name, NEW.restriction_type, NEW.direction, NEW.country_code,
        NEW.max_height_m, NEW.max_weight_t, NEW.max_width_m, NEW.max_length_m,
        NEW.valid_from, NEW.valid_until, NEW.active_from, NEW.active_until,
        NEW.latitude, NEW.longitude, NEW.start_latitude, NEW.start_longitude,
        NEW.end_latitude, NEW.end_longitude, NEW.location_accuracy_m, NEW.radius_m, NEW.is_active,
        NEW.source_type, NEW.source_name, NEW.source_url, NEW.source_reference,
        NEW.source_updated_at, NEW.expires_at,
        NEW.measured_clearance_m, NEW.measurement_date, NEW.measurement_accuracy_cm,
        NEW.measurement_method, NEW.measurement_location_note, NEW.measurement_document_url,
        NEW.structure_id, NEW.road_segment_id, NEW.lane_id, NEW.passage_length_m,
        NEW.surveyor, NEW.posted_clearance_status, NEW.posted_clearance_m, NEW.measurement_coverage)
    IS DISTINCT FROM
    ROW(OLD.road_name, OLD.restriction_type, OLD.direction, OLD.country_code,
        OLD.max_height_m, OLD.max_weight_t, OLD.max_width_m, OLD.max_length_m,
        OLD.valid_from, OLD.valid_until, OLD.active_from, OLD.active_until,
        OLD.latitude, OLD.longitude, OLD.start_latitude, OLD.start_longitude,
        OLD.end_latitude, OLD.end_longitude, OLD.location_accuracy_m, OLD.radius_m, OLD.is_active,
        OLD.source_type, OLD.source_name, OLD.source_url, OLD.source_reference,
        OLD.source_updated_at, OLD.expires_at,
        OLD.measured_clearance_m, OLD.measurement_date, OLD.measurement_accuracy_cm,
        OLD.measurement_method, OLD.measurement_location_note, OLD.measurement_document_url,
        OLD.structure_id, OLD.road_segment_id, OLD.lane_id, OLD.passage_length_m,
        OLD.surveyor, OLD.posted_clearance_status, OLD.posted_clearance_m, OLD.measurement_coverage);

  IF (review_changed OR (OLD.verification_status = 'verified' AND source_details_changed))
     AND NOT private.has_fleet_role(OLD.fleet_id, ARRAY['owner','fleet_manager']::text[]) THEN
    RAISE EXCEPTION 'Only fleet owners and fleet managers may review or edit verified road restrictions';
  END IF;

  -- Any material change to the restriction or its evidence invalidates a prior approval.
  IF OLD.verification_status = 'verified'
     AND NEW.verification_status = 'verified'
     AND source_details_changed THEN
    NEW.verification_status := 'unverified';
    NEW.verified_at := NULL;
    NEW.verified_by := NULL;
    NEW.source_last_checked_at := NULL;
    NEW.verification_note := NULL;
    NEW.verification_notes := NULL;
  END IF;

  note_value := COALESCE(NULLIF(BTRIM(NEW.verification_note), ''),
                         NULLIF(BTRIM(NEW.verification_notes), ''));

  IF NEW.verification_status IN ('verified','rejected') AND LENGTH(COALESCE(note_value,'')) < 12 THEN
    RAISE EXCEPTION 'A verification decision requires a review note of at least 12 characters';
  END IF;

  IF NEW.verification_status = 'verified' THEN
    -- The trigger records the actual check time; callers cannot omit or forge it.
    NEW.verified_by := auth.uid();
    NEW.verified_at := now();
    NEW.source_last_checked_at := now();

    IF COALESCE(BTRIM(NEW.source_name),'') = ''
       OR NEW.source_url IS NULL OR NEW.source_url !~* '^https://'
       OR NEW.source_type NOT IN ('official_authority','municipal_authority','road_operator') THEN
      RAISE EXCEPTION 'Verified restrictions require an official source name and HTTPS reference';
    END IF;

    has_point := NEW.latitude IS NOT NULL AND NEW.longitude IS NOT NULL;
    has_segment := NEW.start_latitude IS NOT NULL AND NEW.start_longitude IS NOT NULL
      AND NEW.end_latitude IS NOT NULL AND NEW.end_longitude IS NOT NULL;

    IF NOT has_point AND NOT has_segment THEN
      RAISE EXCEPTION 'A verified restriction requires a point or complete road segment';
    END IF;
    IF has_point AND (NEW.latitude < 29 OR NEW.latitude > 34 OR NEW.longitude < 34 OR NEW.longitude > 36) THEN
      RAISE EXCEPTION 'Point coordinates must be within the supported Israel bounds';
    END IF;
    IF has_segment AND (
      NEW.start_latitude < 29 OR NEW.start_latitude > 34
      OR NEW.end_latitude < 29 OR NEW.end_latitude > 34
      OR NEW.start_longitude < 34 OR NEW.start_longitude > 36
      OR NEW.end_longitude < 34 OR NEW.end_longitude > 36
    ) THEN
      RAISE EXCEPTION 'Road segment coordinates must be within the supported Israel bounds';
    END IF;
    IF NEW.expires_at IS NOT NULL AND NEW.expires_at <= now() THEN
      RAISE EXCEPTION 'An expired restriction cannot be verified';
    END IF;
    IF NEW.restriction_type = 'height' AND COALESCE(NEW.max_height_m,0) <= 0 THEN
      RAISE EXCEPTION 'A positive height limit is required';
    ELSIF NEW.restriction_type = 'weight' AND COALESCE(NEW.max_weight_t,0) <= 0 THEN
      RAISE EXCEPTION 'A positive weight limit is required';
    ELSIF NEW.restriction_type = 'width' AND COALESCE(NEW.max_width_m,0) <= 0 THEN
      RAISE EXCEPTION 'A positive width limit is required';
    ELSIF NEW.restriction_type = 'length' AND COALESCE(NEW.max_length_m,0) <= 0 THEN
      RAISE EXCEPTION 'A positive length limit is required';
    ELSIF NEW.restriction_type = 'time_window'
      AND (NEW.valid_from IS NULL OR NEW.valid_until IS NULL) THEN
      RAISE EXCEPTION 'A complete time window is required';
    END IF;

    NEW.verification_note := note_value;
    NEW.verification_notes := note_value;
  ELSIF NEW.verification_status = 'rejected' THEN
    NEW.verification_note := note_value;
    NEW.verification_notes := note_value;
    NEW.verified_at := NULL;
    NEW.verified_by := NULL;
    NEW.source_last_checked_at := now();
  END IF;

  RETURN NEW;
END;
$function$;

COMMENT ON FUNCTION public.guard_road_restriction_verification() IS
  'Allows unverified fleet-scoped submissions, restricts review decisions to owners/managers, stamps verification server-side, and invalidates approval after material edits.';
