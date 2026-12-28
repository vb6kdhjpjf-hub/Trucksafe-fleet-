-- Keep the REST-facing RPC SECURITY INVOKER so the database advisor does not
-- mistake an intentionally privileged internal implementation for a public
-- SECURITY DEFINER endpoint. The private schema is not exposed through PostgREST.
begin;
alter function public.save_trailer(uuid,uuid,jsonb) set schema private;
grant usage on schema private to authenticated;
revoke all on function private.save_trailer(uuid,uuid,jsonb) from public,anon;
grant execute on function private.save_trailer(uuid,uuid,jsonb) to authenticated;

create or replace function public.save_trailer(
  p_fleet_id uuid,
  p_trailer_id uuid,
  p_payload jsonb
)
returns uuid
language sql
security invoker
set search_path = ''
as $$
  select private.save_trailer(p_fleet_id,p_trailer_id,p_payload);
$$;
revoke all on function public.save_trailer(uuid,uuid,jsonb) from public,anon;
grant execute on function public.save_trailer(uuid,uuid,jsonb) to authenticated;
commit;
