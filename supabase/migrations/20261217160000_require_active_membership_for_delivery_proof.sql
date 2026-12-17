-- Delivery proof must require current fleet membership, even when a driver row remains assigned.
-- Use the shared active-driver predicate so removed or demoted users cannot rely on stale driver assignments.
begin;

do $migration$
declare
  v_definition text;
  v_old_auth text := ' if v_actor is null then raise exception ''Authentication required''; end if;';
  v_new_auth text := v_old_auth || E'\n if not private.is_fleet_member(p_fleet_id) then\n  raise exception ''Only an active fleet member may record delivery proof'';\n end if;';
  v_old_driver text := $old$ if not v_is_manager and not exists(
  select 1 from public.drivers d where d.id=v_shipment.assigned_driver_id and d.fleet_id=p_fleet_id and d.user_id=v_actor
 ) then raise exception 'Only the assigned driver or an authorized dispatcher may record delivery proof'; end if;$old$;
  v_new_driver text := $new$ if not v_is_manager and not private.is_active_assigned_fleet_driver(p_fleet_id,v_shipment.assigned_driver_id) then
  raise exception 'Only the assigned driver or an authorized dispatcher may record delivery proof';
 end if;$new$;
begin
  select pg_get_functiondef(
    'public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)'::regprocedure
  ) into v_definition;

  if v_definition is null
     or position(v_old_auth in v_definition)=0
     or position(v_old_driver in v_definition)=0 then
    raise exception 'Expected delivery-proof authorization blocks were not found; refusing to patch an unexpected function definition';
  end if;

  v_definition := replace(v_definition,v_old_auth,v_new_auth);
  v_definition := replace(v_definition,v_old_driver,v_new_driver);
  execute v_definition;
end;
$migration$;

commit;
