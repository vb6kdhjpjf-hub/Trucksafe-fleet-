-- Explicit task membership and atomic completion for multi-task daily routes.
-- A daily route cannot close until every physical load/unload stop is measured or skipped with an audit reason.
begin;

create table if not exists public.daily_work_plan_tasks (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null,
  plan_id uuid not null,
  task_id uuid not null,
  added_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint daily_work_plan_tasks_fleet_id_id_key unique(fleet_id,id),
  constraint daily_work_plan_tasks_plan_fkey foreign key(fleet_id,plan_id)
    references public.daily_work_plans(fleet_id,id) on delete restrict,
  constraint daily_work_plan_tasks_task_fkey foreign key(fleet_id,task_id)
    references public.tasks(fleet_id,id) on delete restrict,
  constraint daily_work_plan_tasks_unique_task unique(fleet_id,plan_id,task_id)
);
create index if not exists daily_work_plan_tasks_task_idx on public.daily_work_plan_tasks(fleet_id,task_id);
create index if not exists daily_work_plan_tasks_plan_idx on public.daily_work_plan_tasks(fleet_id,plan_id,task_id);

alter table public.daily_work_plan_tasks enable row level security;
revoke all on public.daily_work_plan_tasks from anon,authenticated;
grant select on public.daily_work_plan_tasks to authenticated;
drop policy if exists daily_work_plan_tasks_select_member on public.daily_work_plan_tasks;
create policy daily_work_plan_tasks_select_member on public.daily_work_plan_tasks
for select to authenticated using (
  private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher','safety_manager']::text[])
  or exists (
    select 1 from public.daily_work_plans p join public.drivers d on d.id=p.driver_id and d.fleet_id=p.fleet_id
    where p.id=daily_work_plan_tasks.plan_id and p.fleet_id=daily_work_plan_tasks.fleet_id
      and d.user_id=(select auth.uid())
  )
);

create or replace function public.attach_daily_work_plan_tasks(p_fleet_id uuid,p_plan_id uuid,p_task_ids uuid[])
returns integer language plpgsql security definer set search_path='' as $function$
declare
  v_actor uuid:=auth.uid();
  v_plan public.daily_work_plans%rowtype;
  v_task public.tasks%rowtype;
  v_task_id uuid;
  v_count integer:=0;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may add tasks to a daily route';
  end if;
  if p_task_ids is null or cardinality(p_task_ids) not between 1 and 30
     or exists(select 1 from unnest(p_task_ids) as input(task_id) where task_id is null)
     or cardinality(p_task_ids)<>(select count(distinct task_id) from unnest(p_task_ids) as input(task_id)) then
    raise exception 'Provide between 1 and 30 unique task identifiers';
  end if;
  select p.* into v_plan from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id for update;
  if not found or v_plan.status<>'planned' then raise exception 'Tasks can only be added to a planned daily route'; end if;

  foreach v_task_id in array p_task_ids loop
    select t.* into v_task from public.tasks t
    where t.id=v_task_id and t.fleet_id=p_fleet_id for update;
    if not found then raise exception 'A selected task does not belong to this fleet'; end if;
    if v_task.task_type not in ('cargo_delivery','multi_stop_delivery')
       or v_task.status is distinct from 'assigned'
       or v_task.assigned_driver_id is distinct from v_plan.driver_id
       or v_task.assigned_vehicle_id is distinct from v_plan.vehicle_id then
      raise exception 'Every task must be an assigned delivery task for this route driver and vehicle';
    end if;
    if exists (
      select 1 from public.daily_work_plan_tasks rpt
      join public.daily_work_plans p on p.fleet_id=rpt.fleet_id and p.id=rpt.plan_id
      where rpt.fleet_id=p_fleet_id and rpt.task_id=v_task_id
        and p.status in ('planned','active') and p.id<>p_plan_id
    ) then raise exception 'A selected task is already attached to another open daily route'; end if;
    if not exists(select 1 from public.shipments s where s.fleet_id=p_fleet_id and s.task_id=v_task_id) then
      raise exception 'A selected task must have at least one linked customer shipment';
    end if;
    if exists (
      select 1 from public.shipments s
      where s.fleet_id=p_fleet_id and s.task_id=v_task_id
        and (s.status not in ('planned','assigned')
          or s.customer_id is null or s.assigned_driver_id is distinct from v_plan.driver_id
          or s.assigned_vehicle_id is distinct from v_plan.vehicle_id
          or not exists(select 1 from public.shipment_stops st where st.fleet_id=s.fleet_id and st.shipment_id=s.id)
          or exists(select 1 from public.shipment_stops st where st.fleet_id=s.fleet_id and st.shipment_id=s.id
            and (st.stop_type is distinct from 'delivery' or st.status is distinct from 'pending')))
    ) then raise exception 'All task shipments must have customer delivery stops assigned to this route driver and vehicle'; end if;
    if exists (
      select 1 from public.shipments s join public.shipment_stops st on st.fleet_id=s.fleet_id and st.shipment_id=s.id
      where s.fleet_id=p_fleet_id and s.task_id=v_task_id
        and not exists (
          select 1 from public.daily_work_stop_shipment_stops a
          join public.daily_work_stops dws on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
          where a.fleet_id=st.fleet_id and a.shipment_id=st.shipment_id and a.shipment_stop_id=st.id and dws.plan_id=p_plan_id
        )
    ) then raise exception 'Attach every customer delivery stop to a physical stop on this route before adding the task'; end if;
    insert into public.daily_work_plan_tasks(fleet_id,plan_id,task_id,added_by)
    values(p_fleet_id,p_plan_id,v_task_id,v_actor) on conflict(fleet_id,plan_id,task_id) do nothing;
    if found then v_count:=v_count+1; end if;
  end loop;
  return v_count;
