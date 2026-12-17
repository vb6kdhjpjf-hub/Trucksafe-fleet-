-- A daily work plan is the multi-customer distribution manifest; a trip is its
-- actual GPS-tracked execution. Legacy task trips remain unchanged.
begin;

alter table public.trips
  add column if not exists daily_work_plan_id uuid;

alter table public.trips
  add constraint trips_daily_work_plan_same_fleet_fkey
  foreign key (fleet_id,daily_work_plan_id)
  references public.daily_work_plans(fleet_id,id)
  on delete restrict;

alter table public.trips
  add constraint trips_task_or_daily_plan_not_both
  check (not (task_id is not null and daily_work_plan_id is not null));

create index if not exists trips_daily_work_plan_idx
  on public.trips(fleet_id,daily_work_plan_id)
  where daily_work_plan_id is not null;

create unique index if not exists trips_one_active_per_daily_work_plan
  on public.trips(daily_work_plan_id)
  where daily_work_plan_id is not null and status in ('planned','active');

-- Allow the assigned driver to perform only the existing safe vehicle
-- status transitions when the vehicle is assigned through an active daily run.
-- The ordinary manager and legacy assigned-driver paths remain unchanged.
create or replace function public.guard_driver_vehicle_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_is_daily_plan_driver boolean := false;
begin
  if private.has_fleet_role(old.fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    return new;
  end if;

  select exists (
    select 1
    from public.daily_work_plans p
    join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
    where p.fleet_id=old.fleet_id and p.vehicle_id=old.id
      and p.status='active' and d.user_id=(select auth.uid())
  ) into v_is_daily_plan_driver;

  if not (
    exists (
      select 1 from public.drivers d
      where d.id=old.assigned_driver_id
        and d.fleet_id=old.fleet_id
        and d.user_id=(select auth.uid())
    )
    or v_is_daily_plan_driver
  ) then
    raise exception 'אין הרשאה לעדכן רכב זה';
  end if;

  if (to_jsonb(new)-array['status','updated_at'])
       is distinct from
     (to_jsonb(old)-array['status','updated_at']) then
    raise exception 'נהג רשאי לעדכן רק את סטטוס הרכב';
  end if;

  if v_is_daily_plan_driver then
    if old.status in ('available','assigned') and new.status='on_trip' then
      return new;
    end if;
    if old.status='on_trip' and new.status='available'
       and not exists (
         select 1 from public.trips tr
         where tr.fleet_id=old.fleet_id and tr.vehicle_id=old.id and tr.status='active'
       ) then
      return new;
    end if;
    raise exception 'מעבר סטטוס הרכב אינו מורשה בזמן קו חלוקה פעיל';
  end if;

  if not (
    (old.status in ('available','assigned') and new.status='on_trip')
    or (old.status='on_trip' and new.status='available')
  ) then
    raise exception 'מעבר סטטוס הרכב אינו מורשה';
  end if;
  return new;
end;
$function$;

revoke all on function public.guard_driver_vehicle_update() from public,anon,authenticated;

-- The linked GPS trip is not a conflicting second trip; it is the execution
-- record for this exact daily work plan.
create or replace function private.reject_daily_plan_if_other_work_active()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.status is distinct from 'active' then return new; end if;

  perform 1 from public.vehicles v
  where v.fleet_id=new.fleet_id and v.id=new.vehicle_id
  for update;
  if not found then raise exception 'Daily work plan vehicle does not belong to this fleet'; end if;

  if exists (
    select 1 from public.shipments s
    where s.fleet_id=new.fleet_id
      and s.assigned_vehicle_id=new.vehicle_id
      and s.status in ('planned','assigned','in_transit','partially_delivered','delivery_exception')
      and (
        s.assigned_driver_id is distinct from new.driver_id
        or not exists (
          select 1
          from public.daily_work_stop_shipment_stops a
          join public.daily_work_stops dws
            on dws.id=a.daily_work_stop_id and dws.fleet_id=a.fleet_id
          where a.fleet_id=s.fleet_id and a.shipment_id=s.id
            and dws.plan_id=new.id
        )
        or exists (
          select 1
          from public.shipment_stops pending_stop
          where pending_stop.fleet_id=s.fleet_id
            and pending_stop.shipment_id=s.id
            and pending_stop.stop_type='delivery'
            and pending_stop.status='pending'
            and not exists (
              select 1
              from public.daily_work_stop_shipment_stops a
              join public.daily_work_stops dws
                on dws.id=a.daily_work_stop_id and dws.fleet_id=a.fleet_id
              where a.fleet_id=pending_stop.fleet_id
                and a.shipment_id=pending_stop.shipment_id
                and a.shipment_stop_id=pending_stop.id
                and dws.plan_id=new.id
            )
        )
      )
  ) then
    raise exception 'Cannot activate daily work plan while an open shipment is not attached to this run';
  end if;

  if exists (
    select 1 from public.tasks t
    where t.fleet_id=new.fleet_id and t.assigned_vehicle_id=new.vehicle_id
      and t.status in ('assigned','in_progress')
  ) then
    raise exception 'Cannot activate daily work plan while the vehicle has an assigned or in-progress task';
  end if;

  if exists (
    select 1 from public.trips tr
    where tr.fleet_id=new.fleet_id and tr.vehicle_id=new.vehicle_id
      and tr.status in ('planned','active')
      and tr.daily_work_plan_id is distinct from new.id
  ) then
    raise exception 'Cannot activate daily work plan while the vehicle has a conflicting planned or active trip';
  end if;

  if exists (
    select 1 from public.daily_work_plans p
    where p.fleet_id=new.fleet_id and p.vehicle_id=new.vehicle_id
      and p.status='active' and p.id is distinct from new.id
  ) then
    raise exception 'Vehicle already has another active daily work plan';
  end if;
  return new;
end;
$function$;

revoke all on function private.reject_daily_plan_if_other_work_active() from public,anon,authenticated;

create or replace function public.start_daily_work_plan_trip(
  p_fleet_id uuid,
  p_plan_id uuid,
  p_checklist jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_trip_id uuid;
  v_user_id uuid := auth.uid();
  v_candidate_driver_id uuid;
  v_candidate_vehicle_id uuid;
  v_plan public.daily_work_plans%rowtype;
  v_vehicle public.vehicles%rowtype;
  v_driver public.drivers%rowtype;
  v_origin_address text;
  v_destination_address text;
  v_expected_keys text[] := array[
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
begin
  if v_user_id is null then raise exception 'יש להתחבר כדי לפתוח נסיעת חלוקה'; end if;
  if not private.is_fleet_member(p_fleet_id) then
    raise exception 'רק חבר צי פעיל יכול לפתוח נסיעת חלוקה';
  end if;

  if p_checklist is null or jsonb_typeof(p_checklist)<>'object' then
    raise exception 'יש לבחור תקין או נמצאה תקלה בכל שבעת סעיפי הבדיקה';
  end if;
  if (select count(*) from jsonb_object_keys(p_checklist)) not in (7,8)
     or exists (
       select 1 from jsonb_object_keys(p_checklist) supplied(key)
       where supplied.key<>all(v_expected_keys) and supplied.key<>'_defect_details'
     )
     or exists (
       select 1 from unnest(v_expected_keys) k
       where not (p_checklist ? k) or jsonb_typeof(p_checklist->k)<>'boolean'
     ) then
    raise exception 'יש לבחור תקין או נמצאה תקלה בכל שבעת סעיפי הבדיקה';
  end if;

  v_checklist:=p_checklist-'_defect_details';
  v_defect_details:=nullif(btrim(p_checklist->>'_defect_details'),'');
  if p_checklist ? '_defect_details'
     and (jsonb_typeof(p_checklist->'_defect_details')<>'string'
       or length(coalesce(p_checklist->>'_defect_details',''))>1000) then
    raise exception 'תיאור התקלה אינו תקין';
  end if;
  v_failed_items:=nullif(array_to_string(array(
    select k from unnest(v_expected_keys) k where p_checklist->>k='false'
  ),', '),'');
  if p_checklist ? '_defect_details' and v_defect_details is null then
    raise exception 'תיאור התקלה אינו יכול להיות ריק';
  end if;
  if v_failed_items is not null and v_defect_details is null then
    raise exception 'יש לפרט את הליקוי לפני שמירת הבדיקה';
  end if;
  if v_failed_items is null and v_defect_details is not null then
    raise exception 'נוסף תיאור תקלה אך כל הסעיפים סומנו תקינים';
  end if;

  select p.driver_id,p.vehicle_id into v_candidate_driver_id,v_candidate_vehicle_id
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;
  if not found then raise exception 'קו החלוקה לא נמצא בצי'; end if;

  -- Match daily-plan activation lock order: driver -> plan -> vehicle.
  select d.* into v_driver from public.drivers d
  where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found or v_driver.status<>'active' then
    raise exception 'הנהג אינו פעיל או שאינו שייך לצי';
  end if;
  if v_driver.license_expires_at is null then
    raise exception 'חסר תאריך תוקף לרישיון הנהיגה. יש להשלים את פרטי הנהג לפני פתיחת נסיעה';
  end if;
  if v_driver.license_expires_at::date<v_today then
    raise exception 'רישיון הנהיגה של הנהג פג תוקף. יש לעדכן את המסמכים לפני פתיחת נסיעה';
  end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher'])
     and v_driver.user_id is distinct from v_user_id then
    raise exception 'רק מנהל הצי או הנהג המשויך לקו החלוקה יכולים לפתוח נסיעה';
  end if;

  select p.* into v_plan from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  if not found or v_plan.status<>'active'
     or v_plan.driver_id is distinct from v_candidate_driver_id
     or v_plan.vehicle_id is distinct from v_candidate_vehicle_id then
    raise exception 'יש להפעיל את קו החלוקה לפני פתיחת הנסיעה או שהשיבוץ השתנה';
  end if;

  select v.* into v_vehicle from public.vehicles v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found or v_vehicle.status not in ('available','assigned') then
    raise exception 'הרכב אינו זמין לנסיעה או שאינו שייך לצי';
  end if;
  if v_vehicle.assigned_driver_id is not null
     and v_vehicle.assigned_driver_id is distinct from v_plan.driver_id then
    raise exception 'הרכב משויך לנהג אחר. יש לתקן את השיבוץ לפני פתיחת קו החלוקה';
  end if;
  if v_vehicle.test_due_at is null or v_vehicle.insurance_due_at is null
     or v_vehicle.registration_due_at is null then
    raise exception 'חסרים תאריכי תוקף למסמכי הרכב. יש להשלים טסט, ביטוח ורישיון רכב לפני פתיחת נסיעה';
  end if;
  if v_vehicle.test_due_at<v_today or v_vehicle.insurance_due_at<v_today
     or v_vehicle.registration_due_at<v_today then
    raise exception 'אחד ממסמכי הרכב פג תוקף. יש לעדכן את הטסט, הביטוח או רישיון הרכב לפני פתיחת נסיעה';
  end if;
  if v_vehicle.registration_verification_status is distinct from 'verified'
     or v_vehicle.registration_document_path is null
     or v_vehicle.registration_document_path not like p_fleet_id::text||'/'||v_plan.vehicle_id::text||'/%'
     or v_vehicle.registration_document_uploaded_at is null
     or v_vehicle.registration_verified_at is null
     or v_vehicle.registration_verified_by is null
     or nullif(btrim(v_vehicle.registration_verification_note),'') is null
     or not exists (
       select 1 from storage.objects o
       where o.bucket_id='vehicle-registrations'
         and o.name=v_vehicle.registration_document_path
         and coalesce(o.is_delete_marker,false)=false
         and o.archived_at is null
     ) then
    raise exception 'רישיון הרכב טרם אומת או שמסמך הרישוי אינו זמין. יש להשלים בדיקה לפני פתיחת נסיעה';
  end if;

  if exists (
    select 1 from public.incidents i
    where i.fleet_id=p_fleet_id and i.vehicle_id=v_plan.vehicle_id
      and i.incident_type='ליקוי בבדיקת בטיחות לפני נסיעה'
      and i.status in ('open','investigating')
  ) then
    raise exception 'קיימת תקלה בטיחותית פתוחה לרכב. מנהל הבטיחות חייב לאשר את הטיפול לפני נסיעה חדשה';
  end if;
  if exists (
    select 1 from public.tasks t
    where t.fleet_id=p_fleet_id
      and (t.assigned_driver_id=v_plan.driver_id or t.assigned_vehicle_id=v_plan.vehicle_id)
      and t.status in ('assigned','in_progress')
  ) then
    raise exception 'קיימת משימה אחרת המשויכת לנהג או לרכב';
  end if;
  if exists (
    select 1 from public.trips tr
    where tr.fleet_id=p_fleet_id
      and (tr.driver_id=v_plan.driver_id or tr.vehicle_id=v_plan.vehicle_id)
      and tr.status='active'
  ) then
    raise exception 'כבר קיימת נסיעה פעילה לנהג או לרכב';
  end if;
  if exists (
    select 1 from public.trips tr
    where tr.fleet_id=p_fleet_id and tr.daily_work_plan_id=p_plan_id
      and tr.status in ('planned','active')
  ) then
    raise exception 'כבר קיימת נסיעה לקו החלוקה הזה';
  end if;

  select dws.address into v_origin_address
  from public.daily_work_stops dws
  where dws.fleet_id=p_fleet_id and dws.plan_id=p_plan_id
  order by dws.sequence_no asc limit 1;
  select dws.address into v_destination_address
  from public.daily_work_stops dws
  where dws.fleet_id=p_fleet_id and dws.plan_id=p_plan_id
  order by dws.sequence_no desc limit 1;
  if v_origin_address is null or v_destination_address is null then
    raise exception 'לקו החלוקה חסרות תחנות פיזיות';
  end if;

  if v_failed_items is not null then
    insert into public.inspections(
      fleet_id,trip_id,vehicle_id,driver_id,inspection_type,checklist,defects,passed,inspected_at
    ) values(
      p_fleet_id,null,v_plan.vehicle_id,v_plan.driver_id,'pre_trip',
      v_checklist,v_failed_items||'. פירוט הנהג: '||v_defect_details,false,now()
    );
    insert into public.incidents(
      fleet_id,driver_id,vehicle_id,severity,incident_type,description,status,reported_at,created_by
    ) values(
      p_fleet_id,v_plan.driver_id,v_plan.vehicle_id,'high',
      'ליקוי בבדיקת בטיחות לפני נסיעה',
      'סעיפים שנכשלו: '||v_failed_items||'. פירוט הנהג: '||v_defect_details,
      'open',now(),v_user_id
    );
    return null;
  end if;

  update public.vehicles set status='on_trip',updated_at=now()
  where id=v_plan.vehicle_id and fleet_id=p_fleet_id;

  insert into public.trips(
    fleet_id,task_id,daily_work_plan_id,driver_id,vehicle_id,status,
    origin_address,destination_address,started_at
  ) values(
    p_fleet_id,null,p_plan_id,v_plan.driver_id,v_plan.vehicle_id,'active',
    v_origin_address,v_destination_address,now()
  ) returning id into v_trip_id;

  insert into public.inspections(
    fleet_id,trip_id,vehicle_id,driver_id,inspection_type,checklist,defects,passed,inspected_at
  ) values(
    p_fleet_id,v_trip_id,v_plan.vehicle_id,v_plan.driver_id,'pre_trip',
    v_checklist,null,true,now()
  );
  return v_trip_id;
end;
$function$;

-- Finish the GPS trip and close its daily distribution manifest. Pending or
-- exception shipment stops remain visible and can be released for re-planning.
create or replace function public.finish_trip(p_fleet_id uuid,p_trip_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_trip public.trips%rowtype;
  v_driver public.drivers%rowtype;
  v_candidate_driver_id uuid;
  v_candidate_task_id uuid;
  v_candidate_vehicle_id uuid;
  v_candidate_plan_id uuid;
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

revoke all on function public.start_daily_work_plan_trip(uuid,uuid,jsonb) from public,anon;
grant execute on function public.start_daily_work_plan_trip(uuid,uuid,jsonb) to authenticated;
revoke all on function public.finish_trip(uuid,uuid) from public,anon;
grant execute on function public.finish_trip(uuid,uuid) to authenticated;

comment on column public.trips.daily_work_plan_id is
  'The daily multi-customer distribution manifest executed by this GPS-tracked trip. Legacy task trips leave this null.';

commit;
