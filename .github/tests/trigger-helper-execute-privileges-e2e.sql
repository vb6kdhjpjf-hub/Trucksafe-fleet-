BEGIN;

DO $test$
DECLARE
  v_name text;
  v_proc regprocedure;
  v_expected_triggers integer;
  v_actual_triggers integer;
BEGIN
  FOR v_name, v_expected_triggers IN
    SELECT * FROM (VALUES
      ('private.guard_special_equipment_evidence_fields()', 1),
      ('private.invalidate_special_equipment_evidence()', 1),
      ('private.prevent_delivery_record_mutation()', 3),
      ('private.enforce_incident_resolution()', 1)
    ) AS expected(function_name, trigger_count)
  LOOP
    v_proc := to_regprocedure(v_name);
    IF v_proc IS NULL THEN
      RAISE EXCEPTION 'Expected trigger helper % to exist', v_name;
    END IF;

    IF has_function_privilege('anon', v_proc, 'EXECUTE') THEN
      RAISE EXCEPTION 'anon must not execute trigger helper % directly', v_name;
    END IF;
    IF has_function_privilege('authenticated', v_proc, 'EXECUTE') THEN
      RAISE EXCEPTION 'authenticated must not execute trigger helper % directly', v_name;
    END IF;

    SELECT count(*) INTO v_actual_triggers
    FROM pg_trigger
    WHERE tgfoid = v_proc AND NOT tgisinternal;

    IF v_actual_triggers <> v_expected_triggers THEN
      RAISE EXCEPTION 'Expected % trigger(s) on %, found %',
        v_expected_triggers, v_name, v_actual_triggers;
    END IF;
  END LOOP;
END
$test$;

ROLLBACK;
