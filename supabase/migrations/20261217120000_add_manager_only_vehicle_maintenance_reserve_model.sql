begin;

alter table public.maintenance_records
 add constraint maintenance_records_fleet_id_id_key unique(fleet_id,id);

create table public.vehicle_maintenance_financials (
 id uuid primary key default gen_random_uuid(),
 fleet_id uuid not null,
 vehicle_id uuid not null,
 maintenance_record_id uuid not null,
 cost_kind text not null check(cost_kind in ('planned_service','actual_service','direct_repair','historical_unclassified')),
 amount numeric(14,2) not null,
 constraint vehicle_maintenance_financials_fleet_id_id_key unique(fleet_id,id),
 currency_code text not null default 'ILS' check(currency_code='ILS'),
 basis_odometer_km numeric(14,3),
 target_odometer_km numeric(14,3),
 status text not null default 'active' check(status in ('active','voided')),
 created_by uuid references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(),
 idempotency_key uuid,
 voided_by uuid references auth.users(id) on delete restrict,
 voided_at timestamptz,
 void_reason text,
 constraint vehicle_maintenance_financials_record_fkey
  foreign key(fleet_id,maintenance_record_id) references public.maintenance_records(fleet_id,id) on delete restrict,
 constraint vehicle_maintenance_financials_vehicle_fkey
  foreign key(fleet_id,vehicle_id) references public.vehicles(fleet_id,id) on delete restrict,
 constraint vehicle_maintenance_financials_odometer_basis_check check(
  (cost_kind='planned_service' and basis_odometer_km is not null and target_odometer_km is not null
    and basis_odometer_km>=0 and target_odometer_km>basis_odometer_km)
  or (cost_kind<>'planned_service' and basis_odometer_km is null and target_odometer_km is null)
 ),
 constraint vehicle_maintenance_financials_void_state_check check(
  (status='active' and voided_by is null and voided_at is null and void_reason is null)
  or (status='voided' and voided_by is not null and voided_at is not null and length(btrim(void_reason)) between 8 and 500)
 ),
 constraint vehicle_maintenance_financials_actor_key_check check(
  (cost_kind='historical_unclassified' and created_by is null and idempotency_key is null)
  or (cost_kind<>'historical_unclassified' and created_by is not null and idempotency_key is not null)
 ),
 constraint vehicle_maintenance_financials_new_amount_check check(cost_kind='historical_unclassified' or amount>0)
);

create unique index vehicle_maintenance_financials_active_record_kind_uidx
 on public.vehicle_maintenance_financials(fleet_id,maintenance_record_id,cost_kind)
 where status='active';
create unique index vehicle_maintenance_financials_idempotency_uidx
 on public.vehicle_maintenance_financials(fleet_id,created_by,idempotency_key)
 where created_by is not null and idempotency_key is not null;
create index vehicle_maintenance_financials_vehicle_kind_idx
 on public.vehicle_maintenance_financials(fleet_id,vehicle_id,cost_kind,status);

create table public.vehicle_maintenance_financial_audit (
 id bigint generated always as identity primary key,
 fleet_id uuid not null,
 financial_id uuid not null,
 event_type text not null check(event_type in ('financial_recorded','financial_voided','historical_cost_migrated')),
 actor_id uuid references auth.users(id) on delete restrict,
 details jsonb not null default '{}'::jsonb,
 created_at timestamptz not null default now(),
 foreign key(fleet_id,financial_id) references public.vehicle_maintenance_financials(fleet_id,id) on delete restrict
);

-- Preserve old costs as explicitly unclassified historical facts; never infer that
-- a legacy amount was a planned reserve, completed service, or repair.
insert into public.vehicle_maintenance_financials(
 fleet_id,vehicle_id,maintenance_record_id,cost_kind,amount,currency_code,
 created_by,idempotency_key
)
select fleet_id,vehicle_id,id,'historical_unclassified',cost,'ILS',null,null
from public.maintenance_records
where cost is not null;

insert into public.vehicle_maintenance_financial_audit(fleet_id,financial_id,event_type,actor_id,details)
select f.fleet_id,f.id,'historical_cost_migrated',null,
 jsonb_build_object('source','maintenance_records.cost','classification','historical_unclassified','amount',f.amount,'currency_code',f.currency_code)
from public.vehicle_maintenance_financials f
where f.cost_kind='historical_unclassified';

