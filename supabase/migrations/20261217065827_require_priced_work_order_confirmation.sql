-- Do not allow a work order to be confirmed while any line remains unpriced.
begin;
create or replace function private.guard_work_order_confirmation_pricing()
returns trigger language plpgsql set search_path=''
as $function$
begin
 if new.status='confirmed' and old.status is distinct from 'confirmed' then
  if exists(select 1 from public.work_order_lines l where l.fleet_id=new.fleet_id and l.work_order_id=new.id and l.pricing_status='unpriced') then
   raise exception 'All work-order lines must have an approved price before confirmation';
  end if;
 end if;
 return new;
end;
$function$;
revoke all on function private.guard_work_order_confirmation_pricing() from public,anon,authenticated;
create trigger work_order_confirmation_requires_pricing
 before update of status on public.work_orders
 for each row execute function private.guard_work_order_confirmation_pricing();
commit;