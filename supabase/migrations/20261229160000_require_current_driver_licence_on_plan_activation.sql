-- Daily-plan activation is an operational reservation and must revalidate
-- driver licence expiry, not merely active status. Trip start remains a second gate.

DO $migration$
DECLARE
  v_definition text;
  v_old_guard text := $old$  if not found or v_driver.status <> 'active' then
    raise exception 'Assigned driver is no longer active';
  end if;$old$;
  v_new_guard text := $new$  if not found or v_driver.status <> 'active' then
    raise exception 'Assigned driver is no longer active';
  end if;
  if v_driver.license_expires_at is null
     or v_driver.license_expires_at < (now() at time zone 'Asia/Jerusalem')::date then
    raise exception 'Assigned driver licence is expired or missing';
  end if;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.activate_daily_work_plan(uuid,uuid)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_guard IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_guard,''))<>length(v_old_guard)
     OR position('license_expires_at' IN lower(v_definition))>0 THEN
    RAISE EXCEPTION 'Expected single daily-plan driver status guard was not found, or licence check already exists; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_guard,v_new_guard);
  EXECUTE v_definition;
END;
$migration$;