end;
$function$;
revoke all on function public.attach_daily_work_plan_tasks(uuid,uuid,uuid[]) from public,anon;
grant execute on function public.attach_daily_work_plan_tasks(uuid,uuid,uuid[]) to authenticated;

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
    where t.fleet_id=new.fleet_id
      and (t.assigned_driver_id=new.driver_id or t.assigned_vehicle_id=new.vehicle_id)
      and t.status in ('assigned','in_progress')
      and not exists (
        select 1 from public.daily_work_plan_tasks rpt
        where rpt.fleet_id=t.fleet_id and rpt.task_id=t.id and rpt.plan_id=new.id
      )
  ) then
    raise exception 'Cannot activate daily work plan while the driver or vehicle has unrelated assigned or in-progress work';
  end if;

  if exists (
    select 1 from public.daily_work_plan_tasks rpt
    join public.tasks t on t.fleet_id=rpt.fleet_id and t.id=rpt.task_id
    where rpt.fleet_id=new.fleet_id and rpt.plan_id=new.id
      and (
        t.status not in ('assigned','in_progress')
        or t.assigned_driver_id is distinct from new.driver_id
        or t.assigned_vehicle_id is distinct from new.vehicle_id
        or not exists (select 1 from public.shipments s where s.fleet_id=t.fleet_id and s.task_id=t.id)
        or exists (
          select 1 from public.shipments s
          where s.fleet_id=t.fleet_id and s.task_id=t.id
            and (s.assigned_driver_id is distinct from new.driver_id
              or s.assigned_vehicle_id is distinct from new.vehicle_id
              or s.customer_id is null
              or not exists (
                select 1 from public.shipment_stops st
                join public.daily_work_stop_shipment_stops a
                  on a.fleet_id=st.fleet_id and a.shipment_id=st.shipment_id and a.shipment_stop_id=st.id
                join public.daily_work_stops dws
                  on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
                where st.fleet_id=s.fleet_id and st.shipment_id=s.id and dws.plan_id=new.id
              ))
        )
      )
  ) then
    raise exception 'Every route task must have matching shipments and all shipment stops attached to this route';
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
      and not exists (
        select 1 from public.daily_work_plan_tasks rpt
        where rpt.fleet_id=t.fleet_id and rpt.task_id=t.id and rpt.plan_id=p_plan_id
      )
  ) then
    raise exception 'קיימת משימה אחרת שאינה משויכת לקו החלוקה';
  end if;

  if exists (
    select 1 from public.daily_work_plan_tasks rpt
    join public.tasks t on t.fleet_id=rpt.fleet_id and t.id=rpt.task_id
    where rpt.fleet_id=p_fleet_id and rpt.plan_id=p_plan_id
      and (
        t.status not in ('assigned','in_progress')
        or t.assigned_driver_id is distinct from v_plan.driver_id
        or t.assigned_vehicle_id is distinct from v_plan.vehicle_id
        or not exists (select 1 from public.shipments s where s.fleet_id=t.fleet_id and s.task_id=t.id)
        or exists (
          select 1 from public.shipments s
          where s.fleet_id=t.fleet_id and s.task_id=t.id
            and (s.assigned_driver_id is distinct from v_plan.driver_id
              or s.assigned_vehicle_id is distinct from v_plan.vehicle_id
              or s.customer_id is null
              or exists (
                select 1 from public.shipment_stops st
                where st.fleet_id=s.fleet_id and st.shipment_id=s.id
                  and st.stop_type='delivery' and st.status='pending'
                  and not exists (
                    select 1 from public.daily_work_stop_shipment_stops a
                    join public.daily_work_stops dws
                      on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
                    where a.fleet_id=st.fleet_id and a.shipment_id=st.shipment_id
                      and a.shipment_stop_id=st.id and dws.plan_id=p_plan_id
                  )
              ))
        )
      )
  ) then
    raise exception 'חסרים שיוכי משלוחים או תחנות לקו החלוקה';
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
  update public.tasks t set status='in_progress',updated_at=now()
  from public.daily_work_plan_tasks rpt
  where rpt.fleet_id=p_fleet_id and rpt.plan_id=p_plan_id
    and t.fleet_id=rpt.fleet_id and t.id=rpt.task_id and t.status='assigned';
  return v_trip_id;
