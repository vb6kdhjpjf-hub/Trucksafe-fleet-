-- Reconcile trip-cost allocations to the exact recorded amount using largest-remainder cent distribution.
begin;
do $patch$
declare
 v_definition text;
 v_updated text;
 v_old text;
 v_new text;
begin
 v_definition:=pg_get_functiondef('public.allocate_trip_cost_by_route_distance(uuid,uuid)'::regprocedure);
 if position('remaining_cents' in v_definition)>0 then
  return;
 end if;
 v_old:=
 E' rounded as (\n'
 || E'  select ck.customer_id,ck.allocated_km,t.total_km,round(v_cost.amount*ck.allocated_km/nullif(t.total_km,0),2) rounded_amount,\n'
 || E'   row_number() over(order by ck.allocated_km desc,ck.customer_id) rn,sum(round(v_cost.amount*ck.allocated_km/nullif(t.total_km,0),2)) over() rounded_total\n'
 || E'  from customer_km ck cross join totals t\n'
 || E' )\n'
 || E' insert into public.trip_cost_allocations(fleet_id,cost_entry_id,trip_id,customer_id,amount,allocated_distance_km,details,created_by)\n'
 || E' select p_fleet_id,v_cost.id,v_trip.id,r.customer_id,case when r.rn=1 then r.rounded_amount+(v_cost.amount-r.rounded_total) else r.rounded_amount end,\n'
 || E'  round(r.allocated_km,3),jsonb_build_object(''basis'',''GPS distance weighted by remaining planned cargo weight'',''allocated_distance_km'',round(r.allocated_km,3),''total_allocated_distance_km'',round(r.total_km,3)),v_actor\n'
 || E' from rounded r where r.allocated_km>0 and r.total_km>0 and (case when r.rn=1 then r.rounded_amount+(v_cost.amount-r.rounded_total) else r.rounded_amount end)>0;';
 v_new:=
 E' base_allocations as (\n'
 || E'  select ck.customer_id,ck.allocated_km,t.total_km,\n'
 || E'   floor(v_cost.amount*100*ck.allocated_km/nullif(t.total_km,0))::bigint base_cents,\n'
 || E'   (v_cost.amount*100*ck.allocated_km/nullif(t.total_km,0))-floor(v_cost.amount*100*ck.allocated_km/nullif(t.total_km,0)) fractional_cents\n'
 || E'  from customer_km ck cross join totals t\n'
 || E' ),\n'
 || E' ranked_allocations as (\n'
 || E'  select ba.*,(v_cost.amount*100-sum(base_cents) over())::bigint remaining_cents,\n'
 || E'   row_number() over(order by fractional_cents desc,allocated_km desc,customer_id) rn\n'
 || E'  from base_allocations ba\n'
 || E' ),\n'
 || E' rounded as (\n'
 || E'  select customer_id,allocated_km,total_km,\n'
 || E'   (base_cents+case when rn<=remaining_cents then 1 else 0 end)::numeric/100 allocated_amount\n'
 || E'  from ranked_allocations\n'
 || E' )\n'
 || E' insert into public.trip_cost_allocations(fleet_id,cost_entry_id,trip_id,customer_id,amount,allocated_distance_km,details,created_by)\n'
 || E' select p_fleet_id,v_cost.id,v_trip.id,r.customer_id,r.allocated_amount,\n'
 || E'  round(r.allocated_km,3),jsonb_build_object(''basis'',''GPS distance weighted by remaining planned cargo weight'',''allocated_distance_km'',round(r.allocated_km,3),''total_allocated_distance_km'',round(r.total_km,3)),v_actor\n'
 || E' from rounded r where r.allocated_km>0 and r.total_km>0 and r.allocated_amount>0;';
 if position(v_old in v_definition)=0 then
  raise exception 'Could not locate the original trip-cost rounding block';
 end if;
 v_updated:=replace(v_definition,v_old,v_new);
 if v_updated=v_definition then
  raise exception 'Could not replace the trip-cost rounding block';
 end if;
 execute v_updated;
end;
$patch$;
commit;
