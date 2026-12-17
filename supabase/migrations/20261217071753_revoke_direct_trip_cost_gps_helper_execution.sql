begin;
revoke all on function private.trip_cost_gps_coverage_ok(uuid,uuid,timestamptz,timestamptz) from public,anon,authenticated;
commit;