-- Server-side, text-only CSV import staging. Raw CSV text is never persisted as a file.
-- This creates auditable import jobs and stages validated normalized rows only.
-- Business fleet tables are not modified by these RPCs.

ALTER TABLE public.enterprise_import_jobs
  DROP CONSTRAINT enterprise_import_jobs_source_type_check;
ALTER TABLE public.enterprise_import_jobs
  ADD CONSTRAINT enterprise_import_jobs_source_type_check
  CHECK (source_type = ANY (ARRAY['file_bundle'::text, 'adapter'::text, 'inline_csv'::text]));

CREATE OR REPLACE FUNCTION private.normalize_enterprise_import_identity(p_value text)
RETURNS text
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path TO ''
AS $function$
  SELECT regexp_replace(lower(normalize(btrim(p_value), NFKC)), '[^[:alnum:]]', '', 'g');
$function$;

CREATE OR REPLACE FUNCTION private.validate_enterprise_import_record(
  p_fleet_id uuid,
  p_dataset_key text,
  p_record jsonb
)
RETURNS TABLE(validation_state text, validation_codes text[])
LANGUAGE plpgsql
STABLE
SET search_path TO ''
AS $function$
DECLARE
  v_codes text[] := ARRAY[]::text[];
  v_allowed text[];
  v_key text;
  v_value text;
  v_status text;
  v_date date;
  v_num numeric;
  v_identity text;
  v_rejected boolean := false;
