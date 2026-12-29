#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS private;
DO $role$ BEGIN
  CREATE ROLE anon;
EXCEPTION WHEN duplicate_object THEN NULL;
END $role$;
DO $role$ BEGIN
  CREATE ROLE authenticated;
EXCEPTION WHEN duplicate_object THEN NULL;
END $role$;
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid $$;
CREATE OR REPLACE FUNCTION private.has_fleet_role(uuid,text[]) RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT true $$;
CREATE TABLE public.customers (
  id uuid PRIMARY KEY,
  fleet_id uuid NOT NULL,
  status text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.customer_sites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fleet_id uuid NOT NULL,
  customer_id uuid NOT NULL,
  site_name text NOT NULL,
  address text NOT NULL,
  city text,
  postal_code text,
  contact_name text,
  contact_phone text,
  delivery_instructions text,
  created_by uuid NOT NULL,
  is_active boolean NOT NULL DEFAULT true
);
CREATE TABLE public.customer_audit_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  fleet_id uuid NOT NULL,
  customer_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_id uuid NOT NULL,
  details jsonb NOT NULL DEFAULT '{}'::jsonb
);
SQL

psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261228105316_serialize_customer_site_creation_and_archive.sql

psql -X -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO public.customers(id,fleet_id,status) VALUES
 ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','cccccccc-cccc-cccc-cccc-cccccccccccc','active'),
 ('dddddddd-dddd-dddd-dddd-dddddddddddd','cccccccc-cccc-cccc-cccc-cccccccccccc','active');
SQL

# Race A: site creation already holds the parent SHARE lock. Archival must wait,
# then observe the committed active site and reject the archive.
psql -X -v ON_ERROR_STOP=1 > /tmp/customer-site-race-a.log 2>&1 <<'SQL' &
BEGIN;
SELECT id FROM public.customers
 WHERE id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
 FOR SHARE;
\\! touch /tmp/customer-site-lock-held
SELECT public.create_customer_site(
 'cccccccc-cccc-cccc-cccc-cccccccccccc',
 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
 'Concurrent site','1 Test Road'
);
SELECT pg_sleep(2);
COMMIT;
SQL
site_pid=$!
for attempt in $(seq 1 50); do test -f /tmp/customer-site-lock-held && break; sleep 0.1; done
test -f /tmp/customer-site-lock-held
if psql -X -v ON_ERROR_STOP=1 > /tmp/customer-site-race-b.log 2>&1 <<'SQL'
SELECT public.archive_customer(
 'cccccccc-cccc-cccc-cccc-cccccccccccc',
 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
);
SQL
then
  echo "FAIL: archive unexpectedly succeeded after concurrent site creation"
  wait "$site_pid"
  exit 1
fi
wait "$site_pid"
grep -q "Archive active customer sites before archiving this customer" /tmp/customer-site-race-b.log
psql -X -v ON_ERROR_STOP=1 -Atc "SELECT status='active' AND (SELECT count(*) FROM public.customer_sites WHERE customer_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb')=1 FROM public.customers WHERE id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'" | grep -qx t

# Race B: archival holds the parent UPDATE lock and commits first. Site creation
# must wait, recheck the customer state, and reject the new site.
psql -X -v ON_ERROR_STOP=1 > /tmp/customer-archive-race-a.log 2>&1 <<'SQL' &
BEGIN;
SELECT id FROM public.customers
 WHERE id='dddddddd-dddd-dddd-dddd-dddddddddddd'
 FOR UPDATE;
\\! touch /tmp/customer-archive-lock-held
SELECT public.archive_customer(
 'cccccccc-cccc-cccc-cccc-cccccccccccc',
 'dddddddd-dddd-dddd-dddd-dddddddddddd'
);
SELECT pg_sleep(2);
COMMIT;
SQL
archive_pid=$!
for attempt in $(seq 1 50); do test -f /tmp/customer-archive-lock-held && break; sleep 0.1; done
test -f /tmp/customer-archive-lock-held
if psql -X -v ON_ERROR_STOP=1 > /tmp/customer-archive-race-b.log 2>&1 <<'SQL'
SELECT public.create_customer_site(
 'cccccccc-cccc-cccc-cccc-cccccccccccc',
 'dddddddd-dddd-dddd-dddd-dddddddddddd',
 'Must reject','2 Test Road'
);
SQL
then
  echo "FAIL: site creation unexpectedly succeeded after concurrent archive"
  wait "$archive_pid"
  exit 1
fi
wait "$archive_pid"
grep -q "Customer is not active in this fleet" /tmp/customer-archive-race-b.log
psql -X -v ON_ERROR_STOP=1 -Atc "SELECT status='archived' AND (SELECT count(*) FROM public.customer_sites WHERE customer_id='dddddddd-dddd-dddd-dddd-dddddddddddd')=0 FROM public.customers WHERE id='dddddddd-dddd-dddd-dddd-dddddddddddd'" | grep -qx t

echo "Customer-site/archive two-session races passed in both lock orders."
