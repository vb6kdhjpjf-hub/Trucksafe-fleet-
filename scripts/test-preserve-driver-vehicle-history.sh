#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

# This fixture drops public.drivers and public.vehicles. Require an explicit
# disposable-database opt-in and the local CI service endpoint before any DDL.
if [[ "${TRUCKSAFE_DISPOSABLE_PG:-}" != "1" ]]; then
  echo "Refusing destructive fixture: set TRUCKSAFE_DISPOSABLE_PG=1 only for an isolated disposable PostgreSQL database." >&2
  exit 64
fi
case "$PGHOST" in
  127.0.0.1|localhost) ;;
  *) echo "Refusing destructive fixture: PGHOST must be localhost or 127.0.0.1 (got $PGHOST)." >&2; exit 64 ;;
esac
if [[ "$(psql -X -q -v ON_ERROR_STOP=1 -At -c 'select current_database()')" != "postgres" ]]; then
  echo "Refusing destructive fixture: expected the disposable postgres database." >&2
  exit 64
fi

migration="supabase/migrations/20261229250000_preserve_driver_vehicle_history.sql"
test -f "$migration"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN
    CREATE ROLE service_role NOLOGIN;
  END IF;
END;
$roles$;

DROP TABLE IF EXISTS public.drivers CASCADE;
DROP TABLE IF EXISTS public.vehicles CASCADE;
CREATE TABLE public.drivers (id bigint generated always as identity primary key, full_name text not null);
CREATE TABLE public.vehicles (id bigint generated always as identity primary key, registration_number text not null);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.drivers, public.vehicles TO authenticated;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.drivers, public.vehicles TO service_role;
SQL

psql -X -v ON_ERROR_STOP=1 -f "$migration"
psql -X -v ON_ERROR_STOP=1 -f "$migration"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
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
  IF NOT has_table_privilege('service_role','public.drivers','DELETE')
     OR NOT has_table_privilege('service_role','public.vehicles','DELETE') THEN
    RAISE EXCEPTION 'Migration unexpectedly removed service_role DELETE privilege';
  END IF;
END;
$assert$;
SELECT 'PASS: authenticated users cannot physically delete drivers or vehicles; other privileges are preserved.' AS result;
SQL
