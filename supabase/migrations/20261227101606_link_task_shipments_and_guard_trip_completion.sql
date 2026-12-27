-- Explicitly bind customer shipments to operational tasks and make delivery completion
-- a database-enforced precondition of trip completion. This migration is additive.
begin;

alter table public.shipments
  add column if not exists task_id uuid;

do $constraints$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.shipments'::regclass
      and conname='shipments_task_same_fleet_fkey'
  ) then
    alter table public.shipments
      add constraint shipments_task_same_fleet_fkey
      foreign key (fleet_id,task_id)
      references public.tasks(fleet_id,id)
      on delete restrict;
  end if;
end
$constraints$;

create index if not exists shipments_fleet_task_idx
  on public.shipments(fleet_id,task_id)
  where task_id is not null;

-- Add an overload so task association and shipment creation share one transaction.
-- The original idempotent RPC remains unchanged for standalone shipments and older clients.
create or replace function public.create_shipment_for_customer(
  p_fleet_id uuid,
  p_customer_id uuid,
  p_customer_reference text,
  p_delivery_reference text,
  p_scheduled_at timestamptz,
  p_assigned_driver_id uuid,
  p_assigned_vehicle_id uuid,
  p_notes text,
  p_lines jsonb,
  p_stops jsonb,
  p_idempotency_key uuid,
  p_task_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_task public.tasks%rowtype;
  v_shipment_id uuid;
  v_expected_stop_type text;
  v_stop jsonb;
  v_linked_id uuid;
begin
  if v_actor is null then
    raise exception 'Authentication required';
  end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may create or link task shipments';
  end if;

  if p_task_id is null then
    return public.create_shipment_for_customer(
      p_fleet_id,p_customer_id,p_customer_reference,p_delivery_reference,p_scheduled_at,
      p_assigned_driver_id,p_assigned_vehicle_id,p_notes,p_lines,p_stops,p_idempotency_key
    );
  end if;

  select t.* into v_task
  from public.tasks t
  where t.id=p_task_id and t.fleet_id=p_fleet_id
  for update;
  if not found then
    raise exception 'המשימה שנבחרה אינה קיימת בצי';
  end if;
  if v_task.assigned_driver_id is null or v_task.assigned_vehicle_id is null
     or p_assigned_driver_id is distinct from v_task.assigned_driver_id
     or p_assigned_vehicle_id is distinct from v_task.assigned_vehicle_id then
    raise exception 'משלוח מקושר חייב להשתמש בנהג וברכב ששויכו למשימה';
  end if;
  if v_task.task_type not in ('cargo_delivery','multi_stop_delivery') then
    raise exception 'סוג המשימה שנבחר אינו תומך בקישור משלוח';
  end if;

  v_expected_stop_type := 'delivery';
  if p_stops is null or pg_catalog.jsonb_typeof(p_stops)<>'array'
     or pg_catalog.jsonb_array_length(p_stops)<1 then
    raise exception 'נדרשת לפחות תחנה אחת למשלוח המקושר';
  end if;
  for v_stop in select value from pg_catalog.jsonb_array_elements(p_stops) loop
    if coalesce(nullif(v_stop->>'stop_type',''),'delivery') is distinct from v_expected_stop_type then
      raise exception 'סוג התחנה אינו תואם לסוג המשימה';
    end if;
  end loop;

  v_shipment_id := public.create_shipment_for_customer(
    p_fleet_id,p_customer_id,p_customer_reference,p_delivery_reference,p_scheduled_at,
    p_assigned_driver_id,p_assigned_vehicle_id,p_notes,p_lines,p_stops,p_idempotency_key
  );

  -- Allow a retry after task start/completion only if this exact idempotent
  -- request already created the same task-linked shipment.
  if v_task.status<>'assigned' and not exists (
    select 1 from public.shipments s
    where s.fleet_id=p_fleet_id and s.id=v_shipment_id and s.task_id=p_task_id
  ) then
    raise exception 'לא ניתן ליצור משלוח חדש למשימה שכבר התחילה או הסתיימה';
  end if;

  update public.shipments s
  set task_id=p_task_id,updated_at=pg_catalog.now()
  where s.fleet_id=p_fleet_id and s.id=v_shipment_id
    and (s.task_id is null or s.task_id=p_task_id)
    and s.assigned_driver_id=v_task.assigned_driver_id
    and s.assigned_vehicle_id=v_task.assigned_vehicle_id
  returning s.id into v_linked_id;

  if v_linked_id is null then
    raise exception 'המשלוח כבר מקושר למשימה אחרת או שהשיבוץ שלו אינו תואם';
  end if;

  return v_shipment_id;
end;
$function$;

revoke all on function public.create_shipment_for_customer(
  uuid,uuid,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid,uuid
) from public,anon;
grant execute on function public.create_shipment_for_customer(
  uuid,uuid,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid,uuid
) to authenticated;

-- Preserve the current trip lifecycle lock order and authorization checks, while
-- requiring explicit shipment proof for cargo-delivery task categories.
-- Preserve the existing pre-trip validation and require delivery documents before departure.
CREATE OR REPLACE FUNCTION public.start_trip_with_inspection(p_fleet_id uuid, p_task_id uuid, p_driver_id uuid, p_vehicle_id uuid, p_origin_address text, p_destination_address text, p_checklist jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_trip_id uuid;
  v_user_id uuid := auth.uid();
  v_task public.tasks%rowtype;
  v_vehicle public.vehicles%rowtype;
  v_driver public.drivers%rowtype;
  v_expected_keys text[] := ARRAY[
    'צמיגים ולחץ אוויר תקינים',
    'בלמים ובלם חניה תקינים',
    'אורות, איתותים וצופר תקינים',
    'מראות, שמשות ומגבים תקינים',
    'אין נזילות או נזק גלוי',
    'המטען מאובטח והמשקל מתאים',
    'מסמכי רכב ורישיון נהיגה בתוקף'
  ];
  v_checklist jsonb;
  v_defect_details text;
  v_failed_items text;
  v_today date := (pg_catalog.now() at time zone 'Asia/Jerusalem')::date;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'יש להתחבר כדי לפתוח נסיעה';
  END IF;
  IF NOT private.is_fleet_member(p_fleet_id) THEN
    RAISE EXCEPTION 'רק חבר צי פעיל יכול לפתוח נסיעה';
  END IF;

  -- Validate the JSON container before calling object-only JSON functions.
  IF p_checklist IS NULL OR jsonb_typeof(p_checklist) <> 'object' THEN
    RAISE EXCEPTION 'יש לבחור תקין או נמצאה תקלה בכל שבעת סעיפי הבדיקה';
  END IF;

  IF (SELECT count(*) FROM jsonb_object_keys(p_checklist)) NOT IN (7, 8)
     OR EXISTS (
       SELECT 1 FROM jsonb_object_keys(p_checklist) AS supplied(key)
       WHERE supplied.key <> ALL(v_expected_keys)
         AND supplied.key <> '_defect_details'
     )
     OR EXISTS (
       SELECT 1 FROM unnest(v_expected_keys) AS k
       WHERE NOT (p_checklist ? k)
          OR jsonb_typeof(p_checklist -> k) <> 'boolean'
     ) THEN
    RAISE EXCEPTION 'יש לבחור תקין או נמצאה תקלה בכל שבעת סעיפי הבדיקה';
  END IF;

  v_checklist := p_checklist - '_defect_details';
  v_defect_details := NULLIF(btrim(p_checklist ->> '_defect_details'), '');

  IF p_checklist ? '_defect_details'
     AND (jsonb_typeof(p_checklist -> '_defect_details') <> 'string'
          OR length(COALESCE(p_checklist ->> '_defect_details', '')) > 1000) THEN
    RAISE EXCEPTION 'תיאור התקלה אינו תקין';
  END IF;

  v_failed_items := NULLIF(array_to_string(ARRAY(
    SELECT k FROM unnest(v_expected_keys) AS k
    WHERE p_checklist ->> k = 'false'
  ), ', '), '');

  IF p_checklist ? '_defect_details' AND v_defect_details IS NULL THEN
    RAISE EXCEPTION 'תיאור התקלה אינו יכול להיות ריק';
  END IF;

  IF v_failed_items IS NOT NULL AND v_defect_details IS NULL THEN
    RAISE EXCEPTION 'יש לפרט את הליקוי לפני שמירת הבדיקה';
  END IF;

  IF v_failed_items IS NULL AND v_defect_details IS NOT NULL THEN
    RAISE EXCEPTION 'נוסף תיאור תקלה אך כל הסעיפים סומנו תקינים';
  END IF;

  SELECT * INTO v_task
  FROM public.tasks
  WHERE id = p_task_id AND fleet_id = p_fleet_id
    AND assigned_driver_id = p_driver_id AND assigned_vehicle_id = p_vehicle_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'המשימה, הנהג או הרכב אינם משויכים כראוי';
  END IF;
  IF v_task.status NOT IN ('pending', 'assigned') THEN
    RAISE EXCEPTION 'המשימה אינה זמינה לפתיחת נסיעה';
  END IF;

  -- A delivery trip must have its explicit shipment documents linked before
  -- departure. This prevents starting a trip that can never be safely closed.
  IF v_task.task_type IN ('cargo_delivery','multi_stop_delivery') THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipments s
      WHERE s.fleet_id=p_fleet_id AND s.task_id=p_task_id
    ) THEN
      RAISE EXCEPTION 'יש ליצור ולקשר משלוח למשימת ההובלה לפני פתיחת הנסיעה';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.shipments s
      WHERE s.fleet_id=p_fleet_id AND s.task_id=p_task_id
        AND (s.customer_id IS NULL
          OR s.assigned_driver_id IS DISTINCT FROM p_driver_id
          OR s.assigned_vehicle_id IS DISTINCT FROM p_vehicle_id
          OR NOT EXISTS (
            SELECT 1 FROM public.shipment_stops st
            WHERE st.fleet_id=s.fleet_id AND st.shipment_id=s.id
              AND st.stop_type='delivery'
          ))
    ) THEN
      RAISE EXCEPTION 'המשלוחים המקושרים חייבים לכלול לקוח, נהג, רכב ותחנת מסירה תואמים';
    END IF;
    IF v_task.task_type='multi_stop_delivery' AND (
      SELECT count(DISTINCT s.customer_id)
      FROM public.shipments s
      WHERE s.fleet_id=p_fleet_id AND s.task_id=p_task_id AND s.customer_id IS NOT NULL
    )<2 THEN
      RAISE EXCEPTION 'חלוקה למספר לקוחות מחייבת משלוחים לשני לקוחות שונים לפחות לפני היציאה';
    END IF;
  END IF;

  SELECT * INTO v_driver FROM public.drivers
  WHERE id = p_driver_id AND fleet_id = p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_driver.status <> 'active' THEN
    RAISE EXCEPTION 'הנהג אינו פעיל או שאינו שייך לצי';
  END IF;

  -- Do not rely only on the driver's self-attested checklist. The fleet
  -- must have a recorded licence expiry date and it must still be valid.
  IF v_driver.license_expires_at IS NULL THEN
    RAISE EXCEPTION 'חסר תאריך תוקף לרישיון הנהיגה. יש להשלים את פרטי הנהג לפני פתיחת נסיעה';
  END IF;
  IF v_driver.license_expires_at::date < v_today THEN
    RAISE EXCEPTION 'רישיון הנהיגה של הנהג פג תוקף. יש לעדכן את המסמכים לפני פתיחת נסיעה';
  END IF;

  IF NOT private.has_fleet_role(p_fleet_id, ARRAY['owner','fleet_manager','dispatcher'])
     AND v_driver.user_id IS DISTINCT FROM v_user_id THEN
    RAISE EXCEPTION 'רק מנהל הצי או הנהג המשויך למשימה יכולים לפתוח נסיעה';
  END IF;

  SELECT * INTO v_vehicle FROM public.vehicles
  WHERE id = p_vehicle_id AND fleet_id = p_fleet_id
  FOR UPDATE;
  IF NOT FOUND OR v_vehicle.status NOT IN ('available', 'assigned') THEN
    RAISE EXCEPTION 'הרכב אינו זמין לנסיעה או שאינו שייך לצי';
  END IF;

  -- Missing compliance dates are unknown, not proof of validity. Require all
  -- three legal vehicle-document dates before allowing a trip.
  IF v_vehicle.test_due_at IS NULL
     OR v_vehicle.insurance_due_at IS NULL
     OR v_vehicle.registration_due_at IS NULL THEN
    RAISE EXCEPTION 'חסרים תאריכי תוקף למסמכי הרכב. יש להשלים טסט, ביטוח ורישיון רכב לפני פתיחת נסיעה';
  END IF;
  IF v_vehicle.test_due_at::date < v_today
     OR v_vehicle.insurance_due_at::date < v_today
     OR v_vehicle.registration_due_at::date < v_today THEN
    RAISE EXCEPTION 'אחד ממסמכי הרכב פג תוקף. יש לעדכן את הטסט, הביטוח או רישיון הרכב לפני פתיחת נסיעה';
  END IF;

  -- Require an explicitly reviewed registration document, not just an unexpired date.
  IF v_vehicle.registration_verification_status IS DISTINCT FROM 'verified'
     OR v_vehicle.registration_document_path IS NULL
     OR v_vehicle.registration_document_path NOT LIKE p_fleet_id::text || '/' || p_vehicle_id::text || '/%'
     OR v_vehicle.registration_document_uploaded_at IS NULL
     OR v_vehicle.registration_verified_at IS NULL
     OR v_vehicle.registration_verified_by IS NULL
     OR NULLIF(btrim(v_vehicle.registration_verification_note), '') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects o
       WHERE o.bucket_id = 'vehicle-registrations'
         AND o.name = v_vehicle.registration_document_path
         AND COALESCE(o.is_delete_marker, false) = false
         AND o.archived_at IS NULL
     ) THEN
    RAISE EXCEPTION 'רישיון הרכב טרם אומת או שמסמך הרישוי אינו זמין. יש להשלים בדיקה לפני פתיחת נסיעה';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.incidents i
    WHERE i.fleet_id = p_fleet_id
      AND i.vehicle_id = p_vehicle_id
      AND i.incident_type = 'ליקוי בבדיקת בטיחות לפני נסיעה'
      AND i.status IN ('open', 'investigating')
  ) THEN
    RAISE EXCEPTION 'קיימת תקלה בטיחותית פתוחה לרכב. מנהל הבטיחות חייב לאשר את הטיפול לפני בדיקה ונסיעה חדשה';
  END IF;

  IF EXISTS (SELECT 1 FROM public.trips WHERE task_id = p_task_id AND status IN ('planned', 'active')) THEN
    RAISE EXCEPTION 'כבר קיימת נסיעה פעילה או מתוכננת למשימה';
  END IF;
  IF EXISTS (SELECT 1 FROM public.trips WHERE vehicle_id = p_vehicle_id AND status = 'active') THEN
    RAISE EXCEPTION 'כבר קיימת נסיעה פעילה לרכב זה';
  END IF;

  -- A failed inspection is saved for the audit trail, but no trip is created.
  IF v_failed_items IS NOT NULL THEN
    INSERT INTO public.inspections (
      fleet_id, trip_id, vehicle_id, driver_id, inspection_type,
      checklist, defects, passed, inspected_at
    ) VALUES (
      p_fleet_id, NULL, p_vehicle_id, p_driver_id, 'pre_trip',
      v_checklist, v_failed_items || '. פירוט הנהג: ' || v_defect_details,
      false, now()
    );

    INSERT INTO public.incidents (
      fleet_id, driver_id, vehicle_id, severity, incident_type,
      description, status, reported_at, created_by
    ) VALUES (
      p_fleet_id, p_driver_id, p_vehicle_id, 'high',
      'ליקוי בבדיקת בטיחות לפני נסיעה',
      'סעיפים שנכשלו: ' || v_failed_items || '. פירוט הנהג: ' || v_defect_details,
      'open', now(), v_user_id
    );
    RETURN NULL;
  END IF;

  UPDATE public.vehicles SET status = 'on_trip'
  WHERE id = p_vehicle_id AND fleet_id = p_fleet_id;

  INSERT INTO public.trips (
    fleet_id, task_id, driver_id, vehicle_id, status,
    origin_address, destination_address, started_at
  ) VALUES (
    p_fleet_id, p_task_id, p_driver_id, p_vehicle_id, 'active',
    p_origin_address, p_destination_address, now()
  ) RETURNING id INTO v_trip_id;

  INSERT INTO public.inspections (
    fleet_id, trip_id, vehicle_id, driver_id, inspection_type,
    checklist, defects, passed, inspected_at
  ) VALUES (
    p_fleet_id, v_trip_id, p_vehicle_id, p_driver_id, 'pre_trip',
    v_checklist, NULL, true, now()
  );

  UPDATE public.tasks SET status = 'in_progress'
  WHERE id = p_task_id AND fleet_id = p_fleet_id;

  RETURN v_trip_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.finish_trip(p_fleet_id uuid, p_trip_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_trip public.trips%rowtype;
  v_driver public.drivers%rowtype;
  v_candidate_driver_id uuid;
  v_candidate_task_id uuid;
  v_candidate_vehicle_id uuid;
  v_candidate_plan_id uuid;
  v_task_type text;
  v_stop_count bigint;
  v_customer_count bigint;
begin
  if auth.uid() is null then raise exception 'יש להתחבר כדי לסיים נסיעה'; end if;
  if not private.is_fleet_member(p_fleet_id) then
    raise exception 'רק חבר צי פעיל יכול לסיים נסיעה';
  end if;

  select driver_id,task_id,vehicle_id,daily_work_plan_id
    into v_candidate_driver_id,v_candidate_task_id,v_candidate_vehicle_id,v_candidate_plan_id
  from public.trips where id=p_trip_id and fleet_id=p_fleet_id;
  if not found then raise exception 'הנסיעה לא נמצאה בצי'; end if;

  if v_candidate_task_id is not null then
    perform 1 from public.tasks
    where id=v_candidate_task_id and fleet_id=p_fleet_id for update;
    if not found then raise exception 'המשימה של הנסיעה לא נמצאה בצי'; end if;
  end if;

  select d.* into v_driver from public.drivers d
  where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'הנהג של הנסיעה לא נמצא בצי'; end if;

  if v_candidate_plan_id is not null then
    perform 1 from public.daily_work_plans
    where id=v_candidate_plan_id and fleet_id=p_fleet_id for update;
    if not found then raise exception 'תוכנית החלוקה של הנסיעה לא נמצאה בצי'; end if;
  end if;

  perform 1 from public.vehicles
  where id=v_candidate_vehicle_id and fleet_id=p_fleet_id for update;
  if not found then raise exception 'הרכב של הנסיעה לא נמצא בצי'; end if;

  -- Freeze linked shipment and stop evidence in the same lock order used by
  -- shipment reassignment and delivery-proof RPCs before validating completion.
  if v_candidate_task_id is not null then
    perform 1 from public.shipments s
    where s.fleet_id=p_fleet_id and s.task_id=v_candidate_task_id
    order by s.id
    for update;

    perform 1 from public.shipment_stops st
    join public.shipments s on s.fleet_id=st.fleet_id and s.id=st.shipment_id
    where s.fleet_id=p_fleet_id and s.task_id=v_candidate_task_id
    order by s.id,st.sequence_no
    for update of st;
  end if;

  select * into v_trip from public.trips
  where id=p_trip_id and fleet_id=p_fleet_id for update;
  if not found then raise exception 'הנסיעה לא נמצאה בצי'; end if;
  if v_trip.driver_id is distinct from v_candidate_driver_id
     or v_trip.task_id is distinct from v_candidate_task_id
     or v_trip.vehicle_id is distinct from v_candidate_vehicle_id
     or v_trip.daily_work_plan_id is distinct from v_candidate_plan_id then
    raise exception 'שיוך הנסיעה השתנה במקביל; יש לנסות שוב';
  end if;
  if v_trip.status<>'active' then raise exception 'הנסיעה אינה פעילה או שכבר הסתיימה'; end if;

  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher'])
     and v_driver.user_id is distinct from auth.uid() then
    raise exception 'רק מנהל הצי או הנהג המשויך לנסיעה יכולים לסיים אותה';
  end if;

  if v_trip.task_id is not null then
    select t.task_type into v_task_type
    from public.tasks t
    where t.id=v_trip.task_id and t.fleet_id=p_fleet_id;

    if v_task_type in ('cargo_delivery','multi_stop_delivery') then
      if not exists (
        select 1 from public.shipments s
        where s.fleet_id=p_fleet_id and s.task_id=v_trip.task_id
      ) then
        raise exception 'לא ניתן לסיים: יש לקשר לפחות משלוח אחד למשימה';
      end if;

      select count(*)
        into v_stop_count
      from public.shipments s
      join public.shipment_stops st
        on st.fleet_id=s.fleet_id and st.shipment_id=s.id
      where s.fleet_id=p_fleet_id and s.task_id=v_trip.task_id;

      if v_stop_count=0 then
        raise exception 'לא ניתן לסיים: למשלוחים המקושרים אין תחנות';
      end if;

      select count(distinct s.customer_id)
        into v_customer_count
      from public.shipments s
      where s.fleet_id=p_fleet_id and s.task_id=v_trip.task_id and s.customer_id is not null;
      if v_task_type='multi_stop_delivery' and v_customer_count<2 then
        raise exception 'לא ניתן לסיים: חלוקה למספר לקוחות מחייבת משלוחים לשני לקוחות שונים לפחות';
      end if;

      if exists (
        select 1
        from public.shipments s
        join public.shipment_stops st
          on st.fleet_id=s.fleet_id and st.shipment_id=s.id
        left join public.delivery_proofs dp
          on dp.fleet_id=st.fleet_id and dp.shipment_id=st.shipment_id and dp.stop_id=st.id
        left join public.delivery_notes dn
          on dn.fleet_id=st.fleet_id and dn.shipment_id=st.shipment_id
         and dn.stop_id=st.id and dn.proof_id=dp.id
        where s.fleet_id=p_fleet_id and s.task_id=v_trip.task_id
          and (
            st.stop_type is distinct from 'delivery'
            or st.status not in ('completed','partially_completed')
            or dp.id is null
            or dn.id is null
            or s.customer_id is null
            or s.status not in ('delivered','partially_delivered')
            or s.assigned_driver_id is distinct from v_trip.driver_id
            or s.assigned_vehicle_id is distinct from v_trip.vehicle_id
          )
      ) then
        raise exception 'לא ניתן לסיים: חסרים אישורי מסירה או תעודות משלוח או התאמת שיבוץ באחת התחנות';
      end if;
    elsif v_task_type in ('branch_transfer','maintenance','inspection','vehicle_transfer','other') then
      raise exception 'תהליך ההשלמה לסוג משימה זה עדיין אינו פעיל. הנסיעה נשארה פתוחה כדי למנוע סגירה ללא תיעוד.';
    elsif v_task_type is distinct from 'general_transport' then
      raise exception 'סוג המשימה אינו מוכר; לא ניתן לסיים נסיעה ללא תהליך מאומת';
    end if;
  end if;

  update public.trips set status='completed',ended_at=now(),updated_at=now()
  where id=p_trip_id and fleet_id=p_fleet_id;

  if not exists(
    select 1 from public.trips
    where fleet_id=p_fleet_id and vehicle_id=v_trip.vehicle_id
      and status='active' and id<>p_trip_id
  ) then
    update public.vehicles set status='available',updated_at=now()
    where id=v_trip.vehicle_id and fleet_id=p_fleet_id and status='on_trip';
  end if;

  if v_trip.daily_work_plan_id is not null then
    update public.daily_work_plans set status='completed',updated_at=now()
    where id=v_trip.daily_work_plan_id and fleet_id=p_fleet_id and status='active';
  end if;
  if v_trip.task_id is not null then
    update public.tasks set status='completed',updated_at=now()
    where id=v_trip.task_id and fleet_id=p_fleet_id;
  end if;
end;
$function$;

revoke all on function public.finish_trip(uuid,uuid) from public,anon;
grant execute on function public.finish_trip(uuid,uuid) to authenticated;

comment on column public.shipments.task_id is
  'Explicit task association; never inferred from driver, vehicle, date, or route.';

commit;
