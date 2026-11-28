-- Map and trip-history RPCs are invoker-scoped and rely on authenticated RLS.
-- Anonymous callers have no legitimate use for these fleet-scoped reads.
revoke execute on function public.get_active_trip_map_data(uuid) from anon;
revoke execute on function public.get_latest_trip_locations(uuid) from anon;
revoke execute on function public.get_trip_distance_summaries(uuid, uuid[]) from anon;
revoke execute on function public.get_trip_history_data(uuid, uuid[]) from anon;
