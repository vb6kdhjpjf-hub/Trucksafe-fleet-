-- Future application functions in public must be explicitly granted to API roles.
-- This changes defaults for objects created by postgres after this migration only;
-- existing RPC privileges and Supabase-managed supabase_admin defaults are untouched.
begin;

alter default privileges for role postgres in schema public
  revoke all on functions from anon, authenticated, service_role;

alter default privileges for role postgres
  revoke execute on functions from public;

commit;
