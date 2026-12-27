import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const migration = readFileSync(
  new URL('../../supabase/migrations/20261227180000_revoke_legacy_delivery_proof_rpc.sql', import.meta.url),
  'utf8'
);

test('legacy delivery-proof wrapper is not executable by authenticated clients', () => {
  assert.match(
    migration,
    /revoke\s+execute\s+on\s+function\s+public\.complete_delivery_document\s*\(\s*uuid\s*,\s*uuid\s*,\s*uuid\s*,\s*uuid\s*,\s*text\s*,\s*text\s*,\s*text\[\]\s*,\s*numeric\s*,\s*numeric\s*,\s*text\s*,\s*text\s*,\s*numeric\s*,\s*numeric\s*,\s*numeric\s*\)\s*from\s+authenticated/i
  );
  assert.doesNotMatch(migration, /grant\s+execute\s+on\s+function\s+public\.complete_delivery_document/i);
  assert.doesNotMatch(migration, /revoke\s+execute\s+on\s+function\s+public\.complete_delivery_document\s*\([^)]*bigint/i);
});
