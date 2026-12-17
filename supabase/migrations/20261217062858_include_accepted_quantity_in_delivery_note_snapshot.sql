-- Include the separately accepted quantity in newly issued delivery-note snapshots.
begin;

do $migration$
declare
  v_definition text;
  v_old text := '''planned_quantity'',sl.planned_quantity,''delivered_quantity'',sl.delivered_quantity,';
  v_new text := '''planned_quantity'',sl.planned_quantity,''delivered_quantity'',sl.delivered_quantity,''accepted_quantity'',sl.accepted_quantity,';
begin
  select pg_get_functiondef('public.complete_delivery_document(uuid,uuid,uuid,uuid,text,text,text[],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric)'::regprocedure)
    into v_definition;
  if v_definition is null or position(v_old in v_definition)=0 then
    raise exception 'Expected delivery note cargo snapshot was not found; refusing to patch an unexpected function definition';
  end if;
  execute replace(v_definition,v_old,v_new);
end;
$migration$;

commit;
