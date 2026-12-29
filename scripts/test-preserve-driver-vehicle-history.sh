#!/usr/bin/env bash
set -euo pipefail

migration="supabase/migrations/20261229250000_preserve_driver_vehicle_history.sql"
test -f "$migration"

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
END;
$roles$;

DROP TABLE IF EXISTS public.drivers CASCADE;
DROP TABLE IF EXISTS public.vehicles CASCADE;
CREATE TABLE public.drivers (id bigint generated always as identity primary key, full_name text not null);
CREATE TABLE public.vehicles (id bigint generated always as identity primary key, registration_number text not null);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.drivers, public.vehicles TO authenticated;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;
SQL

psql -v ON_ERROR_STOP=1 -f "$migration"

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $assert$
BEGIN
  IF has_table_privilege('authenticated','public.drivers','DELETE')
     OR has_table_privilege('authenticated','public.vehicles','DELETE') THEN
    RAISE EXCEPTION 'Authenticated role still has direct DELETE on drivers or vehicles';
  END IF;
  IF NOT has_table_privilege('authenticated','public.drivers','SELECT')
     OR NOT has_table_privilege('authenticated','public.drivers','INSERT')
     OR NOT has_table_privilege('authenticated','public.drivers','UPDATE')
     OR NOT has_table_privilege('authenticated','public.vehicles','SELECT')
     OR NOT has_table_privilege('authenticated','public.vehicles','INSERT')
     OR NOT has_table_privilege('authenticated','public.vehicles','UPDATE') THEN
    RAISE EXCEPTION 'Migration unexpectedly changed non-DELETE table privileges';
  END IF;
  IF NOT has_table_privilege('postgres','public.drivers','DELETE')
     OR NOT has_table_privilege('postgres','public.vehicles','DELETE') THEN
    RAISE EXCEPTION 'Migration unexpectedly removed database-owner DELETE privilege';
  END IF;
END;
$assert$;
SELECT 'PASS: authenticated users cannot physically delete drivers or vehicles; other privileges are preserved.' AS result;
SQL