create or replace function private.clear_legacy_maintenance_cost()
returns trigger language plpgsql set search_path=''
as $function$
begin
 new.cost:=null;
 return new;
end;
$function$;

create trigger maintenance_records_clear_legacy_cost
before insert or update of cost on public.maintenance_records
for each row execute function private.clear_legacy_maintenance_cost();

revoke all on function private.clear_legacy_maintenance_cost() from public,anon,authenticated;

alter table public.maintenance_records
 alter column cost drop not null;

update public.maintenance_records set cost=null where cost is not null;

alter table public.maintenance_records
 add constraint maintenance_records_legacy_cost_must_be_null check(cost is null);

alter table public.vehicle_maintenance_financials enable row level security;
alter table public.vehicle_maintenance_financials force row level security;
alter table public.vehicle_maintenance_financial_audit enable row level security;
alter table public.vehicle_maintenance_financial_audit force row level security;

create policy vehicle_maintenance_financials_select_managers
 on public.vehicle_maintenance_financials for select to authenticated
 using(private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));
create policy vehicle_maintenance_financial_audit_select_managers
 on public.vehicle_maintenance_financial_audit for select to authenticated
 using(private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));

revoke all on public.vehicle_maintenance_financials,public.vehicle_maintenance_financial_audit from anon,authenticated;
grant select on public.vehicle_maintenance_financials,public.vehicle_maintenance_financial_audit to authenticated;

create or replace function public.record_vehicle_maintenance_financial(
 p_fleet_id uuid,p_maintenance_record_id uuid,p_cost_kind text,p_amount numeric,
 p_basis_odometer_km numeric,p_target_odometer_km numeric,p_idempotency_key uuid
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid();
 v_record public.maintenance_records%rowtype;
 v_existing public.vehicle_maintenance_financials%rowtype;
 v_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
  raise exception 'Only fleet owners and fleet managers may record maintenance financial data';
 end if;
 if p_idempotency_key is null or p_cost_kind not in ('planned_service','actual_service','direct_repair')
  or p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) then
  raise exception 'Maintenance financial details are invalid';
 end if;
 select * into v_record from public.maintenance_records
 where fleet_id=p_fleet_id and id=p_maintenance_record_id for update;
 if not found then raise exception 'Maintenance record was not found in this fleet'; end if;
 if p_cost_kind='planned_service' then
  if v_record.status not in ('scheduled','in_progress')
   or p_basis_odometer_km is null or p_target_odometer_km is null
   or p_basis_odometer_km<0 or p_target_odometer_km<=p_basis_odometer_km
   or p_basis_odometer_km<>round(p_basis_odometer_km,3)
   or p_target_odometer_km<>round(p_target_odometer_km,3) then
   raise exception 'A planned service requires an active scheduled record and a valid explicit odometer range';
  end if;
 elsif p_basis_odometer_km is not null or p_target_odometer_km is not null then
  raise exception 'Odometer reserve targets are only valid for planned services';
 elsif v_record.status<>'completed' then
  raise exception 'Actual service and direct repair costs can only be recorded on completed maintenance records';
 end if;

 perform pg_advisory_xact_lock(hashtextextended(p_fleet_id::text||':'||v_actor::text||':'||p_idempotency_key::text,0));
 select * into v_existing from public.vehicle_maintenance_financials
 where fleet_id=p_fleet_id and created_by=v_actor and idempotency_key=p_idempotency_key for update;
 if found then
  if v_existing.maintenance_record_id<>p_maintenance_record_id or v_existing.cost_kind<>p_cost_kind
   or v_existing.amount<>p_amount or v_existing.basis_odometer_km is distinct from p_basis_odometer_km
   or v_existing.target_odometer_km is distinct from p_target_odometer_km then
   raise exception 'Idempotency key was already used for different maintenance financial data';
  end if;
  return v_existing.id;
 end if;

 insert into public.vehicle_maintenance_financials(
  fleet_id,vehicle_id,maintenance_record_id,cost_kind,amount,basis_odometer_km,target_odometer_km,created_by,idempotency_key
 ) values(
  p_fleet_id,v_record.vehicle_id,p_maintenance_record_id,p_cost_kind,p_amount,p_basis_odometer_km,p_target_odometer_km,v_actor,p_idempotency_key
 ) returning id into v_id;

 insert into public.vehicle_maintenance_financial_audit(fleet_id,financial_id,event_type,actor_id,details)
 values(p_fleet_id,v_id,'financial_recorded',v_actor,jsonb_build_object(
  'maintenance_record_id',p_maintenance_record_id,'vehicle_id',v_record.vehicle_id,
  'cost_kind',p_cost_kind,'amount',p_amount,'currency_code','ILS',
  'basis_odometer_km',p_basis_odometer_km,'target_odometer_km',p_target_odometer_km
 ));
 return v_id;
