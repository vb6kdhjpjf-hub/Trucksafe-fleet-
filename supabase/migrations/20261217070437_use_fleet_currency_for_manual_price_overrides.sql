-- Use the customer's active list currency, then the fleet default base currency, for manual price overrides.
begin;
create or replace function public.apply_work_order_line_price_override(
 p_fleet_id uuid,p_work_order_id uuid,p_work_order_line_id uuid,p_unit_price numeric,
 p_vat_rate_bps integer,p_price_includes_vat boolean,p_reason text
)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_line public.work_order_lines%rowtype; v_fallback_currency char(3);
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can approve price overrides'; end if;
 if p_unit_price is null or p_unit_price<0 or p_unit_price<>round(p_unit_price,4) or p_vat_rate_bps not between 0 and 3000 or p_reason is null or length(btrim(p_reason)) not between 8 and 500 then raise exception 'Override price, VAT rate or approval reason is invalid'; end if;
 select * into v_line from public.work_order_lines where fleet_id=p_fleet_id and work_order_id=p_work_order_id and id=p_work_order_line_id for update;
 if not found then raise exception 'Work-order line was not found'; end if;
 if not exists(select 1 from public.work_orders where fleet_id=p_fleet_id and id=p_work_order_id and status='draft') then raise exception 'Price overrides are allowed only while the work order is a draft'; end if;
 select cp.currency into v_fallback_currency from public.work_orders wo
 join public.customers c on c.fleet_id=wo.fleet_id and c.id=wo.customer_id
 join public.price_lists cp on cp.fleet_id=c.fleet_id and cp.id=c.default_price_list_id and cp.status='active'
 where wo.fleet_id=p_fleet_id and wo.id=p_work_order_id;
 if v_fallback_currency is null then
  select bp.currency into v_fallback_currency from public.price_lists bp
  where bp.fleet_id=p_fleet_id and bp.list_kind='base' and bp.is_default and bp.status='active'
  order by bp.created_at desc limit 1;
 end if;
 update public.work_order_lines set unit_price=p_unit_price,currency=coalesce(v_line.currency,v_fallback_currency,'ILS'),
  vat_rate_bps=p_vat_rate_bps,price_includes_vat=p_price_includes_vat,price_source='manual_override',
  pricing_status='approved_override',pricing_reason=btrim(p_reason),price_approved_by=v_actor,
  price_approved_at=now(),priced_by=v_actor,priced_at=now()
 where fleet_id=p_fleet_id and work_order_id=p_work_order_id and id=p_work_order_line_id;
 insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,reason,details)
 values(p_fleet_id,p_work_order_id,'work_order_price_override_approved',v_actor,btrim(p_reason),
  jsonb_build_object('work_order_line_id',p_work_order_line_id,'previous_unit_price',v_line.unit_price,
   'new_unit_price',p_unit_price,'previous_price_source',v_line.price_source,'vat_rate_bps',p_vat_rate_bps,
   'price_includes_vat',p_price_includes_vat,'currency',coalesce(v_line.currency,v_fallback_currency,'ILS')));
end; $function$;
revoke all on function public.apply_work_order_line_price_override(uuid,uuid,uuid,numeric,integer,boolean,text) from public,anon;
grant execute on function public.apply_work_order_line_price_override(uuid,uuid,uuid,numeric,integer,boolean,text) to authenticated;
commit;