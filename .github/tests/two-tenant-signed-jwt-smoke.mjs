import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";

const PROJECT_REF = "yxxrgblpqzhnnyojbwcr";
const MARKER = "truckSafeTwoTenantSmoke202612";
const EMAIL_PREFIX = "trucksafe-two-tenant-smoke-";
const FLEET_PREFIX = "TRUCKSAFE_TWO_TENANT_SMOKE_";

function config() {
  const url = process.env.SUPABASE_TEST_URL;
  const anonKey = process.env.SUPABASE_TEST_ANON_KEY;
  const serviceRoleKey = process.env.SUPABASE_TEST_SERVICE_ROLE_KEY;
  if (!url || !anonKey || !serviceRoleKey) throw new Error("Dedicated Test Auth secrets are incomplete.");
  const parsed = new URL(url);
  assert.equal(parsed.protocol, "https:");
  assert.equal(parsed.hostname, `${PROJECT_REF}.supabase.co`, "Refusing any project other than TruckSafe Test.");
  assert.notEqual(anonKey, serviceRoleKey);
  return { url: parsed.origin, anonKey, serviceRoleKey };
}

function clients({ url, anonKey, serviceRoleKey }) {
  const admin = createClient(url, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  return { admin, anonKey, url };
}

async function listMarkedUsers(admin) {
  const found = [];
  for (let page = 1; ; page += 1) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 1000 });
    if (error) throw new Error("Could not enumerate marked Test-only smoke users.");
    const users = data?.users ?? [];
    found.push(...users.filter(user =>
      typeof user.email === "string" &&
      user.email.startsWith(EMAIL_PREFIX) &&
      user.app_metadata?.truck_safe_fixture === MARKER
    ));
    if (users.length < 1000) return found;
  }
}

async function cleanup(admin) {
  const users = await listMarkedUsers(admin);
  for (const user of users) {
    const { data: fleets, error: listError } = await admin.from("fleets")
      .select("id,name,owner_user_id").eq("owner_user_id", user.id);
    if (listError) throw new Error("Could not enumerate fleets owned by the exact marked Test user.");
    for (const fleet of fleets ?? []) {
      if (fleet.owner_user_id !== user.id || typeof fleet.name !== "string" || !fleet.name.startsWith(FLEET_PREFIX)) continue;
      const { data: deleted, error } = await admin.from("fleets").delete()
        .eq("id", fleet.id).eq("owner_user_id", user.id).eq("name", fleet.name).select("id");
      if (error || deleted?.length !== 1) throw new Error("Could not delete an exact marked two-tenant Test fleet.");
      const { data: remaining, error: verifyError } = await admin.from("fleets").select("id").eq("id", fleet.id).maybeSingle();
      if (verifyError || remaining) throw new Error("Fleet cleanup verification failed; Auth identity retained for retry.");
    }
    const { error: deleteUserError } = await admin.auth.admin.deleteUser(user.id);
    if (deleteUserError) {
      const { data: stillThere, error: lookupError } = await admin.auth.admin.getUserById(user.id);
      if (!lookupError && stillThere?.user) throw new Error("Could not delete an exact marked Test Auth user.");
    }
  }
  const remaining = await listMarkedUsers(admin);
  assert.equal(remaining.length, 0, "Marked two-tenant Test Auth users remain after cleanup.");
  return users.length;
}

