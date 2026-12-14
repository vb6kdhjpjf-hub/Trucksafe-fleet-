-- Test-only hardening: do not apply to Production without a separate review.
-- New public sequences created by postgres should not automatically grant
-- USAGE/SELECT/UPDATE to authenticated clients. Grant sequence access only
-- alongside a reviewed table-specific insert policy when required.
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
REVOKE ALL ON SEQUENCES FROM authenticated;