end;
$function$;

create or replace function public.void_vehicle_maintenance_financial(
 p_fleet_id uuid,p_financial_id uuid,p_reason text
)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_financial public.vehicle_maintenance_financials%rowtype;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
  raise exception 'Only fleet owners and fleet managers may void maintenance financial data';
 end if;
 if p_reason is null or length(btrim(p_reason)) not between 8 and 500 then
  raise exception 'A void reason between 8 and 500 characters is required';
 end if;
 select * into v_financial from public.vehicle_maintenance_financials
 where fleet_id=p_fleet_id and id=p_financial_id for update;
 if not found or v_financial.status<>'active' or v_financial.cost_kind='historical_unclassified' then
  raise exception 'Active non-historical financial record was not found';
 end if;
 update public.vehicle_maintenance_financials
 set status='voided',voided_by=v_actor,voided_at=now(),void_reason=btrim(p_reason)
 where fleet_id=p_fleet_id and id=p_financial_id;
 insert into public.vehicle_maintenance_financial_audit(fleet_id,financial_id,event_type,actor_id,details)
 values(p_fleet_id,p_financial_id,'financial_voided',v_actor,jsonb_build_object('reason',btrim(p_reason),'cost_kind',v_financial.cost_kind,'amount',v_financial.amount));
end;
$function$;

revoke all on function public.record_vehicle_maintenance_financial(uuid,uuid,text,numeric,numeric,numeric,uuid) from public,anon;
grant execute on function public.record_vehicle_maintenance_financial(uuid,uuid,text,numeric,numeric,numeric,uuid) to authenticated;
revoke all on function public.void_vehicle_maintenance_financial(uuid,uuid,text) from public,anon;
grant execute on function public.void_vehicle_maintenance_financial(uuid,uuid,text) to authenticated;

create or replace view public.vehicle_maintenance_reserve_view
with (security_invoker=true)
as
select f.id financial_id,f.fleet_id,f.vehicle_id,f.maintenance_record_id,
 m.maintenance_type,m.description,m.scheduled_at,m.status maintenance_status,
 f.amount planned_cost_ils,f.currency_code,f.basis_odometer_km,f.target_odometer_km,
 v.odometer_km current_odometer_km,
 round(f.amount/(f.target_odometer_km-f.basis_odometer_km),4) reserve_cost_per_km_ils,
 case when v.odometer_km is null or v.odometer_km<f.basis_odometer_km then null
  else round(f.amount*least(greatest(v.odometer_km-f.basis_odometer_km,0),f.target_odometer_km-f.basis_odometer_km)
   /(f.target_odometer_km-f.basis_odometer_km),2) end accrued_reserve_ils,
 case when v.odometer_km is null then 'odometer_unavailable'
  when v.odometer_km<f.basis_odometer_km then 'odometer_below_basis'
  when v.odometer_km>=f.target_odometer_km then 'service_target_reached'
  else 'accruing' end reserve_quality,
 case when v.odometer_km is null then null else greatest(0,f.target_odometer_km-v.odometer_km) end km_until_service
from public.vehicle_maintenance_financials f
join public.maintenance_records m on m.fleet_id=f.fleet_id and m.id=f.maintenance_record_id
join public.vehicles v on v.fleet_id=f.fleet_id and v.id=f.vehicle_id
where f.cost_kind='planned_service' and f.status='active'
 and m.status in ('scheduled','in_progress');

revoke all on public.vehicle_maintenance_reserve_view from anon,authenticated;
grant select on public.vehicle_maintenance_reserve_view to authenticated;
comment on view public.vehicle_maintenance_reserve_view is
 'Manager-only planned maintenance reserve: expected cost divided by an explicitly entered odometer interval, accrued against the vehicle odometer and capped at the planned amount. Not an actual expense or customer allocation.';

commit;