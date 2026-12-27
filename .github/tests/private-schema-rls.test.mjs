import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const migration = readFileSync(
  new URL('../../supabase/migrations/20261227174840_harden_private_customer_idempotency_rls.sql', import.meta.url),
  'utf8'
);

test('private customer idempotency ledger enables RLS and denies direct application-role access', () => {
  assert.match(migration, /alter\s+table\s+private\.customer_write_idempotency\s+enable\s+row\s+level\s+security/i);
  assert.match(migration, /revoke\s+all\s+on\s+table\s+private\.customer_write_idempotency\s+from\s+public\s*,\s*anon\s*,\s*authenticated/i);
  assert.doesNotMatch(migration, /create\s+policy\s+.*customer_write_idempotency/i);
  assert.doesNotMatch(migration, /force\s+row\s+level\s+security/i);
});
