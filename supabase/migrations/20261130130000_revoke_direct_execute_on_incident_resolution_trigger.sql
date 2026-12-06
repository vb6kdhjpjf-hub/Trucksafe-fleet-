-- Trigger-only helper; keep the privilege hardening compatible with schema baselines
-- where this optional trigger function is not installed.
do $$
begin
  if to_regprocedure('private.enforce_incident_resolution()') is not null then
    execute 'revoke execute on function private.enforce_incident_resolution() from public, anon, authenticated';
  else
    raise notice 'Skipping execute revoke; function is not installed: private.enforce_incident_resolution()';
  end if;
end
$$;