async function createSignedSession(url, anonKey, user, password) {
  const authClient = createClient(url, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  const { data, error } = await authClient.auth.signInWithPassword({ email: user.email, password });
  if (error || !data?.session?.access_token) throw new Error("A disposable Test identity could not obtain a signed JWT.");
  const token = data.session.access_token;
  const { data: verified, error: verifyError } = await authClient.auth.getUser(token);
  assert.equal(verifyError, null, "Supabase Auth rejected the signed JWT.");
  assert.equal(verified.user.id, user.id, "Signed JWT resolved to an unexpected user.");
  const client = createClient(url, anonKey, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  return { authClient, client, token };
}

async function main() {
  const cfg = config();
  const { admin, anonKey, url } = clients(cfg);
  if (process.argv.includes("--cleanup-only")) {
    const count = await cleanup(admin);
    process.stdout.write(`Cleanup-only complete: removed ${count} marked two-tenant Test user(s).\\n`);
    return;
  }

  await cleanup(admin);
  const runId = randomUUID();
  const fixtures = [];
  let testError;
  try {
    for (let i = 1; i <= 2; i += 1) {
      const email = `${EMAIL_PREFIX}${runId}-${i}@example.com`;
      const password = randomBytes(36).toString("base64url");
      const { data, error } = await admin.auth.admin.createUser({
        email, password, email_confirm: true,
        app_metadata: { truck_safe_fixture: MARKER }
      });
      if (error || !data?.user?.id) throw new Error("Unable to create a marked disposable Test Auth identity.");
      fixtures.push({ user: data.user, password, fleetId: null, session: null });
    }

    for (let i = 0; i < 2; i += 1) {
      const fixture = fixtures[i];
      const { data, error } = await admin.from("fleets")
        .insert({ name: `${FLEET_PREFIX}${runId}_${i + 1}`, owner_user_id: fixture.user.id })
        .select("id,name").single();
      if (error || !data?.id) throw new Error("Unable to create the exact marked Test fleet.");
      fixture.fleetId = data.id;
    }

    for (const fixture of fixtures) {
      fixture.session = await createSignedSession(url, anonKey, fixture.user, fixture.password);
      const { data: membership, error } = await fixture.session.client.from("fleet_members")
        .select("fleet_id,role").eq("fleet_id", fixture.fleetId).eq("user_id", fixture.user.id).maybeSingle();
      assert.equal(error, null, "Signed user could not read their own fleet membership.");
      assert.equal(membership?.role, "owner", "Expected owner membership trigger to create exactly the owner role.");
    }

    const fleetIds = fixtures.map(item => item.fleetId);
    for (let i = 0; i < 2; i += 1) {
      const own = fixtures[i];
      const other = fixtures[1 - i];
      const { data: visibleFleets, error: fleetReadError } = await own.session.client.from("fleets")
        .select("id").in("id", fleetIds);
      assert.equal(fleetReadError, null, "Signed JWT fleet query failed.");
      assert.deepEqual((visibleFleets ?? []).map(row => row.id).sort(), [own.fleetId],
        "A tenant JWT saw another tenant's fleet or failed to see its own.");

      const { data: visibleMemberships, error: memberReadError } = await own.session.client.from("fleet_members")
        .select("fleet_id,user_id,role").in("fleet_id", fleetIds);
      assert.equal(memberReadError, null, "Signed JWT membership query failed.");
      assert.deepEqual((visibleMemberships ?? []).map(row => row.fleet_id).sort(), [own.fleetId],
        "A tenant JWT saw a membership belonging to another fleet.");

      const { data: directCrossRead, error: crossError } = await own.session.client.from("fleets")
        .select("id").eq("id", other.fleetId);
      assert.equal(crossError, null, "Cross-tenant denial query returned an unexpected API error.");
      assert.equal((directCrossRead ?? []).length, 0, "Cross-tenant fleet row was visible.");
    }

    process.stdout.write("PASS: two genuine Supabase Auth signed JWTs; each identity sees its own fleet and membership only; direct cross-tenant reads return zero rows.\\n");
  } catch (error) {
    testError = error;
  } finally {
    for (const fixture of fixtures) {
      await fixture.session?.authClient.auth.signOut({ scope: "global" }).catch(() => {});
    }
    try {
      const removed = await cleanup(admin);
      process.stdout.write(`Cleanup verified: removed ${removed} marked temporary Auth user(s); no marked fixtures remain.\\n`);
    } catch (cleanupError) {
      throw new Error("CRITICAL: scoped Test fixture cleanup failed; marked identities are retained for safe retry.", { cause: cleanupError });
    }
  }
  if (testError) throw testError;
}

main().catch(error => {
  process.stderr.write(`Two-tenant signed-JWT Test failed: ${error.message}\\n`);
  process.exitCode = 1;
});
