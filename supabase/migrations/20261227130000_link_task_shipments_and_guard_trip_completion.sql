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
  if v_task.status not in ('assigned','in_progress') then
    raise exception 'יש לשייך נהג ורכב למשימה לפני יצירת משלוח מקושר';
  end if;
  if v_task.assigned_driver_id is null or v_task.assigned_vehicle_id is null
     or p_assigned_driver_id is distinct from v_task.assigned_driver_id
     or p_assigned_vehicle_id is distinct from v_task.assigned_vehicle_id then
    raise exception 'משלוח מקושר חייב להשתמש בנהג וברכב ששויכו למשימה';
  end if;
  if v_task.task_type not in ('cargo_delivery','multi_stop_delivery','pickup') then
    raise exception 'סוג המשימה שנבחר אינו תומך בקישור משלוח';
  end if;
  if v_task.assigned_driver_id is not null
     and p_assigned_driver_id is distinct from v_task.assigned_driver_id then
    raise exception 'נהג המשלוח חייב להתאים לנהג המשימה';
  end if;
  if v_task.assigned_vehicle_id is not null
     and p_assigned_vehicle_id is distinct from v_task.assigned_vehicle_id then
    raise exception 'רכב המשלוח חייב להתאים לרכב המשימה';
  end if;

  v_expected_stop_type := case when v_task.task_type='pickup' then 'pickup' else 'delivery' end;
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

  update public.shipments s
  set task_id=p_task_id,updated_at=pg_catalog.now()
  where s.fleet_id=p_fleet_id and s.id=v_shipment_id
    and (s.task_id is null or s.task_id=p_task_id)
    and (s.assigned_driver_id is null or s.assigned_driver_id=v_task.assigned_driver_id)
    and (s.assigned_vehicle_id is null or s.assigned_vehicle_id=v_task.assigned_vehicle_id)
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
-- requiring explicit shipment proof for delivery/pickup task categories.
create or replace function public.finish_trip(p_fleet_id uuid,p_trip_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_trip public.trips%rowtype;
  v_driver public.drivers%rowtype;
  v_task_type text;
  v_candidate_driver_id uuid;
  v_candidate_task_id uuid;
  v_candidate_vehicle_id uuid;
  v_candidate_plan_id uuid;
  v_stop_count bigint;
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

  if v_trip.task_id is not null then
    select t.task_type into v_task_type
    from public.tasks t
    where t.id=v_trip.task_id and t.fleet_id=p_fleet_id;

    if v_task_type in ('cargo_delivery','multi_stop_delivery','pickup') then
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
      if v_task_type='multi_stop_delivery' and v_stop_count<2 then
        raise exception 'לא ניתן לסיים: חלוקה למספר לקוחות מחייבת לפחות שתי תחנות';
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
            st.stop_type is distinct from case when v_task_type='pickup' then 'pickup' else 'delivery' end
            or st.status not in ('completed','partially_completed','delivery_exception')
            or dp.id is null
            or dn.id is null
            or s.assigned_driver_id is distinct from v_trip.driver_id
            or s.assigned_vehicle_id is distinct from v_trip.vehicle_id
          )
      ) then
        raise exception 'לא ניתן לסיים: חסרים אישורי איסוף/מסירה, תעודות משלוח או התאמת שיבוץ באחת התחנות';
      end if;
    elsif v_task_type in ('branch_transfer','maintenance','inspection','vehicle_transfer','other') then
      raise exception 'תהליך ההשלמה לסוג משימה זה עדיין אינו פעיל. הנסיעה נשארה פתוחה כדי למנוע סגירה ללא תיעוד.';
    elsif v_task_type is distinct from 'general_transport' then
      raise exception 'סוג המשימה אינו מוכר; לא ניתן לסיים נסיעה ללא תהליך מאומת';
    end if;
  end if;

  update public.trips set status='completed',ended_at=pg_catalog.now(),updated_at=pg_catalog.now()
  where id=p_trip_id and fleet_id=p_fleet_id;

  if not exists(
    select 1 from public.trips
    where fleet_id=p_fleet_id and vehicle_id=v_trip.vehicle_id
      and status='active' and id<>p_trip_id
  ) then
    update public.vehicles set status='available',updated_at=pg_catalog.now()
    where id=v_trip.vehicle_id and fleet_id=p_fleet_id and status='on_trip';
  end if;

  if v_trip.daily_work_plan_id is not null then
    update public.daily_work_plans set status='completed',updated_at=pg_catalog.now()
    where id=v_trip.daily_work_plan_id and fleet_id=p_fleet_id and status='active';
  end if;
  if v_trip.task_id is not null then
    update public.tasks set status='completed',updated_at=pg_catalog.now()
    where id=v_trip.task_id and fleet_id=p_fleet_id;
  end if;
end;
$function$;

revoke all on function public.finish_trip(uuid,uuid) from public,anon;
grant execute on function public.finish_trip(uuid,uuid) to authenticated;

comment on column public.shipments.task_id is
  'Explicit task association; never inferred from driver, vehicle, date, or route.';

commit;
