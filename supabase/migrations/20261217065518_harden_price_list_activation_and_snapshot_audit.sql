-- Ensure a new default base list replaces the previous active default atomically,
-- preserve the previous default IDs in the audit, and record line-price snapshots.
begin;
create or replace function public.activate_price_list(p_fleet_id uuid,p_price_list_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_list public.price_lists%rowtype; v_previous uuid[];
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can activate price lists'; end if;
 select * into v_list from public.price_lists where fleet_id=p_fleet_id and id=p_price_list_id for update;
 if not found or v_list.status='archived' then raise exception 'Price list is unavailable'; end if;
 if not exists(select 1 from public.price_list_items i where i.fleet_id=p_fleet_id and i.price_list_id=p_price_list_id and i.status='active') then raise exception 'A price list must contain at least one active item before activation'; end if;
 if v_list.list_kind='base' and v_list.is_default then
  select array_agg(id) into v_previous from public.price_lists where fleet_id=p_fleet_id and list_kind='base' and is_default and status='active' and id<>p_price_list_id;
  update public.price_lists set is_default=false,updated_at=now() where fleet_id=p_fleet_id and list_kind='base' and is_default and status='active' and id<>p_price_list_id;
 end if;
 update public.price_lists set status='active',updated_at=now() where fleet_id=p_fleet_id and id=p_price_list_id;
 insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details)
 values(p_fleet_id,p_price_list_id,v_actor,'price_list_activated',jsonb_build_object('previous_default_price_list_ids',coalesce(to_jsonb(v_previous),'[]'::jsonb)));
end; $function$;

create or replace function public.refresh_work_order_line_price_from_list(p_fleet_id uuid,p_work_order_id uuid,p_work_order_line_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_line public.work_order_lines%rowtype; v_old_price numeric; v_old_source text;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then raise exception 'Not authorized to refresh work-order prices'; end if;
 select * into v_line from public.work_order_lines where fleet_id=p_fleet_id and work_order_id=p_work_order_id and id=p_work_order_line_id for update;
 if not found then raise exception 'Work-order line was not found'; end if;
 if not exists(select 1 from public.work_orders where fleet_id=p_fleet_id and id=p_work_order_id and status='draft') then raise exception 'Prices can only be refreshed while a work order is a draft'; end if;
 v_old_price:=v_line.unit_price; v_old_source:=v_line.price_source;
 update public.work_order_lines set commercial_item_id=null,price_list_id=null,unit_price=null,currency=null,vat_rate_bps=null,price_includes_vat=null,price_source='unpriced',pricing_status='unpriced',pricing_reason=null,price_approved_by=null,price_approved_at=null,priced_by=null,priced_at=null where fleet_id=p_fleet_id and id=p_work_order_line_id;
 update public.work_order_lines w set commercial_item_id=ci.id from public.commercial_items ci where w.fleet_id=p_fleet_id and w.id=p_work_order_line_id and ci.fleet_id=p_fleet_id and lower(ci.item_code)=lower(w.item_code) and ci.status='active' and ci.unit=w.unit;
 update public.work_order_lines w set price_list_id=resolved.price_list_id,unit_price=resolved.unit_price,currency=resolved.currency,vat_rate_bps=resolved.vat_rate_bps,price_includes_vat=resolved.price_includes_vat,price_source=resolved.price_source,pricing_status='priced',priced_by=v_actor,priced_at=now()
 from (
  select p.id as price_list_id,p.currency,pli.unit_price,pli.vat_rate_bps,pli.price_includes_vat,case when p.list_kind='customer' then 'customer_list' else 'base_list' end as price_source
  from public.work_orders wo join public.customers c on c.fleet_id=wo.fleet_id and c.id=wo.customer_id
  join public.work_order_lines wl on wl.fleet_id=wo.fleet_id and wl.work_order_id=wo.id and wl.id=p_work_order_line_id and wl.commercial_item_id is not null
  join lateral (select c.default_price_list_id as id,0 as priority where c.default_price_list_id is not null union all select pl.id,1 as priority from public.price_lists pl where pl.fleet_id=wo.fleet_id and pl.list_kind='base' and pl.is_default and pl.status='active') choice on true
  join public.price_lists p on p.fleet_id=wo.fleet_id and p.id=choice.id and p.status='active'
  join public.price_list_items pli on pli.fleet_id=p.fleet_id and pli.price_list_id=p.id and pli.commercial_item_id=wl.commercial_item_id and pli.status='active' and pli.valid_from<=now() and (pli.valid_to is null or pli.valid_to>now())
  where wo.fleet_id=p_fleet_id and wo.id=p_work_order_id and wl.unit=(select ci.unit from public.commercial_items ci where ci.fleet_id=wl.fleet_id and ci.id=wl.commercial_item_id)
  order by choice.priority limit 1
 ) resolved where w.fleet_id=p_fleet_id and w.id=p_work_order_line_id;
 insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,details)
 values(p_fleet_id,p_work_order_id,'work_order_line_priced',v_actor,jsonb_build_object('work_order_line_id',p_work_order_line_id,'previous_unit_price',v_old_price,'previous_price_source',v_old_source,'new_unit_price',(select unit_price from public.work_order_lines where fleet_id=p_fleet_id and id=p_work_order_line_id),'new_price_source',(select price_source from public.work_order_lines where fleet_id=p_fleet_id and id=p_work_order_line_id)));
end; $function$;

create or replace function private.audit_work_order_line_price_snapshot()
returns trigger language plpgsql set search_path=''
as $function$
begin
 if new.pricing_status='priced' and coalesce(auth.uid(),new.priced_by) is not null then
  insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,details)
  values(new.fleet_id,new.work_order_id,'work_order_line_priced',coalesce(auth.uid(),new.priced_by),
   jsonb_build_object('work_order_line_id',new.id,'price_list_id',new.price_list_id,'unit_price',new.unit_price,
    'currency',new.currency,'vat_rate_bps',new.vat_rate_bps,'price_includes_vat',new.price_includes_vat,'price_source',new.price_source));
 end if;
 return new;
end; $function$;
revoke all on function private.audit_work_order_line_price_snapshot() from public,anon,authenticated;
create trigger work_order_line_price_snapshot_audit after insert on public.work_order_lines for each row execute function private.audit_work_order_line_price_snapshot();
commit;