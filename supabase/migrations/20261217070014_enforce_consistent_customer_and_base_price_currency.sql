-- Prevent mixed-currency order lines by requiring customer lists to use the fleet default base currency.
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
 if v_list.list_kind='customer' and exists(select 1 from public.price_lists b where b.fleet_id=p_fleet_id and b.list_kind='base' and b.is_default and b.status='active' and b.currency<>v_list.currency) then raise exception 'Customer price-list currency must match the fleet default base currency'; end if;
 if v_list.list_kind='base' and v_list.is_default and exists(select 1 from public.customers c join public.price_lists cp on cp.fleet_id=c.fleet_id and cp.id=c.default_price_list_id where c.fleet_id=p_fleet_id and cp.status='active' and cp.currency<>v_list.currency) then raise exception 'Default base currency must match every assigned active customer price list'; end if;
 if v_list.list_kind='base' and v_list.is_default then
  select array_agg(id) into v_previous from public.price_lists where fleet_id=p_fleet_id and list_kind='base' and is_default and status='active' and id<>p_price_list_id;
  update public.price_lists set is_default=false,updated_at=now() where fleet_id=p_fleet_id and list_kind='base' and is_default and status='active' and id<>p_price_list_id;
 end if;
 update public.price_lists set status='active',updated_at=now() where fleet_id=p_fleet_id and id=p_price_list_id;
 insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details) values(p_fleet_id,p_price_list_id,v_actor,'price_list_activated',jsonb_build_object('previous_default_price_list_ids',coalesce(to_jsonb(v_previous),'[]'::jsonb)));
end; $function$;
create or replace function public.assign_customer_price_list(p_fleet_id uuid,p_customer_id uuid,p_price_list_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_old_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can assign customer price lists'; end if;
 perform 1 from public.customers where fleet_id=p_fleet_id and id=p_customer_id and status='active' for update;
 if not found then raise exception 'Active customer was not found'; end if;
 if p_price_list_id is not null and not exists(select 1 from public.price_lists p where p.fleet_id=p_fleet_id and p.id=p_price_list_id and p.list_kind='customer' and p.customer_id=p_customer_id and p.status='active') then raise exception 'An active customer-specific price list for this customer is required'; end if;
 if p_price_list_id is not null and exists(select 1 from public.price_lists cp join public.price_lists b on b.fleet_id=cp.fleet_id where cp.fleet_id=p_fleet_id and cp.id=p_price_list_id and b.list_kind='base' and b.is_default and b.status='active' and b.currency<>cp.currency) then raise exception 'Customer price-list currency must match the fleet default base currency'; end if;
 select default_price_list_id into v_old_id from public.customers where fleet_id=p_fleet_id and id=p_customer_id;
 update public.customers set default_price_list_id=p_price_list_id,updated_at=now() where fleet_id=p_fleet_id and id=p_customer_id;
 if p_price_list_id is not null then
  insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details) values(p_fleet_id,p_price_list_id,v_actor,'customer_price_list_assigned',jsonb_build_object('customer_id',p_customer_id,'previous_price_list_id',v_old_id));
 elsif v_old_id is not null then
  insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details) values(p_fleet_id,v_old_id,v_actor,'customer_price_list_assigned',jsonb_build_object('customer_id',p_customer_id,'previous_price_list_id',v_old_id,'new_price_list_id',null));
 end if;
end; $function$;
commit;