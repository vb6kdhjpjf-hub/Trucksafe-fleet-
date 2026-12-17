-- Damaged and rejected cargo must remain an explicit delivery exception.
-- Enforce this in the database even when the planned quantity is fully accounted for.
begin;

do $migration$
declare
  v_definition text;
  v_old text := E'if v_delivered+v_damaged+v_rejected<v_line.planned_quantity\n   or v_accepted+v_returned<v_delivered then\n   v_has_shortage:=true;\n  end if;';
  v_new text := E'if v_delivered+v_damaged+v_rejected<v_line.planned_quantity\n   or v_accepted+v_returned<v_delivered\n   or v_damaged>0 or v_rejected>0 then\n   v_has_shortage:=true;\n  end if;';
begin
  select pg_get_functiondef('public.record_shipment_stop_result(uuid,uuid,uuid,uuid,jsonb,text)'::regprocedure)
    into v_definition;
  if v_definition is null or position(v_old in v_definition)=0 then
    raise exception 'Expected delivery exception classification clause was not found; refusing to patch an unexpected function definition';
  end if;
  execute replace(v_definition,v_old,v_new);
end;
$migration$;

commit;