end;
$function$;


revoke all on function public.start_daily_work_plan_trip(uuid,uuid,jsonb) from public,anon;
grant execute on function public.start_daily_work_plan_trip(uuid,uuid,jsonb) to authenticated;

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

  if v_candidate_plan_id is not null then
    -- Keep evidence locks before the trip row, matching delivery lifecycle ordering.
    perform 1 from public.tasks t
    join public.daily_work_plan_tasks rpt on rpt.fleet_id=t.fleet_id and rpt.task_id=t.id
    where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_candidate_plan_id
    order by t.id for update of t;
    perform 1 from public.shipments s
    join public.daily_work_plan_tasks rpt on rpt.fleet_id=s.fleet_id and rpt.task_id=s.task_id
    where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_candidate_plan_id
    order by s.id for update of s;
    perform 1 from public.shipment_stops st
    join public.shipments s on s.fleet_id=st.fleet_id and s.id=st.shipment_id
    join public.daily_work_plan_tasks rpt on rpt.fleet_id=s.fleet_id and rpt.task_id=s.task_id
    where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_candidate_plan_id
    order by s.id,st.sequence_no for update of st;
    perform 1 from public.delivery_proofs dp
    join public.daily_work_plan_tasks rpt on rpt.fleet_id=dp.fleet_id
    join public.shipments s on s.fleet_id=dp.fleet_id and s.id=dp.shipment_id and s.task_id=rpt.task_id
    where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_candidate_plan_id
    order by dp.id for update of dp;
    perform 1 from public.delivery_notes dn
    join public.daily_work_plan_tasks rpt on rpt.fleet_id=dn.fleet_id
    join public.shipments s on s.fleet_id=dn.fleet_id and s.id=dn.shipment_id and s.task_id=rpt.task_id
    where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_candidate_plan_id
    order by dn.id for update of dn;

    -- Lock physical route stops in the same plan-first order as load operations.
    perform 1 from public.daily_work_stops dws
    where dws.fleet_id=p_fleet_id and dws.plan_id=v_candidate_plan_id
    order by dws.sequence_no,dws.id for update;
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

  if v_trip.daily_work_plan_id is not null then
    if exists (
      select 1 from public.daily_work_plan_tasks rpt
      join public.tasks t on t.fleet_id=rpt.fleet_id and t.id=rpt.task_id
      where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_trip.daily_work_plan_id
        and (t.task_type not in ('cargo_delivery','multi_stop_delivery')
          or t.status not in ('assigned','in_progress')
          or t.assigned_driver_id is distinct from v_trip.driver_id
          or t.assigned_vehicle_id is distinct from v_trip.vehicle_id
          or not exists (select 1 from public.shipments s where s.fleet_id=t.fleet_id and s.task_id=t.id))
    ) then raise exception 'הקו כולל משימה לא תקינה או סוג משימה שאינו נתמך'; end if;

    if exists (
      select 1 from public.daily_work_plan_tasks rpt
      join public.tasks t on t.fleet_id=rpt.fleet_id and t.id=rpt.task_id
      join public.shipments s on s.fleet_id=t.fleet_id and s.task_id=t.id
      where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_trip.daily_work_plan_id
        and (
          s.customer_id is null
          or s.assigned_driver_id is distinct from v_trip.driver_id
          or s.assigned_vehicle_id is distinct from v_trip.vehicle_id
          or not exists (select 1 from public.shipment_stops st where st.fleet_id=s.fleet_id and st.shipment_id=s.id)
          or exists (
            select 1 from public.shipment_stops st
            left join public.delivery_proofs dp
              on dp.fleet_id=st.fleet_id and dp.shipment_id=st.shipment_id and dp.stop_id=st.id
            left join public.delivery_notes dn
              on dn.fleet_id=st.fleet_id and dn.shipment_id=st.shipment_id and dn.stop_id=st.id and dn.proof_id=dp.id
            where st.fleet_id=s.fleet_id and st.shipment_id=s.id
              and (st.stop_type is distinct from 'delivery'
                or st.status not in ('completed','partially_completed')
                or dp.id is null or dn.id is null
                or s.status not in ('delivered','partially_delivered'))
          )
          or exists (
            select 1 from public.shipment_stops st
            where st.fleet_id=s.fleet_id and st.shipment_id=s.id
              and not exists (
                select 1 from public.daily_work_stop_shipment_stops a
                join public.daily_work_stops dws on dws.fleet_id=a.fleet_id and dws.id=a.daily_work_stop_id
                where a.fleet_id=st.fleet_id and a.shipment_id=st.shipment_id
                  and a.shipment_stop_id=st.id and dws.plan_id=v_trip.daily_work_plan_id
              )
          )
        )
    ) then raise exception 'לא ניתן לסיים: חסרים אישורי מסירה, תעודות משלוח או שיוך תחנות באחת ממשימות הקו'; end if;

    if exists (
      select 1 from public.daily_work_plan_tasks rpt
      join public.tasks t on t.fleet_id=rpt.fleet_id and t.id=rpt.task_id
      where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_trip.daily_work_plan_id
        and t.task_type='multi_stop_delivery'
        and (select count(distinct s.customer_id) from public.shipments s
             where s.fleet_id=t.fleet_id and s.task_id=t.id and s.customer_id is not null)<2
    ) then raise exception 'משימת חלוקה מרובת לקוחות מחייבת לפחות שני לקוחות שונים'; end if;
  end if;

  if v_trip.daily_work_plan_id is not null and exists (
    select 1 from public.daily_work_stops dws
    where dws.fleet_id=p_fleet_id and dws.plan_id=v_trip.daily_work_plan_id
      and (dws.status not in ('completed','skipped')
        or (dws.status='skipped' and nullif(btrim(dws.skipped_reason),'') is null))
  ) then
    raise exception 'לא ניתן לסיים: נותרו תחנות קו ללא שקילה והשלמה או ללא סיבת דילוג מתועדת';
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
  if v_trip.daily_work_plan_id is not null then
    update public.tasks t set status='completed',updated_at=now()
    from public.daily_work_plan_tasks rpt
    where rpt.fleet_id=p_fleet_id and rpt.plan_id=v_trip.daily_work_plan_id
      and t.fleet_id=rpt.fleet_id and t.id=rpt.task_id and t.status in ('assigned','in_progress');
  end if;
end;
$function$;


revoke all on function public.finish_trip(uuid,uuid) from public,anon;
grant execute on function public.finish_trip(uuid,uuid) to authenticated;

commit;
