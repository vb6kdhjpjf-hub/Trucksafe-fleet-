begin;
create or replace function public.create_direct_trip_cost_entry(
 p_fleet_id uuid,p_trip_id uuid,p_shipment_id uuid,p_category text,p_amount numeric,p_description text,p_reason text
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_cost_entry_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can record direct shipment expenses'; end if;
 v_cost_entry_id:=public.create_trip_cost_entry(p_fleet_id,p_trip_id,p_category,p_amount,p_description);
 perform public.allocate_trip_cost_direct_to_shipment(p_fleet_id,v_cost_entry_id,p_shipment_id,p_reason);
 return v_cost_entry_id;
end;
$function$;
revoke all on function public.create_direct_trip_cost_entry(uuid,uuid,uuid,text,numeric,text,text) from public,anon;
grant execute on function public.create_direct_trip_cost_entry(uuid,uuid,uuid,text,numeric,text,text) to authenticated;
commit;