BEGIN
  IF p_fleet_id IS NULL OR p_dataset_key NOT IN ('drivers','vehicles')
     OR p_record IS NULL OR jsonb_typeof(p_record) <> 'object' THEN
    RETURN QUERY SELECT 'rejected'::text, ARRAY['invalid_record']::text[];
    RETURN;
  END IF;

  IF p_dataset_key IS NULL OR p_dataset_key NOT IN ('drivers','vehicles') THEN
    RETURN QUERY SELECT 'rejected'::text, ARRAY['unsupported_dataset']::text[];
    RETURN;
  END IF;

  v_allowed := CASE p_dataset_key
    WHEN 'drivers' THEN ARRAY['full_name','phone','license_number','license_class','license_expires_at','status']::text[]
    ELSE ARRAY['registration_number','make','model','year','vehicle_type','capacity_kg','status','odometer_km','next_service_at','test_due_at','insurance_due_at','registration_due_at','notes','height_cm','width_cm','length_cm','gross_weight_kg','empty_weight_kg','axle_count','trailer_count','weight_per_axle_kg']::text[]
  END;

  FOR v_key IN SELECT jsonb_object_keys(p_record) LOOP
    IF NOT (v_key = ANY(v_allowed)) THEN
      v_codes := array_append(v_codes, 'unsupported_field');
      v_rejected := true;
    END IF;
  END LOOP;

  IF p_dataset_key = 'drivers' THEN
    FOREACH v_key IN ARRAY ARRAY['full_name','phone','license_number','license_class','license_expires_at','status'] LOOP
      IF p_record ? v_key AND jsonb_typeof(p_record->v_key) NOT IN ('string','null') THEN
        v_codes := array_append(v_codes, v_key || '_type_invalid');
        v_rejected := true;
      END IF;
    END LOOP;

    v_value := nullif(btrim(p_record->>'full_name'), '');
    IF v_value IS NULL OR length(v_value) > 160 THEN
      v_codes := array_append(v_codes, 'full_name_invalid');
      v_rejected := true;
    END IF;

    FOREACH v_key IN ARRAY ARRAY['phone','license_number','license_class'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL AND length(v_value) > CASE v_key WHEN 'phone' THEN 40 WHEN 'license_number' THEN 40 ELSE 32 END THEN
        v_codes := array_append(v_codes, v_key || '_too_long');
        v_rejected := true;
      END IF;
    END LOOP;

    v_status := lower(coalesce(nullif(btrim(p_record->>'status'), ''), 'active'));
    IF v_status NOT IN ('active','off_duty','suspended') THEN
      v_codes := array_append(v_codes, 'driver_status_invalid');
      v_rejected := true;
    END IF;

    v_value := nullif(btrim(p_record->>'license_expires_at'), '');
    IF v_value IS NOT NULL THEN
      IF v_value !~ '^\d{4}-\d{2}-\d{2}$' THEN
        v_codes := array_append(v_codes, 'license_expiry_invalid');
        v_rejected := true;
      ELSE
        BEGIN
          v_date := v_value::date;
          IF to_char(v_date, 'YYYY-MM-DD') <> v_value THEN
            v_codes := array_append(v_codes, 'license_expiry_invalid');
            v_rejected := true;
          END IF;
        EXCEPTION WHEN OTHERS THEN
          v_codes := array_append(v_codes, 'license_expiry_invalid');
          v_rejected := true;
        END;
      END IF;
    END IF;

    IF nullif(btrim(p_record->>'license_number'), '') IS NULL
       OR nullif(btrim(p_record->>'license_class'), '') IS NULL
       OR v_value IS NULL OR (v_value ~ '^\d{4}-\d{2}-\d{2}$' AND v_date < current_date) THEN
      v_codes := array_append(v_codes, 'driver_license_review_required');
    END IF;

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'license_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.drivers d
      WHERE d.fleet_id = p_fleet_id
        AND d.license_number IS NOT NULL
        AND private.normalize_enterprise_import_identity(d.license_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  ELSE
    FOREACH v_key IN ARRAY ARRAY['registration_number','make','model','vehicle_type','status','next_service_at','test_due_at','insurance_due_at','registration_due_at','notes'] LOOP
      IF p_record ? v_key AND jsonb_typeof(p_record->v_key) NOT IN ('string','null') THEN
        v_codes := array_append(v_codes, v_key || '_type_invalid');
        v_rejected := true;
      END IF;
    END LOOP;
    FOREACH v_key IN ARRAY ARRAY['year','capacity_kg','odometer_km','height_cm','width_cm','length_cm','gross_weight_kg','empty_weight_kg','axle_count','trailer_count','weight_per_axle_kg'] LOOP
      IF p_record ? v_key AND jsonb_typeof(p_record->v_key) NOT IN ('number','string','null') THEN
        v_codes := array_append(v_codes, v_key || '_type_invalid');
        v_rejected := true;
      END IF;
    END LOOP;

    v_value := nullif(btrim(p_record->>'registration_number'), '');
    IF v_value IS NULL OR length(v_value) > 32 THEN
      v_codes := array_append(v_codes, 'registration_number_invalid');
      v_rejected := true;
    END IF;

    FOREACH v_key IN ARRAY ARRAY['make','model','vehicle_type'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL AND length(v_value) > CASE v_key WHEN 'vehicle_type' THEN 40 ELSE 100 END THEN
        v_codes := array_append(v_codes, v_key || '_too_long');
        v_rejected := true;
      END IF;
    END LOOP;

    v_status := lower(coalesce(nullif(btrim(p_record->>'status'), ''), 'available'));
    IF v_status NOT IN ('available','inactive','maintenance') THEN
      v_codes := array_append(v_codes, 'vehicle_status_invalid');
      v_rejected := true;
    END IF;

    FOREACH v_key IN ARRAY ARRAY['year','axle_count','trailer_count'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL THEN
        IF length(v_value) > 6 OR v_value !~ '^\d+
            v_codes := array_append(v_codes, v_key || '_out_of_range');
            v_rejected := true;
          END IF;
        END IF;
      END IF;
    END LOOP;

    FOREACH v_key IN ARRAY ARRAY['capacity_kg','odometer_km','height_cm','width_cm','length_cm','gross_weight_kg','empty_weight_kg','weight_per_axle_kg'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL THEN
        IF length(v_value) > 32 OR v_value !~ '^\d+(\.\d+)?
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          v_num := v_value::numeric;
          IF (v_key='capacity_kg' AND v_num NOT BETWEEN 0 AND 100000)
             OR (v_key='odometer_km' AND v_num NOT BETWEEN 0 AND 10000000)
             OR (v_key='height_cm' AND v_num NOT BETWEEN 100 AND 600)
             OR (v_key='width_cm' AND v_num NOT BETWEEN 100 AND 350)
             OR (v_key='length_cm' AND v_num NOT BETWEEN 200 AND 3000)
             OR (v_key='gross_weight_kg' AND v_num NOT BETWEEN 1000 AND 100000)
             OR (v_key='empty_weight_kg' AND v_num NOT BETWEEN 500 AND 100000)
             OR (v_key='weight_per_axle_kg' AND v_num NOT BETWEEN 500 AND 30000) THEN
            v_codes := array_append(v_codes, v_key || '_out_of_range');
            v_rejected := true;
          END IF;
        END IF;
      END IF;
    END LOOP;

    FOREACH v_key IN ARRAY ARRAY['next_service_at','test_due_at','insurance_due_at','registration_due_at'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL THEN
        IF v_value !~ '^\d{4}-\d{2}-\d{2}$' THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          BEGIN
            v_date := v_value::date;
            IF to_char(v_date, 'YYYY-MM-DD') <> v_value THEN
              v_codes := array_append(v_codes, v_key || '_invalid');
              v_rejected := true;
            END IF;
          EXCEPTION WHEN OTHERS THEN
            v_codes := array_append(v_codes, v_key || '_invalid');
            v_rejected := true;
          END;
        END IF;
      END IF;
    END LOOP;

    IF length(coalesce(p_record->>'notes','')) > 2000 THEN
      v_codes := array_append(v_codes, 'notes_too_long');
      v_rejected := true;
    END IF;

    IF p_record ? 'empty_weight_kg' AND p_record ? 'gross_weight_kg'
       AND nullif(p_record->>'empty_weight_kg','') IS NOT NULL
       AND nullif(p_record->>'gross_weight_kg','') IS NOT NULL
       AND p_record->>'empty_weight_kg' ~ '^\d+(\.\d+)?$'
       AND p_record->>'gross_weight_kg' ~ '^\d+(\.\d+)?$'
       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key IS NULL OR p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum IS NULL OR p_mapping_fingerprint IS NULL OR p_schema_fingerprint IS NULL
     OR p_source_checksum !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500
     OR pg_column_size(p_rows) > 8*1024*1024 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

     OR p_schema_fingerprint !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;
 THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;
 THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          v_num := v_value::numeric;
          IF trunc(v_num) <> v_num
             OR (v_key='year' AND v_num NOT BETWEEN 1950 AND 2100)
             OR (v_key='axle_count' AND v_num NOT BETWEEN 2 AND 12)
             OR (v_key='trailer_count' AND v_num NOT BETWEEN 0 AND 3) THEN
            v_codes := array_append(v_codes, v_key || '_out_of_range');
            v_rejected := true;
          END IF;
        END IF;
      END IF;
    END LOOP;

    FOREACH v_key IN ARRAY ARRAY['capacity_kg','odometer_km','height_cm','width_cm','length_cm','gross_weight_kg','empty_weight_kg','weight_per_axle_kg'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL THEN
        IF v_value !~ '^\d+(\.\d+)?$' THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          v_num := v_value::numeric;
          IF (v_key='capacity_kg' AND v_num NOT BETWEEN 0 AND 100000)
             OR (v_key='odometer_km' AND v_num NOT BETWEEN 0 AND 10000000)
             OR (v_key='height_cm' AND v_num NOT BETWEEN 100 AND 600)
             OR (v_key='width_cm' AND v_num NOT BETWEEN 100 AND 350)
             OR (v_key='length_cm' AND v_num NOT BETWEEN 200 AND 3000)
             OR (v_key='gross_weight_kg' AND v_num NOT BETWEEN 1000 AND 100000)
             OR (v_key='empty_weight_kg' AND v_num NOT BETWEEN 500 AND 100000)
             OR (v_key='weight_per_axle_kg' AND v_num NOT BETWEEN 500 AND 30000) THEN
            v_codes := array_append(v_codes, v_key || '_out_of_range');
            v_rejected := true;
          END IF;
        END IF;
      END IF;
    END LOOP;

    FOREACH v_key IN ARRAY ARRAY['next_service_at','test_due_at','insurance_due_at','registration_due_at'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL THEN
        IF v_value !~ '^\d{4}-\d{2}-\d{2}$' THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          BEGIN
            v_date := v_value::date;
            IF to_char(v_date, 'YYYY-MM-DD') <> v_value THEN
              v_codes := array_append(v_codes, v_key || '_invalid');
              v_rejected := true;
            END IF;
          EXCEPTION WHEN OTHERS THEN
            v_codes := array_append(v_codes, v_key || '_invalid');
            v_rejected := true;
          END;
        END IF;
      END IF;
    END LOOP;

    IF length(coalesce(p_record->>'notes','')) > 2000 THEN
      v_codes := array_append(v_codes, 'notes_too_long');
      v_rejected := true;
    END IF;

    IF p_record ? 'empty_weight_kg' AND p_record ? 'gross_weight_kg'
       AND nullif(p_record->>'empty_weight_kg','') IS NOT NULL
       AND nullif(p_record->>'gross_weight_kg','') IS NOT NULL
       AND p_record->>'empty_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key IS NULL OR p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum IS NULL OR p_mapping_fingerprint IS NULL OR p_schema_fingerprint IS NULL
     OR p_source_checksum !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500
     OR pg_column_size(p_rows) > 8*1024*1024 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

     OR p_schema_fingerprint !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;
 THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;
 THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          v_num := v_value::numeric;
          IF (v_key='capacity_kg' AND v_num NOT BETWEEN 0 AND 100000)
             OR (v_key='odometer_km' AND v_num NOT BETWEEN 0 AND 10000000)
             OR (v_key='height_cm' AND v_num NOT BETWEEN 100 AND 600)
             OR (v_key='width_cm' AND v_num NOT BETWEEN 100 AND 350)
             OR (v_key='length_cm' AND v_num NOT BETWEEN 200 AND 3000)
             OR (v_key='gross_weight_kg' AND v_num NOT BETWEEN 1000 AND 100000)
             OR (v_key='empty_weight_kg' AND v_num NOT BETWEEN 500 AND 100000)
             OR (v_key='weight_per_axle_kg' AND v_num NOT BETWEEN 500 AND 30000) THEN
            v_codes := array_append(v_codes, v_key || '_out_of_range');
            v_rejected := true;
          END IF;
        END IF;
      END IF;
    END LOOP;

    FOREACH v_key IN ARRAY ARRAY['next_service_at','test_due_at','insurance_due_at','registration_due_at'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL THEN
        IF v_value !~ '^\d{4}-\d{2}-\d{2}$' THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          BEGIN
            v_date := v_value::date;
            IF to_char(v_date, 'YYYY-MM-DD') <> v_value THEN
              v_codes := array_append(v_codes, v_key || '_invalid');
              v_rejected := true;
            END IF;
          EXCEPTION WHEN OTHERS THEN
            v_codes := array_append(v_codes, v_key || '_invalid');
            v_rejected := true;
          END;
        END IF;
      END IF;
    END LOOP;

    IF length(coalesce(p_record->>'notes','')) > 2000 THEN
      v_codes := array_append(v_codes, 'notes_too_long');
      v_rejected := true;
    END IF;

    IF p_record ? 'empty_weight_kg' AND p_record ? 'gross_weight_kg'
       AND nullif(p_record->>'empty_weight_kg','') IS NOT NULL
       AND nullif(p_record->>'gross_weight_kg','') IS NOT NULL
       AND p_record->>'empty_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key IS NULL OR p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum IS NULL OR p_mapping_fingerprint IS NULL OR p_schema_fingerprint IS NULL
     OR p_source_checksum !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500
     OR pg_column_size(p_rows) > 8*1024*1024 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

     OR p_schema_fingerprint !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;
 THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;
 THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          v_num := v_value::numeric;
          IF trunc(v_num) <> v_num
             OR (v_key='year' AND v_num NOT BETWEEN 1950 AND 2100)
             OR (v_key='axle_count' AND v_num NOT BETWEEN 2 AND 12)
             OR (v_key='trailer_count' AND v_num NOT BETWEEN 0 AND 3) THEN
            v_codes := array_append(v_codes, v_key || '_out_of_range');
            v_rejected := true;
          END IF;
        END IF;
      END IF;
    END LOOP;

    FOREACH v_key IN ARRAY ARRAY['capacity_kg','odometer_km','height_cm','width_cm','length_cm','gross_weight_kg','empty_weight_kg','weight_per_axle_kg'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL THEN
        IF v_value !~ '^\d+(\.\d+)?$' THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          v_num := v_value::numeric;
          IF (v_key='capacity_kg' AND v_num NOT BETWEEN 0 AND 100000)
             OR (v_key='odometer_km' AND v_num NOT BETWEEN 0 AND 10000000)
             OR (v_key='height_cm' AND v_num NOT BETWEEN 100 AND 600)
             OR (v_key='width_cm' AND v_num NOT BETWEEN 100 AND 350)
             OR (v_key='length_cm' AND v_num NOT BETWEEN 200 AND 3000)
             OR (v_key='gross_weight_kg' AND v_num NOT BETWEEN 1000 AND 100000)
             OR (v_key='empty_weight_kg' AND v_num NOT BETWEEN 500 AND 100000)
             OR (v_key='weight_per_axle_kg' AND v_num NOT BETWEEN 500 AND 30000) THEN
            v_codes := array_append(v_codes, v_key || '_out_of_range');
            v_rejected := true;
          END IF;
        END IF;
      END IF;
    END LOOP;

    FOREACH v_key IN ARRAY ARRAY['next_service_at','test_due_at','insurance_due_at','registration_due_at'] LOOP
      v_value := nullif(btrim(p_record->>v_key), '');
      IF v_value IS NOT NULL THEN
        IF v_value !~ '^\d{4}-\d{2}-\d{2}$' THEN
          v_codes := array_append(v_codes, v_key || '_invalid');
          v_rejected := true;
        ELSE
          BEGIN
            v_date := v_value::date;
            IF to_char(v_date, 'YYYY-MM-DD') <> v_value THEN
              v_codes := array_append(v_codes, v_key || '_invalid');
              v_rejected := true;
            END IF;
          EXCEPTION WHEN OTHERS THEN
            v_codes := array_append(v_codes, v_key || '_invalid');
            v_rejected := true;
          END;
        END IF;
      END IF;
    END LOOP;

    IF length(coalesce(p_record->>'notes','')) > 2000 THEN
      v_codes := array_append(v_codes, 'notes_too_long');
      v_rejected := true;
    END IF;

    IF p_record ? 'empty_weight_kg' AND p_record ? 'gross_weight_kg'
       AND nullif(p_record->>'empty_weight_kg','') IS NOT NULL
       AND nullif(p_record->>'gross_weight_kg','') IS NOT NULL
       AND p_record->>'empty_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key IS NULL OR p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum IS NULL OR p_mapping_fingerprint IS NULL OR p_schema_fingerprint IS NULL
     OR p_source_checksum !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500
     OR pg_column_size(p_rows) > 8*1024*1024 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

     OR p_schema_fingerprint !~ '^[a-f0-9]{64}
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;
 THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND p_record->>'gross_weight_kg' ~ '^\\d+(\\.\\d+)?
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;

       AND (p_record->>'empty_weight_kg')::numeric > (p_record->>'gross_weight_kg')::numeric THEN
      v_codes := array_append(v_codes, 'empty_weight_exceeds_gross');
      v_rejected := true;
    END IF;

    IF nullif(btrim(p_record->>'height_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'width_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'length_cm'),'') IS NULL
       OR nullif(btrim(p_record->>'gross_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'empty_weight_kg'),'') IS NULL
       OR nullif(btrim(p_record->>'axle_count'),'') IS NULL
       OR nullif(btrim(p_record->>'weight_per_axle_kg'),'') IS NULL THEN
      v_codes := array_append(v_codes, 'vehicle_safety_profile_incomplete');
    END IF;

    -- Inline CSV never attests or uploads registration evidence.
    v_codes := array_append(v_codes, 'vehicle_registration_document_review_required');

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(p_record->>'registration_number'), ''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.vehicles v
      WHERE v.fleet_id = p_fleet_id
        AND private.normalize_enterprise_import_identity(v.registration_number) = v_identity
    ) THEN
      v_codes := array_append(v_codes, 'duplicate_identity_in_fleet');
    END IF;
  END IF;

  SELECT coalesce(array_agg(DISTINCT code ORDER BY code), ARRAY[]::text[])
    INTO v_codes
  FROM unnest(v_codes) AS code;

  validation_state := CASE WHEN v_rejected THEN 'rejected'
                           WHEN cardinality(v_codes) > 0 THEN 'review_required'
                           ELSE 'accepted' END;
  validation_codes := v_codes;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_source_label text,
  p_source_checksum text,
  p_mapping_fingerprint text,
  p_schema_fingerprint text,
  p_dataset_key text,
  p_expected_rows integer,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job_id uuid;
  v_dataset_id uuid;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may create an import job';
  END IF;
  IF p_dataset_key NOT IN ('drivers','vehicles') THEN RAISE EXCEPTION 'Unsupported import dataset'; END IF;
  IF p_source_label IS NULL OR length(btrim(p_source_label)) NOT BETWEEN 1 AND 120
     OR p_source_label ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Invalid source label'; END IF;
  IF p_source_checksum !~ '^[a-f0-9]{64}$'
     OR p_mapping_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_schema_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid import fingerprint';
  END IF;
  IF p_expected_rows IS NULL OR p_expected_rows NOT BETWEEN 1 AND 5000 THEN
    RAISE EXCEPTION 'Import row count is outside the allowed range';
  END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Import request ID is required'; END IF;

  INSERT INTO public.enterprise_import_jobs(
    fleet_id,created_by,source_type,source_label,state,revision,manifest_version,
    mapping_fingerprint,schema_fingerprint,source_checksum
  )
  VALUES (
    p_fleet_id,v_actor,'inline_csv',btrim(p_source_label),'validating',1,1,
    p_mapping_fingerprint,p_schema_fingerprint,p_source_checksum
  )
  RETURNING id INTO v_job_id;

  INSERT INTO public.enterprise_import_datasets(
    fleet_id,job_id,dataset_key,state,mapping_version,discovered_count,checkpoint
  )
  VALUES (
    p_fleet_id,v_job_id,p_dataset_key,'validating',1,p_expected_rows,
    jsonb_build_object('expected_rows',p_expected_rows,'staged_rows',0,'request_id',p_request_id)
  )
  RETURNING id INTO v_dataset_id;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,v_job_id,v_actor,'user','job_created',1,
    jsonb_build_object('source_type','inline_csv','dataset_key',p_dataset_key,
      'expected_rows',p_expected_rows,'source_checksum',p_source_checksum),
    p_request_id::text
  );

  RETURN jsonb_build_object('job_id',v_job_id,'dataset_id',v_dataset_id,'revision',1,'state','validating');
END;
$function$;

CREATE OR REPLACE FUNCTION public.stage_enterprise_import_inline_csv_chunk(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint,
  p_chunk_id uuid,
  p_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_item jsonb;
  v_record jsonb;
  v_source_record_id text;
  v_hash text;
  v_state text;
  v_codes text[];
  v_identity_field text;
  v_identity text;
  v_existing_hash text;
  v_inserted integer := 0;
  v_revision bigint;
  v_chunk_hash text;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may stage import data';
  END IF;
  IF p_job_id IS NULL OR p_dataset_id IS NULL OR p_chunk_id IS NULL
     OR p_expected_revision IS NULL OR p_expected_revision < 1 THEN
    RAISE EXCEPTION 'Invalid import chunk identity';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array'
     OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Import chunks must contain between 1 and 500 rows';
  END IF;

  SELECT * INTO v_job
  FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor
     OR v_job.source_type <> 'inline_csv' OR v_job.state <> 'validating' THEN
    RAISE EXCEPTION 'Import job is unavailable for staging';
  END IF;

  SELECT * INTO v_dataset
  FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_dataset.state <> 'validating' THEN
    RAISE EXCEPTION 'Import dataset is unavailable for staging';
  END IF;

  v_chunk_hash := encode(extensions.digest(convert_to(p_rows::text,'UTF8'),'sha256'),'hex');
  IF v_dataset.checkpoint->>'last_chunk_id' = p_chunk_id::text THEN
    IF v_dataset.checkpoint->>'last_chunk_hash' IS DISTINCT FROM v_chunk_hash THEN
      RAISE EXCEPTION 'Import chunk ID was reused with a different payload';
    END IF;
    SELECT count(*),
      count(*) FILTER (WHERE s.validation_state='accepted'),
      count(*) FILTER (WHERE s.validation_state='rejected'),
      count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
      count(*) FILTER (WHERE s.validation_state='review_required')
    INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
    FROM public.enterprise_import_staging s
    WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;
    RETURN jsonb_build_object('revision',v_job.revision,'inserted_count',0,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,'idempotent_replay',true);
  END IF;

  IF v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision changed; reload the import draft';
  END IF;

  v_identity_field := CASE v_dataset.dataset_key WHEN 'drivers' THEN 'license_number' ELSE 'registration_number' END;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'source_record_id') <> 'string'
       OR jsonb_typeof(v_item->'normalized_record') <> 'object' THEN
      RAISE EXCEPTION 'Import row envelope is invalid';
    END IF;
    v_source_record_id := v_item->>'source_record_id';
    v_record := v_item->'normalized_record';
    IF v_source_record_id !~ '^[1-9][0-9]{0,9}$' THEN
      RAISE EXCEPTION 'Import source row identity is invalid';
    END IF;

    SELECT validation_state,validation_codes INTO v_state,v_codes
    FROM private.validate_enterprise_import_record(p_fleet_id,v_dataset.dataset_key,v_record);

    v_identity := private.normalize_enterprise_import_identity(nullif(btrim(v_record->>v_identity_field),''));
    IF v_identity IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id <> v_source_record_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity
    ) THEN
      v_codes := array_append(v_codes,'duplicate_identity_in_file');
      v_state := CASE WHEN v_state='rejected' THEN 'rejected' ELSE 'review_required' END;
      UPDATE public.enterprise_import_staging s
      SET validation_state=CASE WHEN s.validation_state='rejected' THEN 'rejected' ELSE 'review_required' END,
          validation_codes=(SELECT array_agg(DISTINCT code ORDER BY code)
                            FROM unnest(s.validation_codes || ARRAY['duplicate_identity_in_file']::text[]) AS code)
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND private.normalize_enterprise_import_identity(s.normalized_record->>v_identity_field)=v_identity;
    END IF;

    SELECT array_agg(DISTINCT code ORDER BY code) INTO v_codes FROM unnest(v_codes) AS code;
    v_hash := encode(extensions.digest(convert_to(v_record::text,'UTF8'),'sha256'),'hex');

    INSERT INTO public.enterprise_import_staging(
      fleet_id,job_id,dataset_id,source_record_id,source_record_hash,
      normalized_record,validation_state,validation_codes,chunk_id
    )
    VALUES (
      p_fleet_id,p_job_id,p_dataset_id,v_source_record_id,v_hash,
      v_record,v_state,coalesce(v_codes,ARRAY[]::text[]),p_chunk_id
    )
    ON CONFLICT (fleet_id,job_id,dataset_id,source_record_id) DO NOTHING;

    IF FOUND THEN
      v_inserted := v_inserted + 1;
    ELSE
      SELECT s.source_record_hash INTO v_existing_hash
      FROM public.enterprise_import_staging s
      WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id
        AND s.source_record_id=v_source_record_id;
      IF v_existing_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Import source row ID was reused with different content';
      END IF;
    END IF;
  END LOOP;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  UPDATE public.enterprise_import_datasets
  SET accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('last_chunk_id',p_chunk_id::text,
        'last_chunk_hash',v_chunk_hash,'staged_rows',v_staged_count),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details,request_id
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','chunk_staged',v_revision,
    jsonb_build_object('dataset_key',v_dataset.dataset_key,'chunk_id',p_chunk_id,
      'inserted_count',v_inserted,'staged_count',v_staged_count),
    p_chunk_id::text
  );

  RETURN jsonb_build_object('revision',v_revision,'inserted_count',v_inserted,
    'staged_count',v_staged_count,'accepted_count',v_accepted_count,
    'rejected_count',v_rejected_count,'duplicate_count',v_duplicate_count,
    'review_required_count',v_review_count,'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_enterprise_import_inline_csv_job(
  p_fleet_id uuid,
  p_job_id uuid,
  p_dataset_id uuid,
  p_expected_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_job public.enterprise_import_jobs%ROWTYPE;
  v_dataset public.enterprise_import_datasets%ROWTYPE;
  v_staged_count bigint;
  v_accepted_count bigint;
  v_rejected_count bigint;
  v_duplicate_count bigint;
  v_review_count bigint;
  v_state text;
  v_revision bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_fleet_id IS NULL OR NOT private.has_fleet_role(p_fleet_id, ARRAY['owner']::text[]) THEN
    RAISE EXCEPTION 'Only a fleet owner may finalize import staging';
  END IF;

  SELECT * INTO v_job FROM public.enterprise_import_jobs j
  WHERE j.id=p_job_id AND j.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND OR v_job.created_by IS DISTINCT FROM v_actor OR v_job.source_type <> 'inline_csv' THEN
    RAISE EXCEPTION 'Import job is unavailable';
  END IF;

  SELECT * INTO v_dataset FROM public.enterprise_import_datasets d
  WHERE d.id=p_dataset_id AND d.job_id=p_job_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import dataset is unavailable'; END IF;

  IF v_job.state IN ('ready','needs_review') AND v_dataset.state='staged'
     AND v_job.revision=p_expected_revision+1 THEN
    RETURN jsonb_build_object('job_id',p_job_id,'state',v_job.state,'revision',v_job.revision,
      'accepted_count',v_dataset.accepted_count,'rejected_count',v_dataset.rejected_count,
      'duplicate_count',v_dataset.duplicate_count,'review_required_count',v_dataset.review_required_count,
      'idempotent_replay',true);
  END IF;

  IF v_job.state <> 'validating' OR v_dataset.state <> 'validating'
     OR v_job.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Import job revision or state changed; reload the import draft';
  END IF;

  SELECT count(*),
    count(*) FILTER (WHERE s.validation_state='accepted'),
    count(*) FILTER (WHERE s.validation_state='rejected'),
    count(*) FILTER (WHERE s.validation_codes && ARRAY['duplicate_identity_in_file','duplicate_identity_in_fleet']::text[]),
    count(*) FILTER (WHERE s.validation_state='review_required')
  INTO v_staged_count,v_accepted_count,v_rejected_count,v_duplicate_count,v_review_count
  FROM public.enterprise_import_staging s
  WHERE s.fleet_id=p_fleet_id AND s.job_id=p_job_id AND s.dataset_id=p_dataset_id;

  IF v_staged_count <> v_dataset.discovered_count THEN
    RAISE EXCEPTION 'Import staging is incomplete';
  END IF;

  v_state := CASE WHEN v_rejected_count>0 OR v_duplicate_count>0 OR v_review_count>0
    THEN 'needs_review' ELSE 'ready' END;

  UPDATE public.enterprise_import_datasets
  SET state='staged',accepted_count=v_accepted_count,rejected_count=v_rejected_count,
      duplicate_count=v_duplicate_count,review_required_count=v_review_count,
      checkpoint=checkpoint || jsonb_build_object('staged_rows',v_staged_count,'finalized',true),
      updated_at=now()
  WHERE id=p_dataset_id AND fleet_id=p_fleet_id AND job_id=p_job_id;

  UPDATE public.enterprise_import_jobs
  SET state=v_state,revision=revision+1,updated_at=now()
  WHERE id=p_job_id AND fleet_id=p_fleet_id
  RETURNING revision INTO v_revision;

  INSERT INTO public.enterprise_import_audit_events(
    fleet_id,job_id,actor_id,actor_kind,event_type,revision,details
  )
  VALUES (
    p_fleet_id,p_job_id,v_actor,'user','staging_finalized',v_revision,
    jsonb_build_object('state',v_state,'staged_count',v_staged_count,
      'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
      'duplicate_count',v_duplicate_count,'review_required_count',v_review_count)
  );

  RETURN jsonb_build_object('job_id',p_job_id,'state',v_state,'revision',v_revision,
    'accepted_count',v_accepted_count,'rejected_count',v_rejected_count,
    'duplicate_count',v_duplicate_count,'review_required_count',v_review_count,
    'idempotent_replay',false);
END;
$function$;

REVOKE ALL ON FUNCTION private.normalize_enterprise_import_identity(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_enterprise_import_record(uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_enterprise_import_inline_csv_job(uuid,text,text,text,text,text,integer,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_enterprise_import_inline_csv_chunk(uuid,uuid,uuid,bigint,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_enterprise_import_inline_csv_job(uuid,uuid,uuid,bigint) TO authenticated;
