-- The fleet-role helper was moved into the private schema, but two
-- legacy driver-update triggers still qualified it as public.has_fleet_role.
-- Preserve each trigger's complete existing definition and only correct the
-- schema-qualified helper reference.

begin;

do $migration$
declare
  target record;
  definition text;
  updated_count integer := 0;
begin
  if to_regprocedure('private.has_fleet_role(uuid,text[])') is null then
    raise exception 'Expected private.has_fleet_role(uuid,text[]) helper is missing';
  end if;

  for target in
    select p.oid
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('guard_driver_task_update', 'guard_driver_trip_update')
      and pg_get_functiondef(p.oid) like '%public.has_fleet_role(%'
  loop
    definition := pg_get_functiondef(target.oid);
    execute replace(
      definition,
      'public.has_fleet_role(',
      'private.has_fleet_role('
    );
    updated_count := updated_count + 1;
  end loop;

  if updated_count <> 2 then
    raise exception 'Expected to repair exactly two legacy driver update guards; repaired %', updated_count;
  end if;
end
$migration$;

commit;
