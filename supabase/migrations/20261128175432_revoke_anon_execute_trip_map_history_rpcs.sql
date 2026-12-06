-- Map and trip-history RPCs are invoker-scoped and rely on authenticated RLS.
-- Anonymous callers have no legitimate use for these fleet-scoped reads.
-- Keep this hardening migration compatible with schema baselines where an
-- optional RPC has not been installed: a missing function cannot be executed.
do $$
declare
  function_signature text;
  target_functions text[] := array[
    'public.get_active_trip_map_data(uuid)',
    'public.get_latest_trip_locations(uuid)',
    'public.get_trip_distance_summaries(uuid, uuid[])',
    'public.get_trip_history_data(uuid, uuid[])'
  ];
begin
  foreach function_signature in array target_functions loop
    if to_regprocedure(function_signature) is not null then
      execute format(
        'revoke execute on function %s from anon',
        to_regprocedure(function_signature)
      );
    else
      raise notice 'Skipping anon execute revoke; function is not installed: %', function_signature;
    end if;
  end loop;
end
$$;
