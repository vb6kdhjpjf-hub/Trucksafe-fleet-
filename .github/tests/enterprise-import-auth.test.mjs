import test from "node:test";
import assert from "node:assert/strict";
import {
  authenticateEnterpriseImportRequest,
  authorizeEnterpriseImportFleetOwner
} from "../../lib/enterprise-import-auth.mjs";

const userId = "00000000-0000-4000-8000-000000000001";
const fleetId = "00000000-0000-4000-8000-000000000002";
const env = {
  NEXT_PUBLIC_SUPABASE_URL: "https://example.supabase.co",
  NEXT_PUBLIC_SUPABASE_ANON_KEY: "public-test-key"
};

test("rejects missing and malformed bearer credentials before client creation", async () => {
  let created = false;
  const createSupabaseClient = () => { created = true; throw new Error("must not create client"); };
  const missing = await authenticateEnterpriseImportRequest(new Request("https://app.test/api"), { env, createSupabaseClient });
  const malformed = await authenticateEnterpriseImportRequest(new Request("https://app.test/api", {
    headers: { authorization: "Basic abc" }
  }), { env, createSupabaseClient });
  const oversized = await authenticateEnterpriseImportRequest(new Request("https://app.test/api", {
    headers: { authorization: "Bearer " + "x".repeat(8193) }
  }), { env, createSupabaseClient });
  assert.equal(missing.code, "unauthenticated");
  assert.equal(malformed.code, "unauthenticated");
  assert.equal(oversized.code, "unauthenticated");
  assert.equal(created, false);
});

test("fails closed when Supabase server configuration is absent", async () => {
  const result = await authenticateEnterpriseImportRequest(new Request("https://app.test/api", {
    headers: { authorization: "Bearer signed.jwt.token" }
  }), { env: {}, createSupabaseClient: () => { throw new Error("must not create client"); } });
  assert.equal(result.code, "supabase_not_configured");
  assert.equal(result.status, 503);
});

test("validates the bearer token with Auth and creates a request-scoped RLS client", async () => {
  let received;
  const supabase = { auth: { getUser: async token => ({ data: { user: { id: userId } }, error: null }) } };
  const result = await authenticateEnterpriseImportRequest(new Request("https://app.test/api", {
    headers: { authorization: "Bearer signed.jwt.token" }
  }), {
    env,
    createSupabaseClient: (...args) => { received = args; return supabase; }
  });
  assert.equal(result.ok, true);
  assert.equal(result.userId, userId);
  assert.equal(result.supabase, supabase);
  assert.equal(received[0], env.NEXT_PUBLIC_SUPABASE_URL);
  assert.equal(received[1], env.NEXT_PUBLIC_SUPABASE_ANON_KEY);
  assert.equal(received[2].auth.persistSession, false);
  assert.equal(received[2].global.headers.Authorization, "Bearer signed.jwt.token");
});

test("prefers the Supabase publishable key when configured", async () => {
  let receivedKey;
  const result = await authenticateEnterpriseImportRequest(new Request("https://app.test/api", {
    headers: { authorization: "Bearer signed.jwt.token" }
  }), {
    env: { ...env, NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY: "sb_publishable_test" },
    createSupabaseClient: (_url, key) => {
      receivedKey = key;
      return { auth: { getUser: async () => ({ data: { user: { id: userId } }, error: null }) } };
    }
  });
  assert.equal(result.ok, true);
  assert.equal(receivedKey, "sb_publishable_test");
});

test("fails closed when Auth or client initialization throws", async () => {
  const request = new Request("https://app.test/api", {
    headers: { authorization: "Bearer signed.jwt.token" }
  });
  const clientFailure = await authenticateEnterpriseImportRequest(request, {
    env, createSupabaseClient: () => { throw new Error("private details"); }
  });
  const authFailure = await authenticateEnterpriseImportRequest(request, {
    env, createSupabaseClient: () => ({ auth: { getUser: async () => { throw new Error("private details"); } } })
  });
  assert.equal(clientFailure.code, "auth_service_unavailable");
  assert.equal(clientFailure.status, 503);
  assert.equal(authFailure.code, "auth_service_unavailable");
  assert.equal(authFailure.status, 503);
});

test("rejects an invalid or unverified Auth identity", async () => {
  const result = await authenticateEnterpriseImportRequest(new Request("https://app.test/api", {
    headers: { authorization: "Bearer invalid.jwt" }
  }), {
    env,
    createSupabaseClient: () => ({ auth: { getUser: async () => ({ data: { user: { id: "not-a-uuid" } }, error: null }) } })
  });
  assert.equal(result.code, "unauthenticated");
  assert.equal(result.status, 401);
});

function membershipClient({ data, error = null }) {
  const calls = [];
  const query = {
    select(columns) { calls.push(["select", columns]); return this; },
    eq(column, value) { calls.push(["eq", column, value]); return this; },
    maybeSingle: async () => ({ data, error })
  };
  return { client: { from(table) { calls.push(["from", table]); return query; } }, calls };
}

test("authorizes only an owner membership for the selected fleet", async () => {
  const { client, calls } = membershipClient({ data: { fleet_id: fleetId, role: "owner" } });
  const result = await authorizeEnterpriseImportFleetOwner(client, userId, fleetId);
  assert.deepEqual(result, { ok: true, fleetId });
  assert.deepEqual(calls, [
    ["from", "fleet_members"],
    ["select", "fleet_id,role"],
    ["eq", "user_id", userId],
    ["eq", "fleet_id", fleetId]
  ]);
});

test("blocks managers and other fleet roles from enterprise migration", async () => {
  const { client } = membershipClient({ data: { fleet_id: fleetId, role: "fleet_manager" } });
  const result = await authorizeEnterpriseImportFleetOwner(client, userId, fleetId);
  assert.equal(result.code, "migration_permission_required");
  assert.equal(result.status, 403);
});

test("does not reveal or authorize a fleet without a matching membership", async () => {
  const { client } = membershipClient({ data: null });
  const result = await authorizeEnterpriseImportFleetOwner(client, userId, fleetId);
  assert.equal(result.code, "fleet_not_found");
  assert.equal(result.status, 404);
});

test("fails closed when membership lookup throws", async () => {
  const broken = { from() { throw new Error("private database details"); } };
  const result = await authorizeEnterpriseImportFleetOwner(broken, userId, fleetId);
  assert.equal(result.code, "membership_lookup_failed");
  assert.equal(result.status, 503);
});

test("fails closed on malformed fleet selectors and membership lookup errors", async () => {
  const { client } = membershipClient({ data: null });
  assert.equal((await authorizeEnterpriseImportFleetOwner(client, userId, "bad-id")).code, "invalid_fleet_selection");
  const broken = membershipClient({ data: null, error: new Error("database details must not leak") });
  const result = await authorizeEnterpriseImportFleetOwner(broken.client, userId, fleetId);
  assert.equal(result.code, "membership_lookup_failed");
  assert.equal(result.status, 503);
});
