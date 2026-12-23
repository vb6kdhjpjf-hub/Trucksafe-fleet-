import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import { resolveFleetApiAccess } from "../../lib/fleet-api-access.mjs";
import { POST as ptvProfilePost } from "../../app/api/ptv-profile-check/route.js";
import { POST as ptvRoutingPost } from "../../app/api/ptv-routing-check/route.js";
import { POST as truckRoutePost } from "../../app/api/truck-route/route.js";
import {
  FIXTURE_EMAIL_PREFIX,
  FIXTURE_FLEET_PREFIX,
  FIXTURE_MARKER,
  isTruckSafeFixtureUser
} from "./live-auth-fixture-utils.mjs";

const TEST_PROJECT_REF = "yxxrgblpqzhnnyojbwcr";
const PAGE_SIZE = 1000;

// Prior failed Test-only CI runs left two exact immutable artifacts: one
// delivery proof and one customer-created audit event. Their retention rules
// intentionally block fleet cascades, so preserve only these allowlisted
// fixtures rather than disabling immutability or deleting audit evidence.
const RETAINED_LEGACY_PROOF_FIXTURE = Object.freeze({
  runId: "cd14e032-4945-4f3e-8850-2611f3e272cc",
  fleetId: "e773391e-bf75-47d1-b487-bdf2c89151ee",
  fleetName: "TRUCKSAFE_CI_FIXTURE_cd14e032-4945-4f3e-8850-2611f3e272cc",
  ownerUserId: "1f665508-748e-4984-835e-28a22e5d85a6",
  driverUserId: "6f20f22b-eb91-4343-a627-2245c97b43b2",
  driverId: "a527a29a-a809-4e8c-8e80-15de79dd52d7",
  shipmentId: "cf140548-399d-489f-a3bf-7867a66acdf1",
  stopId: "a4f3ae70-0cd0-44cd-837d-ebd4f763f542",
  proofId: "e9d50660-d36d-41d3-8ed4-180573227607",
  eventKey: "d142d489-86c7-492b-86d5-67a210a72179",
  signaturePath: "e773391e-bf75-47d1-b487-bdf2c89151ee/cf140548-399d-489f-a3bf-7867a66acdf1/a4f3ae70-0cd0-44cd-837d-ebd4f763f542/cd14e032-4945-4f3e-8850-2611f3e272cc-signature.png",
  photoPath: "e773391e-bf75-47d1-b487-bdf2c89151ee/cf140548-399d-489f-a3bf-7867a66acdf1/a4f3ae70-0cd0-44cd-837d-ebd4f763f542/cd14e032-4945-4f3e-8850-2611f3e272cc-photo.png"
});
// A failed customer-master browser fixture wrote an immutable customer_created
// audit event. Preserve this exact fleet/customer as an audit artifact; future
// browser fixtures use a service-role-only customer row with explicit cleanup.
const RETAINED_CUSTOMER_AUDIT_FIXTURE = Object.freeze({
  runId: "6bb38fd2-3df7-4654-bcdc-e35f2e7be2d3",
  fleetId: "c36cb952-008e-40fa-b6b5-7d39e3ed8c7b",
  fleetName: "TRUCKSAFE_CI_FIXTURE_6bb38fd2-3df7-4654-bcdc-e35f2e7be2d3",
  ownerUserId: "25209c5b-51bf-43df-9f33-2ccd3dfa50e5",
  customerId: "ebcb8376-a33a-44c3-aecd-be9d2ebe16b6",
  customerCode: "CI-BROWSER-6bb38fd2-3df",
  customerName: "Synthetic delivery-proof customer",
  auditEventId: 153
});
const RETAINED_LEGACY_FIXTURE_ROLES = [
  "ambiguous", "dispatcher", "driver", "fleet_manager", "owner", "safety_manager", "unassigned"
];

function readConfig() {
  const url = process.env.SUPABASE_TEST_URL;
  const anonKey = process.env.SUPABASE_TEST_ANON_KEY;
  const serviceRoleKey = process.env.SUPABASE_TEST_SERVICE_ROLE_KEY;
  if (!url || !anonKey || !serviceRoleKey) {
    throw new Error("Live Auth integration requires all three dedicated Test secrets.");
  }
  const parsed = new URL(url);
  if (parsed.protocol !== "https:" || parsed.hostname !== `${TEST_PROJECT_REF}.supabase.co`) {
    throw new Error("Refusing live Auth integration: URL is not the exact dedicated Test project host.");
  }
  if (anonKey === serviceRoleKey) {
    throw new Error("Refusing live Auth integration: public and server-side keys must be different.");
  }
  return { url: parsed.origin, anonKey, serviceRoleKey };
}

function createAdminClient(url, serviceRoleKey) {
  return createClient(url, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
}

async function listMarkedFixtureUsers(admin) {
  const matches = [];
  for (let page = 1; ; page += 1) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: PAGE_SIZE });
    if (error) throw new Error("Unable to enumerate Test Auth users for safe fixture cleanup.");
    const users = data?.users ?? [];
    matches.push(...users.filter(isTruckSafeFixtureUser));
    if (users.length < PAGE_SIZE) break;
  }
  return matches;
}

async function identifyRetainedImmutableTestFixtures(admin, users) {
  const retainedUserIds = [];

  const legacySuffix = `-${RETAINED_LEGACY_PROOF_FIXTURE.runId}@example.com`;
  const legacyUsers = users.filter(user => typeof user.email === "string" && user.email.endsWith(legacySuffix));
  if (legacyUsers.length > 0) {
    const expectedEmails = new Set(RETAINED_LEGACY_FIXTURE_ROLES.map(
      role => `trucksafe-ci-${role}${legacySuffix}`
    ));
    if (legacyUsers.length < 2 || legacyUsers.length > expectedEmails.size ||
        legacyUsers.some(user => !expectedEmails.has(user.email) ||
          user.app_metadata?.trucksafe_ci_fixture !== FIXTURE_MARKER)) {
      throw new Error("Refusing to preserve a legacy Test fixture: its exact Auth identities do not match the approved immutable-proof marker.");
    }
    const owner = legacyUsers.find(user => user.email === `trucksafe-ci-owner${legacySuffix}`);
    const driver = legacyUsers.find(user => user.email === `trucksafe-ci-driver${legacySuffix}`);
    if (owner?.id !== RETAINED_LEGACY_PROOF_FIXTURE.ownerUserId ||
        driver?.id !== RETAINED_LEGACY_PROOF_FIXTURE.driverUserId) {
      throw new Error("Refusing to preserve a legacy Test fixture: owner or driver identity changed.");
    }

    const { data: fleet, error: fleetError } = await admin
      .from("fleets").select("id,name,owner_user_id")
      .eq("id", RETAINED_LEGACY_PROOF_FIXTURE.fleetId).maybeSingle();
    if (fleetError || !fleet ||
        fleet.name !== RETAINED_LEGACY_PROOF_FIXTURE.fleetName ||
        fleet.owner_user_id !== owner.id) {
      throw new Error("Refusing to preserve a legacy Test fixture: the exact marked fleet does not match.");
    }

    const { data: proof, error: proofError } = await admin
      .from("delivery_proofs")
      .select("id,fleet_id,shipment_id,stop_id,event_key,proof_status,performed_by,signature_object_path,photo_object_paths")
      .eq("id", RETAINED_LEGACY_PROOF_FIXTURE.proofId).maybeSingle();
    if (proofError || !proof ||
        proof.fleet_id !== fleet.id ||
        proof.shipment_id !== RETAINED_LEGACY_PROOF_FIXTURE.shipmentId ||
        proof.stop_id !== RETAINED_LEGACY_PROOF_FIXTURE.stopId ||
        proof.event_key !== RETAINED_LEGACY_PROOF_FIXTURE.eventKey ||
        proof.proof_status !== "signed" ||
        proof.performed_by !== driver.id ||
        proof.signature_object_path !== RETAINED_LEGACY_PROOF_FIXTURE.signaturePath ||
        JSON.stringify(proof.photo_object_paths) !== JSON.stringify([RETAINED_LEGACY_PROOF_FIXTURE.photoPath])) {
      throw new Error("Refusing to preserve a legacy Test fixture: immutable delivery-proof evidence does not match the exact allowlist.");
    }

    const { data: driverRow, error: driverError } = await admin
      .from("drivers").select("id,user_id")
      .eq("id", RETAINED_LEGACY_PROOF_FIXTURE.driverId)
      .eq("fleet_id", fleet.id).maybeSingle();
    if (driverError || !driverRow || driverRow.user_id !== driver.id) {
      throw new Error("Refusing to preserve a legacy Test fixture: the marked proof performer no longer matches its driver record.");
    }

    const { data: shipment, error: shipmentError } = await admin
      .from("shipments").select("id,fleet_id,assigned_driver_id")
      .eq("id", RETAINED_LEGACY_PROOF_FIXTURE.shipmentId).maybeSingle();
    if (shipmentError || !shipment ||
        shipment.fleet_id !== fleet.id ||
        shipment.assigned_driver_id !== RETAINED_LEGACY_PROOF_FIXTURE.driverId) {
      throw new Error("Refusing to preserve a legacy Test fixture: its shipment/driver relationship changed.");
    }

    const { data: notes, error: notesError } = await admin
      .from("delivery_notes").select("id").eq("fleet_id", fleet.id);
    if (notesError || notes?.length) {
      throw new Error("Refusing to preserve a legacy Test fixture: unexpected immutable delivery notes were found.");
    }
    retainedUserIds.push(owner.id, driver.id);
  }

  const customerSuffix = `-${RETAINED_CUSTOMER_AUDIT_FIXTURE.runId}@example.com`;
  const customerOwner = users.find(user => user.email === `trucksafe-ci-owner${customerSuffix}`);
  if (customerOwner) {
    if (customerOwner.id !== RETAINED_CUSTOMER_AUDIT_FIXTURE.ownerUserId ||
        customerOwner.app_metadata?.trucksafe_ci_fixture !== FIXTURE_MARKER) {
      throw new Error("Refusing to preserve the customer-audit Test fixture: its exact owner identity changed.");
    }
    const { data: fleet, error: fleetError } = await admin
      .from("fleets").select("id,name,owner_user_id")
      .eq("id", RETAINED_CUSTOMER_AUDIT_FIXTURE.fleetId).maybeSingle();
    if (fleetError || !fleet ||
        fleet.name !== RETAINED_CUSTOMER_AUDIT_FIXTURE.fleetName ||
        fleet.owner_user_id !== customerOwner.id) {
      throw new Error("Refusing to preserve the customer-audit Test fixture: its exact marked fleet does not match.");
    }
    const { data: customer, error: customerError } = await admin
      .from("customers").select("id,fleet_id,customer_code,display_name,created_by")
      .eq("id", RETAINED_CUSTOMER_AUDIT_FIXTURE.customerId).maybeSingle();
    if (customerError || !customer ||
        customer.fleet_id !== fleet.id ||
        customer.customer_code !== RETAINED_CUSTOMER_AUDIT_FIXTURE.customerCode ||
        customer.display_name !== RETAINED_CUSTOMER_AUDIT_FIXTURE.customerName ||
        customer.created_by !== customerOwner.id) {
      throw new Error("Refusing to preserve the customer-audit Test fixture: the exact customer record does not match.");
    }
    const { data: audit, error: auditError } = await admin
      .from("customer_audit_events").select("id,fleet_id,customer_id,event_type,actor_id")
      .eq("id", RETAINED_CUSTOMER_AUDIT_FIXTURE.auditEventId).maybeSingle();
    if (auditError || !audit ||
        audit.fleet_id !== fleet.id ||
        audit.customer_id !== customer.id ||
        audit.event_type !== "customer_created" ||
        audit.actor_id !== customerOwner.id) {
      throw new Error("Refusing to preserve the customer-audit Test fixture: the exact immutable audit event does not match.");
    }
    retainedUserIds.push(customerOwner.id);
  }

  return [...new Set(retainedUserIds)];
}
async function removeOwnedFixtureFleets(admin, users, retainedUserIds = new Set()) {
  for (const user of users) {
    const { data: fleets, error: listError } = await admin
      .from("fleets")
      .select("id,name,owner_user_id")
      .eq("owner_user_id", user.id);
    if (listError) throw new Error("Unable to identify Test fleets owned by a marked fixture user.");
    for (const fleet of (fleets ?? []).filter(row =>
      typeof row.name === "string" && row.name.startsWith(FIXTURE_FLEET_PREFIX)
    )) {
      if (fleet.owner_user_id !== user.id || !fleet.name.startsWith(FIXTURE_FLEET_PREFIX)) {
        throw new Error("Refusing cleanup: fixture fleet ownership or marker did not match exactly.");
      }
      if (fleet.id === RETAINED_LEGACY_PROOF_FIXTURE.fleetId &&
          retainedUserIds.has(RETAINED_LEGACY_PROOF_FIXTURE.ownerUserId)) {
        if (user.id !== RETAINED_LEGACY_PROOF_FIXTURE.ownerUserId ||
            fleet.name !== RETAINED_LEGACY_PROOF_FIXTURE.fleetName) {
          throw new Error("Refusing cleanup: retained immutable delivery-proof fixture ownership unexpectedly changed.");
        }
        continue;
      }
      if (fleet.id === RETAINED_CUSTOMER_AUDIT_FIXTURE.fleetId &&
          retainedUserIds.has(RETAINED_CUSTOMER_AUDIT_FIXTURE.ownerUserId)) {
        if (user.id !== RETAINED_CUSTOMER_AUDIT_FIXTURE.ownerUserId ||
            fleet.name !== RETAINED_CUSTOMER_AUDIT_FIXTURE.fleetName) {
          throw new Error("Refusing cleanup: retained immutable customer-audit fixture ownership unexpectedly changed.");
        }
        continue;
      }

      // Disposable browser-form customers are inserted by the service-role test
      // setup without an audit event and are removed explicitly before fleet
      // deletion. Never delete a customer that has immutable audit history.
      const { data: disposableCustomers, error: customerListError } = await admin
        .from("customers")
        .select("id")
        .eq("fleet_id", fleet.id)
        .like("customer_code", "CI-LIVE-AUTH-%")
        .eq("notes", "Disposable live Auth browser fixture");
      if (customerListError) {
        throw new Error("Unable to identify exact disposable live Auth customer fixtures.");
      }
      for (const customer of (disposableCustomers ?? [])) {
        const { data: auditRows, error: auditListError } = await admin
          .from("customer_audit_events")
          .select("id")
          .eq("fleet_id", fleet.id)
          .eq("customer_id", customer.id);
        if (auditListError || auditRows?.length) {
          throw new Error("Refusing cleanup of a customer with immutable audit events; its exact Test fleet must be retained.");
        }
        const { data: deletedCustomer, error: customerDeleteError } = await admin
          .from("customers")
          .delete()
          .eq("fleet_id", fleet.id)
          .eq("id", customer.id)
          .select("id");
        if (customerDeleteError || deletedCustomer?.length !== 1) {
          throw new Error("Unable to delete the exact disposable live Auth customer fixture.");
        }
      }

      const { data: deleted, error: deleteError } = await admin
        .from("fleets")
        .delete()
        .eq("id", fleet.id)
        .eq("owner_user_id", user.id)
        .eq("name", fleet.name)
        .select("id");
      if (deleteError || deleted?.length !== 1) {
        throw new Error("Unable to delete the exact marked Test fixture fleet; Auth users were retained for retry.");
      }
      const { data: remaining, error: verifyError } = await admin
        .from("fleets")
        .select("id")
        .eq("id", fleet.id)
        .maybeSingle();
      if (verifyError || remaining) {
        throw new Error("Fixture fleet cleanup verification failed; Auth users were retained for retry.");
      }
      const { data: orphanMembers, error: memberVerifyError } = await admin
        .from("fleet_members")
        .select("user_id")
        .eq("fleet_id", fleet.id);
      if (memberVerifyError || orphanMembers?.length) {
        throw new Error("Fixture membership cascade verification failed; Auth users were retained for retry.");
      }
    }
  }
}

async function cleanupMarkedFixtureUsers(admin) {
  // One exact, previously verified orphaned Storage object from a failed
  // Test-only run. Immutable proof and customer-audit fleets are allowlisted
  // separately below and are never force-deleted.
  const { error: legacyOrphanError } = await admin.storage.from("incident-photos").remove([
    "3d9dd6dd-c0ad-48cd-a5fe-fb04319dd33c/incidents/53138cdb-4170-4857-97f4-d2cb0785a654.jpg"
  ]);
  if (legacyOrphanError) {
    throw new Error("Unable to remove the exact verified orphaned Test incident-photo object.");
  }
  const users = await listMarkedFixtureUsers(admin);
  const retainedUsers = await identifyRetainedImmutableTestFixtures(admin, users);
  const retainedUserIds = new Set(retainedUsers);
  await removeOwnedFixtureFleets(admin, users, retainedUserIds);
  for (const user of users) {
    if (retainedUserIds.has(user.id)) continue;
    const { error } = await admin.auth.admin.deleteUser(user.id);
    if (error) {
      const { data: stillPresent, error: lookupError } = await admin.auth.admin.getUserById(user.id);
      if (!lookupError && stillPresent?.user) {
        throw new Error("Unable to delete a marked disposable TruckSafe Test Auth user.");
      }
    }
  }

  // Auth Admin listUsers is eventually consistent. Retry deletion of only the
  // exact, still-marked test identities before declaring cleanup complete.
  let remaining = [];
  for (let attempt = 0; attempt < 5; attempt += 1) {
    remaining = await listMarkedFixtureUsers(admin);
    const unexpected = remaining.filter(user => !retainedUserIds.has(user.id));
    if (unexpected.length === 0 && remaining.length === retainedUserIds.size) break;
    for (const user of unexpected) {
      if (!isTruckSafeFixtureUser(user)) {
        throw new Error("Refusing cleanup retry: a remaining Auth identity is not an exact TruckSafe Test fixture.");
      }
      const { error } = await admin.auth.admin.deleteUser(user.id);
      if (error) {
        const { data: stillPresent, error: lookupError } = await admin.auth.admin.getUserById(user.id);
        if (!lookupError && stillPresent?.user) {
          throw new Error("Unable to retry deletion of a marked disposable TruckSafe Test Auth user.");
        }
      }
    }
    if (attempt < 4) {
      await new Promise(resolve => setTimeout(resolve, 500 * (attempt + 1)));
    }
  }
  remaining = await listMarkedFixtureUsers(admin);
  const unexpected = remaining.filter(user => !retainedUserIds.has(user.id));
  if (unexpected.length !== 0 || remaining.length !== retainedUserIds.size) {
    throw new Error("Post-cleanup assertion failed: unexpected marked disposable Test Auth users remain.");
  }
  if (retainedUserIds.size) {
    process.stdout.write("Retained only the exact allowlisted immutable Test fixtures (delivery-proof owner/driver and customer-audit owner); all other marked fixtures were cleaned.\\n");
  }
  return users.length - retainedUserIds.size;
}
async function createFixtureUser(admin, email, password) {
  const { data, error } = await admin.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
    app_metadata: { trucksafe_ci_fixture: FIXTURE_MARKER }
  });
  if (error || !data?.user?.id) {
    const details = [
      error?.status ? `status=${error.status}` : null,
      error?.code ? `code=${String(error.code).slice(0, 80)}` : null,
      error?.message ? `message=${String(error.message).replace(/[\\r\\n]+/g, " ").slice(0, 240)}` : null
    ].filter(Boolean).join("; ");
    throw new Error(`Unable to create a disposable marked Test Auth fixture user${details ? ` (${details})` : ""}.`);
  }
  return data.user;
}

async function waitForTestTurnstileToken(page, role) {
  await page.waitForFunction(() => {
    const field = document.querySelector('[name="cf-turnstile-response"]');
    return field && field.value === "XXXX.DUMMY.TOKEN.XXXX";
  }, null, { timeout: 20000 }).catch(() => {
    throw new Error(role + " browser did not receive the expected Cloudflare Turnstile test token.");
  });
}

async function signInFixtureUser(url, anonKey, user, password) {
  const client = createClient(url, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  // Cloudflare's documented always-pass Turnstile test token; this runner targets only the isolated Test Auth project.
  const { data, error } = await client.auth.signInWithPassword({ email: user.email, password, options: { captchaToken: "XXXX.DUMMY.TOKEN.XXXX" } });
  if (error || !data?.session?.access_token) {
    throw new Error("Disposable Test user could not obtain a signed Supabase Auth session.");
  }
  const token = data.session.access_token;
  const { data: verified, error: verifyError } = await client.auth.getUser(token);
  if (verifyError || verified?.user?.id !== user.id) {
    throw new Error("Supabase Auth did not validate the signed Test access token as the created user.");
  }
  const apiClient = createClient(url, anonKey, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  return { client: apiClient, authClient: client, token };
}

async function signInRetainedLegacyProofUsers(url, anonKey, admin) {
  const legacyUsers = [];
  for (const [userId, expectedEmail] of [
    [RETAINED_LEGACY_PROOF_FIXTURE.ownerUserId,
      `trucksafe-ci-owner-${RETAINED_LEGACY_PROOF_FIXTURE.runId}@example.com`],
    [RETAINED_LEGACY_PROOF_FIXTURE.driverUserId,
      `trucksafe-ci-driver-${RETAINED_LEGACY_PROOF_FIXTURE.runId}@example.com`]
  ]) {
    const { data, error } = await admin.auth.admin.getUserById(userId);
    if (error || !data?.user ||
        data.user.email !== expectedEmail ||
        data.user.app_metadata?.trucksafe_ci_fixture !== FIXTURE_MARKER) {
      throw new Error("The retained immutable-proof Test identities could not be verified.");
    }
    const password = randomBytes(36).toString("base64url");
    const { data: updated, error: passwordError } = await admin.auth.admin.updateUserById(userId, { password });
    if (passwordError || !updated?.user || updated.user.id !== userId) {
      throw new Error("Unable to rotate credentials for the retained Test-only immutable-proof identity.");
    }
    const session = await signInFixtureUser(url, anonKey, updated.user, password);
    legacyUsers.push({ user: updated.user, session });
  }
  return {
    owner: legacyUsers.find(item => item.user.id === RETAINED_LEGACY_PROOF_FIXTURE.ownerUserId).session,
    driver: legacyUsers.find(item => item.user.id === RETAINED_LEGACY_PROOF_FIXTURE.driverUserId).session
  };
}

async function ensureRetainedLegacyProofObjects({ admin, ownerSession, driverSession }) {
  const bucket = "delivery-proof-private";
  const folder = [
    RETAINED_LEGACY_PROOF_FIXTURE.fleetId,
    RETAINED_LEGACY_PROOF_FIXTURE.shipmentId,
    RETAINED_LEGACY_PROOF_FIXTURE.stopId
  ].join("/");
  const { data: items, error: listError } = await admin.storage
    .from(bucket).list(folder, { limit: 50 });
  if (listError) {
    throw new Error("Unable to inspect the exact retained Test proof folder before recovery.");
  }
  const existingNames = new Set((items ?? []).map(item => item.name));
  const proofEntries = [
    {
      path: RETAINED_LEGACY_PROOF_FIXTURE.signaturePath,
      filename: RETAINED_LEGACY_PROOF_FIXTURE.signaturePath.split("/").at(-1),
      uploader: driverSession
    },
    {
      path: RETAINED_LEGACY_PROOF_FIXTURE.photoPath,
      filename: RETAINED_LEGACY_PROOF_FIXTURE.photoPath.split("/").at(-1),
      uploader: ownerSession
    }
  ];
  const existingPaths = proofEntries
    .filter(entry => existingNames.has(entry.filename))
    .map(entry => entry.path);

  // These are exclusively synthetic CI files. A prior service-role recovery
  // left owner_id NULL, which made delete-denial assertions inconclusive.
  // Re-create only these two allowlisted objects through the original signed
  // uploader identities: driver owns the signature, fleet owner owns the photo.
  if (existingPaths.length) {
    const { data: removed, error: removeError } = await admin.storage
      .from(bucket).remove(existingPaths);
    if (removeError || removed?.length !== existingPaths.length) {
      throw new Error("Unable to replace the exact retained synthetic proof files with correctly owned Test uploads.");
    }
  }

  const bytes = Buffer.from("TruckSafe synthetic delivery proof image fixture");
  for (const entry of proofEntries) {
    const { error } = await entry.uploader.client.storage.from(bucket).upload(entry.path, bytes, {
      contentType: "image/png",
      upsert: false
    });
    if (error) {
      throw new Error("Unable to re-upload the exact synthetic proof file through its original Test identity: " + error.message);
    }
  }
}
async function assertRetainedLegacyProofStorageAccess({ ownerSession, driverSession, admin }) {
  const bucket = "delivery-proof-private";
  const proofPaths = [
    RETAINED_LEGACY_PROOF_FIXTURE.signaturePath,
    RETAINED_LEGACY_PROOF_FIXTURE.photoPath
  ];
  await ensureRetainedLegacyProofObjects({ admin, ownerSession, driverSession });
  for (const [role, session] of [["owner", ownerSession], ["assigned driver", driverSession]]) {
    for (const path of proofPaths) {
      const { data, error } = await session.client.storage.from(bucket).createSignedUrl(path, 60);
      if (error || !data?.signedUrl) {
        throw new Error(`The retained ${role} could not read its fleet's immutable delivery-proof object.`);
      }
    }
  }

  const immutableDeleteAttempts = [
    ["assigned driver", driverSession, RETAINED_LEGACY_PROOF_FIXTURE.signaturePath],
    ["fleet owner", ownerSession, RETAINED_LEGACY_PROOF_FIXTURE.photoPath],
    ["fleet owner cross-user", ownerSession, RETAINED_LEGACY_PROOF_FIXTURE.signaturePath],
    ["assigned driver cross-user", driverSession, RETAINED_LEGACY_PROOF_FIXTURE.photoPath]
  ];
  for (const [role, session, path] of immutableDeleteAttempts) {
    const result = await session.client.storage.from(bucket).remove([path]);
    assert.equal(result.error, null, `${role} immutable-proof deletion should be RLS-filtered rather than leak a provider error`);
    assert.deepEqual(result.data, [], `${role} must not delete the referenced delivery-proof object`);
  }

  const folder = [
    RETAINED_LEGACY_PROOF_FIXTURE.fleetId,
    RETAINED_LEGACY_PROOF_FIXTURE.shipmentId,
    RETAINED_LEGACY_PROOF_FIXTURE.stopId
  ].join("/") + "/";
  const ownerOrphan = folder + randomUUID() + "-owner-cleanup.png";
  const driverOrphan = folder + randomUUID() + "-driver-cleanup.png";
  const exactCleanupPaths = [ownerOrphan, driverOrphan];
  const bytes = Buffer.from("TruckSafe immutable-proof cleanup policy fixture");
  try {
    const [ownerUpload, driverUpload] = await Promise.all([
      ownerSession.client.storage.from(bucket).upload(ownerOrphan, bytes, { contentType: "image/png", upsert: false }),
      driverSession.client.storage.from(bucket).upload(driverOrphan, bytes, { contentType: "image/png", upsert: false })
    ]);
    if (ownerUpload.error || driverUpload.error) {
      throw new Error("The retained owner and assigned driver must be able to upload scoped temporary proof objects.");
    }

    const ownerCannotDeleteDriverObject = await ownerSession.client.storage.from(bucket).remove([driverOrphan]);
    assert.equal(ownerCannotDeleteDriverObject.error, null);
    assert.deepEqual(ownerCannotDeleteDriverObject.data, [], "Fleet owner must not delete another user's unreferenced proof upload");

    const driverCannotDeleteOwnerObject = await driverSession.client.storage.from(bucket).remove([ownerOrphan]);
    assert.equal(driverCannotDeleteOwnerObject.error, null);
    assert.deepEqual(driverCannotDeleteOwnerObject.data, [], "Assigned driver must not delete another user's unreferenced proof upload");

    const ownerOwnCleanup = await ownerSession.client.storage.from(bucket).remove([ownerOrphan]);
    assert.equal(ownerOwnCleanup.error, null);
    assert.equal(ownerOwnCleanup.data?.length, 1, "Fleet owner can delete their own unreferenced upload");

    const driverOwnCleanup = await driverSession.client.storage.from(bucket).remove([driverOrphan]);
    assert.equal(driverOwnCleanup.error, null);
    assert.equal(driverOwnCleanup.data?.length, 1, "Assigned driver can delete their own unreferenced upload");
    process.stdout.write("Live immutable-proof Storage passed: signed reads for owner/driver, referenced-object delete denial for both roles, cross-user orphan delete denial, and same-user orphan cleanup.\\n");
  } finally {
    const { error: cleanupError } = await admin.storage.from(bucket).remove(exactCleanupPaths);
    if (cleanupError) {
      throw new Error("Unable to remove the exact temporary Storage cleanup-policy fixtures from Test.");
    }
  }
}

async function assertMembershipAccess({ client, token, userId, fleetId, role }) {
  const { data: rows, error } = await client
    .from("fleet_members")
    .select("fleet_id,role")
    .eq("user_id", userId)
    .eq("fleet_id", fleetId)
    .limit(2);
  if (error || !Array.isArray(rows) || rows.length !== 1 || rows[0].role !== role) {
    throw new Error(`Live PostgREST membership check failed for role ${role}.`);
  }

  const general = await resolveFleetApiAccess(client, token);
  assert.equal(general.status, 200, `${role} should pass ordinary fleet API access`);
  assert.equal(general.data.membership.fleet_id, fleetId);
  assert.equal(general.data.membership.role, role);

  const managerOnly = await resolveFleetApiAccess(client, token, {
    allowedRoles: ["owner", "fleet_manager"]
  });
  if (role === "owner" || role === "fleet_manager") {
    assert.equal(managerOnly.status, 200, `${role} should pass manager-only access`);
  } else {
    assert.equal(managerOnly.status, 403, `${role} must be denied manager-only access`);
    assert.equal(managerOnly.reason, "fleet_manager_required");
  }

  const { data: visibleMembers, error: visibilityError } = await client
    .from("fleet_members")
    .select("user_id,role")
    .eq("fleet_id", fleetId);
  if (visibilityError || !Array.isArray(visibleMembers)) {
    throw new Error(`Live RLS membership visibility query failed for role ${role}.`);
  }
  const expectedVisible = role === "owner" || role === "fleet_manager" ? 6 : 1;
  assert.equal(visibleMembers.length, expectedVisible,
    `${role} should see ${expectedVisible} fleet membership row(s) under RLS`);
}


async function assertActualRouteAuthorization({ url, anonKey, token, role }) {
  process.env.NEXT_PUBLIC_SUPABASE_URL = url;
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = anonKey;
  delete process.env.PTV_API_KEY;
  delete process.env.HERE_API_KEY;
  delete process.env.TRUCK_ROUTING_PROVIDER;
  process.env.TRUCK_RESTRICTION_COVERAGE_APPROVED = "false";

  const call = async (handler) => {
    const response = await handler(new Request("https://trucksafe.test/api/integration-check", {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json"
      },
      body: JSON.stringify({})
    }));
    assert.equal(response.headers.get("cache-control"), "no-store, max-age=0");
    return { status: response.status, body: await response.json() };
  };

  for (const handler of [ptvProfilePost, ptvRoutingPost]) {
    const result = await call(handler);
    if (role === "owner" || role === "fleet_manager") {
      assert.equal(result.status, 503, `${role} should pass manager authorization and stop at the disabled PTV key gate`);
      assert.equal(result.body.reason, "ptv_key_not_configured");
    } else if (role === "driver" || role === "dispatcher" || role === "safety_manager") {
      assert.equal(result.status, 403, "driver must be denied by the actual PTV route handler");
      assert.equal(result.body.reason, "fleet_manager_required");
    } else if (role === "unassigned" || role === "ambiguous") {
      assert.equal(result.status, 403, "user without exactly one fleet membership must be denied by the actual PTV route handler");
      assert.equal(result.body.reason, "fleet_membership_required");
    } else {
      assert.equal(result.status, 401, "invalid bearer token must be denied by the actual PTV route handler");
    }
  }

  const truckResult = await call(truckRoutePost);
  if (role === "owner" || role === "fleet_manager" || role === "driver" || role === "dispatcher" || role === "safety_manager") {
    assert.equal(truckResult.status, 503, `${role} should pass ordinary membership authorization and stop at the disabled coverage gate`);
    assert.match(truckResult.body.error, /כיסוי ארצי ועדכני/);
  } else {
    assert.equal(truckResult.status, role === "unassigned" || role === "ambiguous" ? 403 : 401);
  }
}


async function startLocalHttpServer(url, anonKey) {
  const port = 3191;
  const baseUrl = "http://127.0.0.1:" + port;
  const serverEnv = {
    ...process.env,
    PORT: String(port),
    NEXT_PUBLIC_SUPABASE_URL: url,
    NEXT_PUBLIC_SUPABASE_ANON_KEY: anonKey,
    HERE_API_KEY: "",
    PTV_API_KEY: "",
    TRUCK_ROUTING_PROVIDER: "disabled",
    TRUCK_RESTRICTION_COVERAGE_APPROVED: "false"
  };
  delete serverEnv.SUPABASE_TEST_SERVICE_ROLE_KEY;
  const server = spawn(
    process.execPath,
    ["node_modules/next/dist/bin/next", "start", "-H", "127.0.0.1", "-p", String(port)],
    { cwd: process.cwd(), env: serverEnv, stdio: ["ignore", "pipe", "pipe"] }
  );
  let output = "";
  server.stdout.on("data", chunk => { output += chunk.toString(); });
  server.stderr.on("data", chunk => { output += chunk.toString(); });
  try {
    for (let attempt = 0; attempt < 60; attempt += 1) {
      if (server.exitCode !== null) {
        throw new Error("Local Next.js HTTP server exited before readiness: " + output.slice(-4000));
      }
      try {
        const response = await fetch(baseUrl + "/");
        if (response.status === 200) return {
          baseUrl,
          stop: async () => {
            if (server.exitCode !== null) return;
            server.kill("SIGTERM");
            await Promise.race([
              new Promise(resolve => server.once("exit", resolve)),
              new Promise(resolve => setTimeout(resolve, 3000))
            ]);
            if (server.exitCode === null) server.kill("SIGKILL");
          }
        };
      } catch {}
      await new Promise(resolve => setTimeout(resolve, 500));
    }
    throw new Error("Local Next.js HTTP server did not become ready: " + output.slice(-4000));
  } catch (error) {
    server.kill("SIGTERM");
    throw error;
  }
}


async function assertPasswordRecoveryBrowserFlow({ admin, baseUrl, email }) {
  const { chromium } = await import("playwright");
  const browser = await chromium.launch({ headless: true, args: ["--no-sandbox"] });
  const expectedRedirect = baseUrl + "/?reset=1";
  try {
    const requestContext = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const requestPage = await requestContext.newPage();
    let recoveryRequests = 0;
    await requestPage.route("**/auth/v1/recover**", async route => {
      const requestUrl = new URL(route.request().url());
      assert.equal(route.request().method(), "POST", "Password recovery must use the Auth recovery POST endpoint.");
      assert.equal(requestUrl.searchParams.get("redirect_to"), expectedRedirect,
        "Password recovery must return to the current browser origin, not a hard-coded deployment URL.");
      const payload = route.request().postDataJSON();
      assert.equal(String(payload?.email || "").toLowerCase(), email.toLowerCase(),
        "The recovery request must use the entered account email.");
      assert.ok(JSON.stringify(payload).includes("XXXX.DUMMY.TOKEN.XXXX"),
        "The password-recovery request must include the fresh Turnstile test token.");
      recoveryRequests += 1;
      await route.fulfill({ status: 200, contentType: "application/json", body: "{}" });
    });
    await requestPage.goto(baseUrl + "/", { waitUntil: "domcontentloaded" });
    const emailInput = requestPage.getByLabel("כתובת אימייל");
    await emailInput.waitFor({ state: "visible", timeout: 20000 });
    await emailInput.fill(email);
    await waitForTestTurnstileToken(requestPage, "Password recovery");
    await requestPage.getByRole("button", { name: /שכחתי סיסמה/ }).click();
    await requestPage.getByText(/נשלח אליה קישור לאיפוס סיסמה/).waitFor({ state: "visible", timeout: 10000 });
    assert.equal(recoveryRequests, 1, "The UI must issue exactly one password-recovery request.");
    await requestContext.close();

    const { data: generated, error: generateError } = await admin.auth.admin.generateLink({
      type: "recovery",
      email
    });
    if (generateError) throw new Error("Unable to generate a disposable Test-only recovery link: " + generateError.message);
    const actionLink = generated?.properties?.action_link || generated?.action_link;
    if (!actionLink) throw new Error("Supabase did not return a recovery action link for the disposable Test identity.");

    // Supabase may construct action_link using its configured Site URL, which
    // can be localhost in a dedicated Test project. Keep the one-time token
    // and verification query, but always send verification to the exact
    // configured Test Auth host; only the post-verification redirect is local.
    const testAuthOrigin = new URL(process.env.SUPABASE_TEST_URL).origin;
    const recoveryVerificationUrl = new URL(actionLink);
    recoveryVerificationUrl.protocol = "https:";
    recoveryVerificationUrl.host = new URL(testAuthOrigin).host;
    recoveryVerificationUrl.searchParams.set("redirect_to", baseUrl + "/?reset=1");

    // Corrupt only a copy of the one-time link. The original remains available
    // for the positive recovery test below.
    const invalidLink = new URL(recoveryVerificationUrl.toString());
    const tokenParam = invalidLink.searchParams.has("token_hash") ? "token_hash" :
      invalidLink.searchParams.has("token") ? "token" : null;
    if (!tokenParam) throw new Error("Generated recovery link did not contain a recognized one-time token parameter.");
    invalidLink.searchParams.set(tokenParam, "invalid-trucksafe-recovery-token");

    const routeRecoveryRedirectToLocalApp = async page => {
      await page.route("**/auth/v1/verify**", async route => {
        // Use Node's fetch for the upstream one-time verification request.
        // Playwright's route.fetch uses the browser request stack, which can
        // fail to reach the hosted Auth endpoint on CI runners even though
        // the Node-based Supabase integration client can reach it.
        const upstream = await fetch(route.request().url(), { redirect: "manual" });
        const location = upstream.headers.get("location");
        if (!location || upstream.status < 300 || upstream.status >= 400) {
          throw new Error("Supabase recovery verification did not return an HTTP redirect.");
        }
        const redirect = new URL(location);
        const local = new URL(baseUrl);
        redirect.protocol = local.protocol;
        redirect.host = local.host;
        redirect.searchParams.set("reset", "1");
        await route.fulfill({
          status: upstream.status,
          headers: { location: redirect.toString(), "cache-control": "no-store" },
          body: ""
        });
      });
    };

    const invalidContext = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const invalidPage = await invalidContext.newPage();
    await routeRecoveryRedirectToLocalApp(invalidPage);
    await invalidPage.goto(invalidLink.toString(), { waitUntil: "domcontentloaded" });
    await invalidPage.locator('input[type="password"]').waitFor({ state: "visible", timeout: 20000 });
    await invalidPage.locator('input[type="password"]').fill("InvalidRecoveryPassword!2026");
    await invalidPage.getByRole("button", { name: "שמירת סיסמה חדשה" }).click();
    await invalidPage.getByText(/לא הצלחנו לעדכן את הסיסמה/).waitFor({ state: "visible", timeout: 15000 });
    await invalidContext.close();

    const recoveryContext = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const recoveryPage = await recoveryContext.newPage();
    await routeRecoveryRedirectToLocalApp(recoveryPage);
    await recoveryPage.goto(recoveryVerificationUrl.toString(), { waitUntil: "domcontentloaded" });
    const newPassword = "TruckSafe-Recovered-" + randomBytes(12).toString("hex");
    await recoveryPage.getByLabel("סיסמה חדשה").waitFor({ state: "visible", timeout: 20000 });
    await recoveryPage.getByLabel("סיסמה חדשה").fill(newPassword);
    await recoveryPage.getByRole("button", { name: "שמירת סיסמה חדשה" }).click();
    await recoveryPage.getByText("הסיסמה עודכנה בהצלחה. כעת אפשר להמשיך למערכת.", { exact: true })
      .waitFor({ state: "visible", timeout: 20000 });
    await recoveryContext.close();

    // Prove the newly chosen password works in a clean browser context.
    const loginContext = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const loginPage = await loginContext.newPage();
    await loginPage.goto(baseUrl + "/", { waitUntil: "domcontentloaded" });
    await loginPage.getByLabel("כתובת אימייל").waitFor({ state: "visible", timeout: 20000 });
    await loginPage.getByLabel("כתובת אימייל").fill(email);
    await loginPage.getByLabel("סיסמה", { exact: true }).fill(newPassword);
    await waitForTestTurnstileToken(loginPage, "Recovered-password sign-in");
    const loginDiagnostics = [];
    loginPage.on("pageerror", error => loginDiagnostics.push("pageerror: " + error.message));
    loginPage.on("console", message => {
      if (message.type() === "error") loginDiagnostics.push("console: " + message.text());
    });
    loginPage.on("requestfailed", request => {
      loginDiagnostics.push("requestfailed: " + request.method() + " " +
        request.url().slice(0, 180) + " :: " + (request.failure()?.errorText || "unknown"));
    });
    loginPage.on("response", response => {
      if (response.status() >= 400) loginDiagnostics.push("http " + response.status() + ": " + response.url().slice(0, 180));
    });
    await loginPage.getByRole("button", { name: "התחברות" }).click();
    try {
      await loginPage.getByRole("heading", { name: "לא נמצא ארגון בחשבון" })
        .waitFor({ state: "visible", timeout: 20000 });
    } catch (error) {
      const snapshot = await loginPage.evaluate(() => ({
        url: location.href,
        title: document.title,
        readyState: document.readyState,
        body: (document.body?.innerText || "").slice(0, 1800),
        headings: Array.from(document.querySelectorAll("h1,h2,h3")).map(node => node.innerText).slice(0, 20),
        authForms: Array.from(document.forms).map(form => form.className),
        authInputCount: document.querySelectorAll('input[type="email"],input[type="password"]').length,
        authStorageKeys: Object.keys(localStorage).filter(key => key.includes("auth-token"))
      }));
      throw new Error("Clean-context sign-in did not reach the expected no-fleet workspace state. " +
        "Browser snapshot: " + JSON.stringify(snapshot) +
        " | Diagnostics: " + loginDiagnostics.slice(-30).join(" || ") +
        " | Wait error: " + error.message);
    }
    await loginContext.close();
    process.stdout.write("Password recovery browser E2E passed: UI request/current-origin redirect, invalid token rejection, valid recovery, password update, and clean-context sign-in.\\n");
  } finally {
    await browser.close();
  }
}

async function assertBrowserWorkspaceAccess({
  baseUrl, owner, driver, unassigned, shipmentCustomerName, shipmentItemName, stopAddress,
  preTripTaskTitle, tripLifecycleTaskTitle, tripLifecycleTask, lifecycleVehicle, deliveryDriver, admin
}) {
  const { chromium } = await import("playwright");
  const browser = await chromium.launch({ headless: true, args: ["--no-sandbox"] });
  const pageErrors = [];
  const browserDiagnostics = [];
  const requestUrls = [];
  try {
    async function loginFixture(fixture, role) {
      const context = await browser.newContext({ viewport: { width: 1440, height: 1000 } });
      const page = await context.newPage();
      page.on("request", request => {
        if (request.url().includes("supabase") || request.url().includes("/_next/")) {
          requestUrls.push(role + ": " + request.method() + " " + request.url().slice(0, 220));
        }
      });
      page.on("pageerror", error => {
        pageErrors.push(role + ": " + error.message);
        browserDiagnostics.push(role + " pageerror: " + error.message);
      });
      page.on("console", message => {
        if (message.type() === "error") browserDiagnostics.push(role + " console: " + message.text());
      });
      page.on("requestfailed", request => {
        browserDiagnostics.push(role + " requestfailed: " + request.url() + " :: " + (request.failure()?.errorText || "unknown"));
      });
      page.on("response", response => {
        if (response.status() >= 400) browserDiagnostics.push(role + " http " + response.status() + ": " + response.url());
      });
      const response = await page.goto(baseUrl + "/", { waitUntil: "domcontentloaded" });
      if (!response || response.status() !== 200) {
        throw new Error(role + " browser could not load the local TruckSafe homepage.");
      }
      const emailInput = page.locator('form.auth-form input[type="email"]');
      const passwordInput = page.locator('form.auth-form input[type="password"]');
      await emailInput.waitFor({ state: "visible", timeout: 30000 }).catch(async () => {
        const visiblePage = (await page.locator("body").innerText()).slice(0, 700);
        const runtime = await page.evaluate(() => ({
          readyState: document.readyState,
          scriptCount: document.scripts.length,
          scripts: Array.from(document.scripts).map(script => script.src).filter(Boolean).slice(-12),
          nextFlight: Array.isArray(window.__next_f) ? window.__next_f.length : null,
          forms: Array.from(document.forms).map(form => form.className),
          emailInputs: document.querySelectorAll('input[type="email"]').length
        }));
        throw new Error(role + " browser did not render the sign-in form. Body: " + visiblePage +
          " | Runtime: " + JSON.stringify(runtime) +
          " | Requests: " + requestUrls.slice(-30).join(" || ") +
          " | Browser diagnostics: " + browserDiagnostics.slice(-20).join(" || "));
      });
      await emailInput.fill(fixture.user.email);
      await passwordInput.fill(fixture.password);
      await waitForTestTurnstileToken(page, role);
      await page.locator('form.auth-form button[type="submit"]').click();
      // Supabase Auth is asynchronous; do not navigate away while the token
      // exchange and fleet/workspace resolution are still in flight.
      try {
        await page.waitForFunction(() => {
          const fleetHome = document.querySelector(".fleet-home");
          const emptyWorkspace = Array.from(document.querySelectorAll("h2"))
            .some(heading => ["לא נמצא ארגון בחשבון", "לא ניצור ארגון כפול"]
              .includes((heading.textContent || "").trim()));
          return Boolean(fleetHome || emptyWorkspace);
        }, { timeout: 30000 });
      } catch (error) {
        const snapshot = await page.evaluate(() => ({
          url: location.href,
          body: (document.body?.innerText || "").slice(0, 1800),
          authFormVisible: Boolean(document.querySelector("form.auth-form")),
          fleetHomeVisible: Boolean(document.querySelector(".fleet-home"))
        }));
        throw new Error(role + " login did not reach an authenticated/workspace state: " +
          JSON.stringify(snapshot) + " | Browser diagnostics: " +
          browserDiagnostics.slice(-25).join(" || ") + " | " + error.message);
      }
      return { context, page };
    }

    // Owner: login, open the real shipment screen and validate the rendered
    // customer, cargo and delivery stop in Chromium, not only via PostgREST.
    const ownerBrowser = await loginFixture(owner, "owner");
    const ownerPage = ownerBrowser.page;
    // Navigate directly to the authenticated shipment route. The current
    // dashboard uses a compact Hebrew "עבודה" nav item rather than a
    // dedicated "משלוחים ותעודות" anchor; route-level access is what this
    // integration is intended to verify.
    await ownerPage.goto(new URL("/shipments", ownerPage.url()).toString(), { waitUntil: "domcontentloaded" });
    await ownerPage.getByRole("heading", { name: "משלוחים ותעודות משלוח", level: 2 })
      .waitFor({ state: "visible", timeout: 30000 });
    try {
      await ownerPage.getByText(shipmentCustomerName, { exact: true })
        .waitFor({ state: "visible", timeout: 15000 });
    } catch (error) {
      const shipmentScreenDiagnostics = await ownerPage.evaluate(() => ({
        url: location.href,
        body: (document.body?.innerText || "").slice(0, 5000),
        shipmentCards: Array.from(document.querySelectorAll(".shipment-card")).map(card => card.innerText.slice(0, 1200)),
        headings: Array.from(document.querySelectorAll("h1,h2,h3")).map(node => node.innerText).slice(0, 30)
      }));
      throw new Error("Owner shipment-list visibility failed for synthetic fixture. Screen: " +
        JSON.stringify(shipmentScreenDiagnostics) +
        " | Browser diagnostics: " + browserDiagnostics.slice(-30).join(" || ") +
        " | Requests: " + requestUrls.slice(-40).join(" || ") +
        " | Original wait: " + error.message);
    }
    await ownerPage.getByText(shipmentItemName, { exact: true }).first()
      .waitFor({ state: "visible", timeout: 30000 });
    await ownerPage.locator(".shipment-stop-title b")
      .filter({ hasText: stopAddress })
      .waitFor({ state: "visible", timeout: 30000 });
    if (await ownerPage.getByRole("button", { name: /משלוח חדש/ }).count() !== 1) {
      throw new Error("Fleet owner did not receive the shipment-management action in the browser UI.");
    }

    // Reload must preserve a valid signed session and re-authorize the same
    // fleet workspace; the app must not fall back to a duplicate-fleet screen.
    await ownerPage.reload({ waitUntil: "domcontentloaded" });
    await ownerPage.getByRole("heading", { name: "משלוחים ותעודות משלוח", level: 2 })
      .waitFor({ state: "visible", timeout: 30000 });
    await ownerPage.getByText(shipmentCustomerName, { exact: true })
      .waitFor({ state: "visible", timeout: 30000 });
    await ownerPage.getByText(shipmentItemName, { exact: true }).first()
      .waitFor({ state: "visible", timeout: 30000 });
    await ownerPage.locator(".shipment-stop-title b")
      .filter({ hasText: stopAddress })
      .waitFor({ state: "visible", timeout: 30000 });
    if (await ownerPage.getByRole("button", { name: /משלוח חדש/ }).count() !== 1) {
      throw new Error("Fleet owner lost the shipment-management action after page reload.");
    }

    // Exercise the real create form without mutating the database: submit an
    // intentionally mismatched stop allocation and assert client validation
    // blocks the RPC. This protects against accidental partial shipments.
    await ownerPage.getByRole("button", { name: /משלוח חדש/ }).click();
    const createForm = ownerPage.locator("form.fleet-panel").filter({
      has: ownerPage.getByRole("heading", { name: "יצירת משלוח" })
    });
    await createForm.waitFor({ state: "visible", timeout: 10000 });

    // Keyboard navigation should follow the visible form order, and native
    // required-field validation must block an empty submission.
    const customerField = createForm.locator("label").filter({ hasText: /^לקוח/ }).locator("select");
    const customerReferenceField = createForm.getByLabel("מספר הזמנת לקוח");
    await customerField.focus();
    await ownerPage.keyboard.press("Tab");
    assert.equal(await customerReferenceField.evaluate(el => el === document.activeElement), true,
      "Shipment form keyboard focus must advance to the next logical field.");
    const createShipmentRpcRequests = [];
    ownerPage.on("request", request => {
      if (request.url().includes("/rest/v1/rpc/create_shipment_for_customer")) {
        createShipmentRpcRequests.push(request.url());
      }
    });
    await createForm.getByRole("button", { name: "שמירת משלוח" }).click();
    assert.equal(await customerField.evaluate(el => el.validity.valid), false,
      "An active customer must be selected before a shipment can be submitted.");
    assert.ok(await customerField.evaluate(el => Boolean(el.validationMessage)),
      "The browser must expose a native validation message for the required customer field.");
    assert.equal(createShipmentRpcRequests.length, 0,
      "An empty shipment form must be rejected before the create_shipment RPC.");

    await customerField.selectOption({ label: shipmentCustomerName });
    await createForm.getByLabel("תיאור פריט").fill("CI validation-only cargo");
    await createForm.getByLabel("כמות כוללת").fill("10");
    await createForm.getByLabel("כתובת / נקודת פריקה").fill("CI validation-only stop");
    await createForm.locator('input[placeholder="כמות בתחנה"]').fill("5");
    await createForm.getByRole("button", { name: "שמירת משלוח" }).click();
    await ownerPage.getByText(/החלוקה בין התחנות חייבת להיות שווה לכמות הכוללת בפריט/).waitFor({
      state: "visible", timeout: 10000
    });
    assert.equal(createShipmentRpcRequests.length, 0,
      "Invalid shipment allocation must be rejected before the create_shipment RPC.");
    await createForm.getByRole("button", { name: "ביטול" }).click();
    await createForm.waitFor({ state: "hidden", timeout: 10000 });

    // Assigned driver: the same shipment is visible, but the create action is
    // not exposed to a driver role.
    const driverBrowser = await loginFixture(driver, "driver");
    const driverPage = driverBrowser.page;
    // Verify the driver's authorized shipment route directly; navigation
    // labels are responsive and differ between desktop and compact layouts.
    await driverPage.goto(new URL("/shipments", driverPage.url()).toString(), { waitUntil: "domcontentloaded" });
    await driverPage.getByRole("heading", { name: "משלוחים ותעודות משלוח", level: 2 })
      .waitFor({ state: "visible", timeout: 30000 });
    await driverPage.getByText(shipmentCustomerName, { exact: true })
      .waitFor({ state: "visible", timeout: 30000 });
    if (await driverPage.getByRole("button", { name: /משלוח חדש/ }).count() !== 0) {
      throw new Error("A driver was incorrectly shown the manager-only create-shipment action.");
    }

    // A completed stop must expose the recipient-proof form to its assigned
    // driver. An unsigned submission must be rejected in the browser before
    // any private object upload or delivery-document RPC is attempted.
    const proofPanel = driverPage.locator("form.proof-panel");
    await proofPanel.waitFor({ state: "visible", timeout: 15000 });
    await proofPanel.getByRole("heading", { name: "אישור מסירה ותעודת משלוח" })
      .waitFor({ state: "visible", timeout: 5000 });
    const deliveryDocumentRequests = [];
    driverPage.on("request", request => {
      if (request.url().includes("/rest/v1/rpc/complete_delivery_document") ||
          request.url().includes("/storage/v1/object/delivery-proof-private/")) {
        deliveryDocumentRequests.push(request.method() + " " + request.url());
      }
    });
    await proofPanel.getByRole("button", { name: "שמירת אישור והפקת תעודה" }).click();
    await driverPage.getByText(
      "נדרשת חתימת מקבל. רק בעלים או מנהל צי יכולים לתעד חריגת חתימה מנומקת.",
      { exact: true }
    ).waitFor({ state: "visible", timeout: 10000 });
    assert.equal(deliveryDocumentRequests.length, 0,
      "An unsigned driver delivery proof must be rejected before any Storage upload or delivery-document RPC.");

    // Exercise the successful signature/photo UI branch without creating an
    // immutable delivery note or leaving Storage objects in the hosted Test
    // project. Only the two write endpoints are intercepted; live signed
    // Storage authorization and rollback-only issuance semantics are covered
    // separately by the integration suites.
    const mockedProofWrites = [];
    await driverPage.route("**/storage/v1/object/delivery-proof-private/**", async route => {
      const request = route.request();
      mockedProofWrites.push({
        kind: "storage",
        method: request.method(),
        url: request.url(),
        contentType: request.headers()["content-type"]
      });
      const objectKey = request.url().split("/object/")[1];
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ Key: objectKey })
      });
    });
    await driverPage.route("**/rest/v1/rpc/complete_delivery_document", async route => {
      const request = route.request();
      mockedProofWrites.push({
        kind: "rpc",
        method: request.method(),
        body: request.postDataJSON()
      });
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ note_number: "CI-UI-TEST" })
      });
    });

    await proofPanel.getByLabel("שם מקבל הסחורה").fill("CI recipient");
    const signatureCanvas = proofPanel.locator('canvas[aria-label="אזור חתימה של מקבל הסחורה"]');
    const signatureBounds = await signatureCanvas.boundingBox();
    assert.ok(signatureBounds, "The recipient signature canvas must be visible.");
    await driverPage.mouse.move(signatureBounds.x + 24, signatureBounds.y + signatureBounds.height / 2);
    await driverPage.mouse.down();
    await driverPage.mouse.move(signatureBounds.x + 160, signatureBounds.y + 70, { steps: 5 });
    await driverPage.mouse.move(signatureBounds.x + 320, signatureBounds.y + 125, { steps: 5 });
    await driverPage.mouse.up();
    await proofPanel.locator('input[type="file"]').setInputFiles({
      name: "ci-delivery-photo.png",
      mimeType: "image/png",
      buffer: Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=", "base64")
    });
    await proofPanel.getByRole("button", { name: "שמירת אישור והפקת תעודה" }).click();
    await driverPage.getByText(
      "אישור המסירה נשמר. תעודת משלוח CI-UI-TEST הופקה בהצלחה.",
      { exact: true }
    ).waitFor({ state: "visible", timeout: 15000 });
    assert.equal(mockedProofWrites.length, 3,
      "The signed/photo UI path must upload one signature, one photo, and issue one document.");
    assert.equal(mockedProofWrites[0].kind, "storage",
      "The signature must upload before the delivery photo and document RPC.");
    assert.equal(mockedProofWrites[1].kind, "storage",
      "The delivery photo must upload before document issuance.");
    assert.equal(mockedProofWrites[2].kind, "rpc",
      "Document issuance must occur only after both proof uploads.");
    assert.ok(mockedProofWrites.slice(0, 2).every(write => write.method === "POST"));
    assert.equal(mockedProofWrites[2].method, "POST");
    const issuedProofPayload = mockedProofWrites[2].body;
    assert.equal(issuedProofPayload.p_recipient_name, "CI recipient");
    assert.ok(typeof issuedProofPayload.p_signature_object_path === "string" &&
      issuedProofPayload.p_signature_object_path.endsWith(".png"),
      "The document RPC must receive the uploaded signature object path.");
    assert.equal(issuedProofPayload.p_photo_object_paths?.length, 1,
      "The document RPC must receive the uploaded delivery photo path.");
    assert.equal(deliveryDocumentRequests.length, 3,
      "The successful UI branch must issue exactly two private uploads and one document RPC request.");
    await driverPage.unroute("**/storage/v1/object/delivery-proof-private/**");
    await driverPage.unroute("**/rest/v1/rpc/complete_delivery_document");

    // Unassigned account: login must end at the explicit empty-workspace state.
    // It must not silently provision a new fleet as a side effect of sign-in.
    const unassignedBrowser = await loginFixture(unassigned, "unassigned");
    const unassignedPage = unassignedBrowser.page;
    await unassignedPage.getByRole("heading", { name: "לא נמצא ארגון בחשבון", level: 2 })
      .waitFor({ state: "visible", timeout: 30000 });
    const { data: accidentalFleets, error: fleetQueryError } = await admin
      .from("fleets")
      .select("id")
      .eq("owner_user_id", unassigned.user.id);
    if (fleetQueryError || accidentalFleets?.length !== 0) {
      throw new Error("An unassigned browser login unexpectedly created or acquired a fleet.");
    }

    // Driver management form: verify keyboard order and native required-field
    // validation without creating or changing any driver record.
    await ownerPage.goto(baseUrl + "/drivers", { waitUntil: "domcontentloaded" });
    await ownerPage.getByRole("heading", { name: "הנהגים שלי" }).waitFor({ state: "visible", timeout: 30000 });
    await ownerPage.getByRole("button", { name: /הוספת נהג/ }).click();
    const driverForm = ownerPage.locator("form.driver-form");
    await driverForm.waitFor({ state: "visible", timeout: 10000 });
    const driverNameField = driverForm.getByLabel("שם מלא *");
    const driverPhoneField = driverForm.getByLabel("טלפון");
    await driverNameField.focus();
    await ownerPage.keyboard.press("Tab");
    assert.equal(await driverPhoneField.evaluate(el => el === document.activeElement), true,
      "Driver form keyboard focus must advance from full name to phone.");
    const driverInsertRequests = [];
    ownerPage.on("request", request => {
      if (request.method() === "POST" && request.url().includes("/rest/v1/drivers")) {
        driverInsertRequests.push(request.url());
      }
    });
    await driverForm.getByRole("button", { name: "שמירת נהג" }).click();
    assert.equal(await driverNameField.evaluate(el => el.validity.valid), false,
      "Driver full name is required before a driver can be saved.");
    assert.ok(await driverNameField.evaluate(el => Boolean(el.validationMessage)),
      "The browser must expose a native validation message for the required driver name.");
    assert.equal(driverInsertRequests.length, 0,
      "An empty driver form must be rejected before any drivers-table insert request.");
    await driverForm.getByRole("button", { name: "ביטול" }).click();
    await driverForm.waitFor({ state: "hidden", timeout: 10000 });

    // Task-management browser coverage: the owner may open the task form,
    // but an empty task must be rejected before any write reaches Supabase.
    await ownerPage.goto(baseUrl + "/tasks", { waitUntil: "domcontentloaded" });
    await ownerPage.getByRole("heading", { name: "משימות ונסיעות" }).waitFor({ state: "visible", timeout: 30000 });
    await ownerPage.getByRole("button", { name: /משימה חדשה/ }).click();
    const taskForm = ownerPage.locator("form.task-form");
    await taskForm.waitFor({ state: "visible", timeout: 10000 });
    const taskTitle = taskForm.getByLabel("כותרת המשימה *");
    const taskInsertRequests = [];
    ownerPage.on("request", request => {
      if (request.method() === "POST" && request.url().includes("/rest/v1/tasks")) {
        taskInsertRequests.push(request.url());
      }
    });
    await taskForm.getByRole("button", { name: "שמירת משימה" }).click();
    assert.equal(await taskTitle.evaluate(el => el.validity.valid), false,
      "Task title is required before a task can be saved.");
    assert.ok(await taskTitle.evaluate(el => Boolean(el.validationMessage)),
      "The browser must expose a native validation message for an empty task title.");
    assert.equal(taskInsertRequests.length, 0,
      "An empty task form must be rejected before any tasks-table insert request.");
    await taskForm.getByRole("button", { name: "ביטול" }).click();
    await taskForm.waitFor({ state: "hidden", timeout: 10000 });

    // A driver may view assigned tasks but must not receive the manager-only
    // task creation action.
    await driverPage.goto(baseUrl + "/tasks", { waitUntil: "domcontentloaded" });
    await driverPage.getByRole("heading", { name: "משימות ונסיעות" })
      .waitFor({ state: "visible", timeout: 30000 });
    if (await driverPage.getByRole("button", { name: /משימה חדשה/ }).count() !== 0) {
      throw new Error("A driver was incorrectly shown the manager-only create-task action.");
    }

    // Assigned-driver pre-trip workflow: the driver may open the assigned
    // task's checklist, but incomplete checks and undocumented defects must
    // remain blocked before the start_trip_with_inspection RPC is called.
    await driverPage.goto(baseUrl + "/tasks", { waitUntil: "domcontentloaded" });
    await driverPage.getByRole("heading", { name: "משימות ונסיעות" })
      .waitFor({ state: "visible", timeout: 30000 });
    const preTripTaskCard = driverPage.locator(".task-card").filter({ hasText: preTripTaskTitle });
    await preTripTaskCard.waitFor({ state: "visible", timeout: 30000 });
    await preTripTaskCard.getByRole("button", { name: /פתיחת נסיעה/ }).click();
    await driverPage.getByRole("heading", { name: "בדיקת רכב לפני יציאה" })
      .waitFor({ state: "visible", timeout: 10000 });
    const preTripItems = [
      "צמיגים ולחץ אוויר תקינים",
      "בלמים ובלם חניה תקינים",
      "אורות, איתותים וצופר תקינים",
      "מראות, שמשות ומגבים תקינים",
      "אין נזילות או נזק גלוי",
      "המטען מאובטח והמשקל מתאים",
      "מסמכי רכב ורישיון נהיגה בתוקף"
    ];
    const startTripRequests = [];
    driverPage.on("request", request => {
      if (request.url().includes("/rest/v1/rpc/start_trip_with_inspection")) {
        startTripRequests.push(request.url());
      }
    });
    const preTripSubmit = driverPage.getByRole("button", { name: "אישור בדיקה ופתיחת נסיעה" });
    assert.equal(await preTripSubmit.isDisabled(), true,
      "A pre-trip inspection must remain blocked until all seven checklist items are reviewed.");
    for (const item of preTripItems.slice(0, 6)) {
      await driverPage.getByLabel(item).selectOption("ok");
    }
    assert.equal(await preTripSubmit.isDisabled(), true,
      "Six completed checklist items must not be sufficient to start a trip.");
    await driverPage.getByLabel(preTripItems[6]).selectOption("defect");
    const defectDetails = driverPage.getByPlaceholder("תאר מה נמצא, באיזה רכיב ומה דורש טיפול");
    await defectDetails.waitFor({ state: "visible", timeout: 5000 });
    const defectSubmit = driverPage.getByRole("button", { name: "שמירת בדיקה ודיווח תקלה" });
    assert.equal(await defectSubmit.isDisabled(), true,
      "A failed inspection must require defect details before it can be submitted.");
    await defectDetails.fill("CI defect detail");
    assert.equal(await defectSubmit.isEnabled(), true,
      "A defect report becomes submittable only after the required details are supplied.");
    assert.equal(startTripRequests.length, 0,
      "Opening and completing the client-side checklist must not call the trip-start RPC until explicit submission.");

    // Submit a failed checklist against this disposable Test-only task. The
    // real signed driver session must create an auditable failed inspection
    // and safety incident, while leaving the task/vehicle untouched and
    // creating no trip.
    await defectSubmit.click();
    await driverPage.getByText(/נמצאו ליקויים.*הבדיקה נשמרה.*הנסיעה לא נפתחה/)
      .waitFor({ state: "visible", timeout: 15000 });
    assert.equal(startTripRequests.length, 1,
      "Submitting the failed checklist must call the atomic trip-start RPC exactly once.");
    const { data: failedInspectionTask, error: failedInspectionTaskError } = await admin
      .from("tasks").select("id,fleet_id,assigned_vehicle_id,status")
      .eq("title", preTripTaskTitle).single();
    if (failedInspectionTaskError || !failedInspectionTask?.id) {
      throw new Error("Unable to read the disposable failed-inspection task after browser submission.");
    }
    const { data: failedInspections, error: failedInspectionsError } = await admin
      .from("inspections").select("id,defects,passed")
      .eq("fleet_id", failedInspectionTask.fleet_id)
      .eq("vehicle_id", failedInspectionTask.assigned_vehicle_id)
      .eq("inspection_type", "pre_trip").eq("passed", false)
      .ilike("defects", "%CI defect detail%");
    if (failedInspectionsError || failedInspections?.length !== 1) {
      throw new Error("A failed pre-trip checklist must create exactly one auditable failed inspection.");
    }
    const { data: safetyIncidents, error: safetyIncidentsError } = await admin
      .from("incidents").select("id,status,incident_type,description")
      .eq("fleet_id", failedInspectionTask.fleet_id)
      .eq("vehicle_id", failedInspectionTask.assigned_vehicle_id)
      .eq("incident_type", "ליקוי בבדיקת בטיחות לפני נסיעה")
      .eq("status", "open").ilike("description", "%CI defect detail%");
    if (safetyIncidentsError || safetyIncidents?.length !== 1) {
      throw new Error("A failed pre-trip checklist must create exactly one open safety incident.");
    }
    const { data: failedTaskTrips, error: failedTaskTripsError } = await admin
      .from("trips").select("id").eq("task_id", failedInspectionTask.id);
    if (failedTaskTripsError || failedTaskTrips?.length !== 0) {
      throw new Error("A failed pre-trip checklist must not create a trip.");
    }
    const { data: unchangedVehicle, error: unchangedVehicleError } = await admin
      .from("vehicles").select("status").eq("id", failedInspectionTask.assigned_vehicle_id).single();
    if (unchangedVehicleError || unchangedVehicle?.status !== "available" ||
        failedInspectionTask.status !== "assigned") {
      throw new Error("A failed pre-trip checklist must leave the assigned task and vehicle statuses unchanged.");
    }
    await driverPage.getByRole("heading", { name: "משימות ונסיעות" })
      .waitFor({ state: "visible", timeout: 10000 });

    // Successful trip lifecycle UI harness: exercise the real Chromium page and
    // state transitions while intercepting both write RPCs and the subsequent
    // workspace reads. This avoids mutating hosted Test, whose legacy vehicle
    // guard intentionally has not received the candidate task-based migration.
    await driverPage.goto(baseUrl + "/tasks", { waitUntil: "domcontentloaded" });
    await driverPage.getByRole("heading", { name: "משימות ונסיעות" })
      .waitFor({ state: "visible", timeout: 30000 });
    const lifecycleTaskCard = driverPage.locator(".task-card").filter({ hasText: tripLifecycleTaskTitle });
    await lifecycleTaskCard.waitFor({ state: "visible", timeout: 30000 });
    await lifecycleTaskCard.getByRole("button", { name: /פתיחת נסיעה/ }).click();
    await driverPage.getByRole("heading", { name: "בדיקת רכב לפני יציאה" })
      .waitFor({ state: "visible", timeout: 10000 });
    for (const item of preTripItems) {
      await driverPage.getByLabel(item).selectOption("ok");
    }

    const simulatedLifecycle = {
      started: false,
      finished: false,
      tripId: randomUUID(),
      inspectionId: randomUUID(),
      startedAt: new Date().toISOString(),
      checklist: null
    };
    const mockedLifecycleWrites = [];
    const successfulStartRequests = [];
    const finishTripRequests = [];

    // These handlers intercept all lifecycle writes before they can reach
    // Supabase. The app still executes its normal client code and receives
    // realistic RPC response shapes.
    await driverPage.route("**/rest/v1/rpc/start_trip_with_inspection", async route => {
      const request = route.request();
      if (request.method() !== "POST") return route.continue();
      const payload = request.postDataJSON();
      successfulStartRequests.push(request.url());
      mockedLifecycleWrites.push({ rpc: "start_trip_with_inspection", payload });
      assert.equal(payload.p_task_id, tripLifecycleTask.id);
      assert.equal(payload.p_driver_id, deliveryDriver.id);
      assert.equal(payload.p_vehicle_id, lifecycleVehicle.id);
      const checklistEntries = Object.entries(payload.p_checklist ?? {})
        .filter(([key]) => key !== "_defect_details");
      assert.equal(checklistEntries.length, 7,
        "The start RPC must receive all seven pre-trip checklist entries.");
      assert.ok(checklistEntries.every(([, passed]) => passed === true),
        "The successful lifecycle harness must submit seven passing checklist entries.");
      simulatedLifecycle.checklist = payload.p_checklist;
      simulatedLifecycle.started = true;
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(simulatedLifecycle.tripId)
      });
    });
    await driverPage.route("**/rest/v1/rpc/finish_trip", async route => {
      const request = route.request();
      if (request.method() !== "POST") return route.continue();
      const payload = request.postDataJSON();
      finishTripRequests.push(request.url());
      mockedLifecycleWrites.push({ rpc: "finish_trip", payload });
      assert.equal(payload.p_trip_id, simulatedLifecycle.tripId);
      assert.equal(simulatedLifecycle.started, true);
      assert.equal(simulatedLifecycle.finished, false);
      simulatedLifecycle.finished = true;
      await route.fulfill({ status: 200, contentType: "application/json", body: "null" });
    });

    // Reflect the simulated transaction in the normal PostgREST reads that
    // loadWorkspace performs after each RPC. All unrelated rows remain sourced
    // from the read-only hosted Test project.
    await driverPage.route("**/rest/v1/tasks?*", async route => {
      const response = await route.fetch();
      const rows = await response.json();
      if (Array.isArray(rows)) {
        for (const row of rows) {
          if (row.id === tripLifecycleTask.id && simulatedLifecycle.started) {
            row.status = simulatedLifecycle.finished ? "completed" : "in_progress";
          }
        }
      }
      await route.fulfill({ response, body: JSON.stringify(rows) });
    });
    await driverPage.route("**/rest/v1/vehicles?*", async route => {
      const response = await route.fetch();
      const rows = await response.json();
      if (Array.isArray(rows)) {
        for (const row of rows) {
          if (row.id === lifecycleVehicle.id && simulatedLifecycle.started) {
            row.status = simulatedLifecycle.finished ? "available" : "on_trip";
          }
        }
      }
      await route.fulfill({ response, body: JSON.stringify(rows) });
    });
    await driverPage.route("**/rest/v1/trips?*", async route => {
      const response = await route.fetch();
      const rows = await response.json();
      if (Array.isArray(rows) && simulatedLifecycle.started &&
          !rows.some(row => row.id === simulatedLifecycle.tripId)) {
        rows.unshift({
          id: simulatedLifecycle.tripId,
          task_id: tripLifecycleTask.id,
          driver_id: deliveryDriver.id,
          vehicle_id: lifecycleVehicle.id,
          status: simulatedLifecycle.finished ? "completed" : "active",
          origin_address: tripLifecycleTask.pickup_address ?? null,
          destination_address: tripLifecycleTask.delivery_address ?? null,
          started_at: simulatedLifecycle.startedAt,
          ended_at: simulatedLifecycle.finished ? new Date().toISOString() : null
        });
      } else if (Array.isArray(rows) && simulatedLifecycle.started && simulatedLifecycle.finished) {
        const row = rows.find(item => item.id === simulatedLifecycle.tripId);
        if (row) {
          row.status = "completed";
          row.ended_at = new Date().toISOString();
        }
      }
      await route.fulfill({ response, body: JSON.stringify(rows) });
    });
    await driverPage.route("**/rest/v1/inspections?*", async route => {
      const response = await route.fetch();
      const rows = await response.json();
      if (Array.isArray(rows) && simulatedLifecycle.started &&
          !rows.some(row => row.id === simulatedLifecycle.inspectionId)) {
        rows.unshift({
          id: simulatedLifecycle.inspectionId,
          trip_id: simulatedLifecycle.tripId,
          vehicle_id: lifecycleVehicle.id,
          driver_id: deliveryDriver.id,
          inspection_type: "pre_trip",
          checklist: simulatedLifecycle.checklist,
          defects: null,
          passed: true,
          inspected_at: simulatedLifecycle.startedAt
        });
      }
      await route.fulfill({ response, body: JSON.stringify(rows) });
    });

    const successfulStartButton = driverPage.getByRole("button", { name: "אישור בדיקה ופתיחת נסיעה" });
    assert.equal(await successfulStartButton.isEnabled(), true,
      "A fully reviewed, defect-free pre-trip checklist must enable trip start.");
    await successfulStartButton.click();
    await driverPage.getByText("בדיקת הרכב נשמרה והנסיעה נפתחה בהצלחה.", { exact: true })
      .waitFor({ state: "visible", timeout: 20000 });
    assert.equal(successfulStartRequests.length, 1,
      "A valid pre-trip checklist must call the intercepted atomic trip-start RPC exactly once.");
    assert.equal(mockedLifecycleWrites.length, 1,
      "Only the intercepted start RPC should have been issued at this point.");

    const activeTripsPanel = driverPage.locator(".fleet-panel")
      .filter({ has: driverPage.getByRole("heading", { name: "נסיעות פעילות" }) });
    const activeTripCard = activeTripsPanel.locator(".task-card").filter({ hasText: tripLifecycleTaskTitle });
    await activeTripCard.waitFor({ state: "visible", timeout: 15000 });
    assert.equal(simulatedLifecycle.started, true);
    assert.equal(simulatedLifecycle.finished, false);

    await activeTripCard.getByRole("button", { name: "סיום נסיעה" }).click();
    await driverPage.getByText("הנסיעה והמשימה הסתיימו וסטטוס הרכב עודכן.", { exact: true })
      .waitFor({ state: "visible", timeout: 20000 });
    assert.equal(finishTripRequests.length, 1,
      "The assigned driver must call the intercepted atomic trip-finish RPC exactly once.");
    assert.equal(mockedLifecycleWrites.length, 2);
    assert.equal(mockedLifecycleWrites[1].rpc, "finish_trip");
    assert.equal(simulatedLifecycle.finished, true);

    // Verify the harness did not accidentally persist any lifecycle writes to
    // hosted Test: the real task/vehicle remain in their initial states and no
    // trip or inspection was created. Candidate SQL authorization is tested
    // separately in rollback-only integration, never by changing hosted schema.
    const { data: untouchedLifecycleTask, error: untouchedLifecycleTaskError } = await admin
      .from("tasks").select("status,assigned_vehicle_id").eq("id", tripLifecycleTask.id).single();
    const { data: untouchedLifecycleVehicle, error: untouchedLifecycleVehicleError } = await admin
      .from("vehicles").select("status").eq("id", lifecycleVehicle.id).single();
    const { data: untouchedLifecycleTrips, error: untouchedLifecycleTripsError } = await admin
      .from("trips").select("id").eq("task_id", tripLifecycleTask.id);
    const { data: untouchedLifecycleInspections, error: untouchedLifecycleInspectionsError } = await admin
      .from("inspections").select("id").eq("vehicle_id", lifecycleVehicle.id).eq("inspection_type", "pre_trip");
    if (untouchedLifecycleTaskError || untouchedLifecycleTask?.status !== "assigned" ||
        untouchedLifecycleTask?.assigned_vehicle_id !== lifecycleVehicle.id ||
        untouchedLifecycleVehicleError || untouchedLifecycleVehicle?.status !== "available" ||
        untouchedLifecycleTripsError || untouchedLifecycleTrips?.length !== 0 ||
        untouchedLifecycleInspectionsError || untouchedLifecycleInspections?.length !== 0) {
      throw new Error("Mocked browser lifecycle must leave every hosted Test task, vehicle, trip and inspection row unchanged.");
    }
    await driverPage.unroute("**/rest/v1/rpc/start_trip_with_inspection");
    await driverPage.unroute("**/rest/v1/rpc/finish_trip");
    await driverPage.unroute("**/rest/v1/tasks?*");
    await driverPage.unroute("**/rest/v1/vehicles?*");
    await driverPage.unroute("**/rest/v1/trips?*");
    await driverPage.unroute("**/rest/v1/inspections?*");

    // Daily-work planning form: verify required driver selection and keyboard
    // order, while ensuring an incomplete plan never reaches its atomic RPC.
    await ownerPage.goto(baseUrl + "/daily-work", { waitUntil: "domcontentloaded" });
    await ownerPage.getByRole("heading", { name: "תוכניות עבודה והעמסות" })
      .waitFor({ state: "visible", timeout: 30000 });
    await ownerPage.getByRole("button", { name: /תוכנית עבודה חדשה/ }).click();
    const dailyPlanForm = ownerPage.locator("form.daily-plan-form");
    await dailyPlanForm.waitFor({ state: "visible", timeout: 10000 });
    const planDriverField = dailyPlanForm.getByLabel("נהג");
    const planVehicleField = dailyPlanForm.getByLabel("רכב");
    // Native date inputs can expose browser-specific internal keyboard behavior;
    // verify the stable sequence between the two adjacent native select controls.
    await planDriverField.focus();
    assert.equal(await planDriverField.evaluate(el => el === document.activeElement), true,
      "Daily-work driver selection must be keyboard focusable.");
    await ownerPage.keyboard.press("Tab");
    assert.equal(await planVehicleField.evaluate(el => el === document.activeElement), true,
      "Daily-work form keyboard focus must advance from driver to vehicle selection.");
    const createDailyPlanRequests = [];
    ownerPage.on("request", request => {
      if (request.method() === "POST" && request.url().includes("/rest/v1/rpc/create_daily_work_plan")) {
        createDailyPlanRequests.push(request.url());
      }
    });
    await dailyPlanForm.getByRole("button", { name: "שמירת תוכנית עבודה" }).click();
    assert.equal(await planDriverField.evaluate(el => el.validity.valid), false,
      "A daily-work plan must require a driver before it can be saved.");
    assert.ok(await planDriverField.evaluate(el => Boolean(el.validationMessage)),
      "The browser must expose a native validation message when no daily-work driver is selected.");
    assert.equal(createDailyPlanRequests.length, 0,
      "An incomplete daily-work plan must be rejected before the create_daily_work_plan RPC.");
    await dailyPlanForm.getByRole("button", { name: "ביטול" }).click();
    await dailyPlanForm.waitFor({ state: "hidden", timeout: 10000 });

    // Drivers may read daily-work plans but must not receive the manager-only
    // plan creation action.
    await driverPage.goto(baseUrl + "/daily-work", { waitUntil: "domcontentloaded" });
    await driverPage.getByRole("heading", { name: "תוכניות עבודה והעמסות" })
      .waitFor({ state: "visible", timeout: 30000 });
    if (await driverPage.getByRole("button", { name: /תוכנית עבודה חדשה/ }).count() !== 0) {
      throw new Error("A driver was incorrectly shown the manager-only create-daily-work-plan action.");
    }

    // Incident report form: an empty description must be rejected by native
    // required-field validation before any incident insert reaches Supabase.
    await ownerPage.goto(baseUrl + "/incidents", { waitUntil: "domcontentloaded" });
    await ownerPage.getByRole("heading", { name: "אירועי בטיחות" }).waitFor({ state: "visible", timeout: 30000 });
    await ownerPage.getByRole("button", { name: /דיווח אירוע/ }).click();
    const incidentForm = ownerPage.locator("form.driver-form");
    await incidentForm.waitFor({ state: "visible", timeout: 10000 });
    const incidentDescription = incidentForm.getByLabel("תיאור האירוע *");
    const incidentPhotoInput = incidentForm.locator('input[type="file"]');
    await incidentPhotoInput.setInputFiles({
      name: "invalid-incident.txt",
      mimeType: "text/plain",
      buffer: Buffer.from("not an image")
    });
    await ownerPage.getByText("אפשר לצרף JPG, PNG או WEBP עד 5MB.", { exact: true })
      .waitFor({ state: "visible", timeout: 10000 });
    assert.equal(await incidentPhotoInput.evaluate(el => el.files.length), 0,
      "An incident attachment with a non-image MIME type must be rejected and cleared.");
    await incidentPhotoInput.setInputFiles({
      name: "empty-incident.png",
      mimeType: "image/png",
      buffer: Buffer.alloc(0)
    });
    await ownerPage.getByText("אפשר לצרף JPG, PNG או WEBP עד 5MB.", { exact: true })
      .waitFor({ state: "visible", timeout: 10000 });
    assert.equal(await incidentPhotoInput.evaluate(el => el.files.length), 0,
      "An empty incident image must be rejected and cleared.");
    await incidentPhotoInput.setInputFiles({
      name: "oversized-incident.png",
      mimeType: "image/png",
      buffer: Buffer.alloc(5 * 1024 * 1024 + 1)
    });
    await ownerPage.getByText("אפשר לצרף JPG, PNG או WEBP עד 5MB.", { exact: true })
      .waitFor({ state: "visible", timeout: 10000 });
    assert.equal(await incidentPhotoInput.evaluate(el => el.files.length), 0,
      "An incident image larger than 5 MB must be rejected and cleared.");
    const incidentInsertRequests = [];
    ownerPage.on("request", request => {
      if (request.method() === "POST" && request.url().includes("/rest/v1/incidents")) {
        incidentInsertRequests.push(request.url());
      }
    });
    await incidentForm.getByRole("button", { name: "שליחת דיווח" }).click();
    assert.equal(await incidentDescription.evaluate(el => el.validity.valid), false,
      "Incident description is required before a report can be submitted.");
    assert.ok(await incidentDescription.evaluate(el => Boolean(el.validationMessage)),
      "The browser must expose a native validation message for the required incident description.");
    assert.equal(incidentInsertRequests.length, 0,
      "An incident report without a description must not issue an incidents-table insert request.");
    await incidentForm.getByRole("button", { name: "ביטול" }).click();
    await incidentForm.waitFor({ state: "hidden", timeout: 10000 });

    // Maintenance form: when the fleet has no vehicles, registration must
    // remain unavailable rather than opening a form that cannot be submitted.
    // When a vehicle exists, verify native min constraints and no insert request.
    await ownerPage.goto(baseUrl + "/maintenance", { waitUntil: "domcontentloaded" });
    await ownerPage.getByRole("heading", { name: "טיפולים ותחזוקה" }).waitFor({ state: "visible", timeout: 30000 });
    const addMaintenanceButton = ownerPage.getByRole("button", { name: /הוספת טיפול/ });
    await addMaintenanceButton.waitFor({ state: "visible", timeout: 10000 });
    if (await addMaintenanceButton.isDisabled()) {
      await ownerPage.getByText("עדיין לא הוגדרו כלי רכב בצי", { exact: false })
        .waitFor({ state: "visible", timeout: 10000 });
      assert.equal(await ownerPage.locator("form.form-card").count(), 0,
        "Maintenance form must remain closed when the fleet has no vehicles.");
    } else {
      await addMaintenanceButton.click();
      const maintenanceForm = ownerPage.locator("form.form-card");
      await maintenanceForm.waitFor({ state: "visible", timeout: 10000 });
      // The financial amount field is intentionally conditional on an explicit
      // financial classification; select one before asserting its validation.
      await maintenanceForm.getByLabel("סוג נתון כספי").selectOption("direct_repair");
      const maintenanceCost = maintenanceForm.getByLabel("עלות בש״ח");
      const maintenanceOdometer = maintenanceForm.getByLabel("קילומטראז׳ בעת הטיפול");
      await maintenanceCost.fill("-1");
      await maintenanceOdometer.fill("-1");
      const maintenanceInsertRequests = [];
      ownerPage.on("request", request => {
        if (request.method() === "POST" && request.url().includes("/rest/v1/maintenance_records")) {
          maintenanceInsertRequests.push(request.url());
        }
      });
      await maintenanceForm.getByRole("button", { name: "שמירת טיפול" }).click();
      assert.equal(await maintenanceCost.evaluate(el => el.validity.valid), false,
        "Maintenance cost must reject negative values through native browser validation.");
      assert.equal(await maintenanceOdometer.evaluate(el => el.validity.valid), false,
        "Maintenance odometer must reject negative values through native browser validation.");
      assert.equal(maintenanceInsertRequests.length, 0,
        "Invalid negative maintenance values must not issue a maintenance_records insert request.");
      await maintenanceForm.getByRole("button", { name: "ביטול" }).click();
      await maintenanceForm.waitFor({ state: "hidden", timeout: 10000 });
    }

    // Responsive smoke coverage for core operational screens on compact phones,
    // standard phones, and tablet-width viewports. Keep the authenticated owner
    // session and check rendered headings plus document-level horizontal overflow.
    const responsiveViewports = [
      { width: 360, height: 800 },
      { width: 390, height: 844 },
      { width: 768, height: 1024 }
    ];
    // Cover every operational route at phone and tablet widths. The four
    // primary workflows retain explicit heading assertions; other routes
    // must render meaningful body content and remain within the viewport.
    const responsiveRoutes = [
      ["/", null],
      ["/drivers", /הנהגים שלי/],
      ["/daily-work", /תוכניות עבודה|תוכנית עבודה|תכנון ותפעול יומי/],
      ["/shipments", /משלוחים ותעודות משלוח/],
      ["/incidents", /אירועים|תקריות|דיווח אירוע/],
      ["/maintenance", null],
      ["/road-restrictions", null],
      ["/road-restrictions/sources", null],
      ["/routing", null],
      ["/special-equipment", null],
      ["/tasks", null],
      ["/daily-report", null],
      ["/history", null],
      ["/imports", null],
      ["/map", null],
      ["/reports", null]
    ];
    for (const viewport of responsiveViewports) {
      await ownerPage.setViewportSize(viewport);
      for (const [path, headingPattern] of responsiveRoutes) {
        const response = await ownerPage.goto(baseUrl + path, { waitUntil: "domcontentloaded" });
        if (!response || response.status() !== 200) {
          throw new Error("Responsive browser could not load " + path + " at " + viewport.width + "px");
        }
        const bodyText = await ownerPage.locator("body").innerText();
        if (!bodyText.trim()) {
          throw new Error("Responsive page rendered no visible body content for " + path +
            " at " + viewport.width + "px");
        }
        if (headingPattern) {
          await ownerPage.locator("h1, h2, h3").filter({ hasText: headingPattern }).first()
            .waitFor({ state: "visible", timeout: 30000 }).catch(async error => {
              throw new Error("Responsive page heading did not render for " + path + " at " +
                viewport.width + "px: " + bodyText.slice(0, 1000) + " | " + error.message);
            });
        }
        const layout = await ownerPage.evaluate(() => ({
          viewportWidth: window.innerWidth,
          documentWidth: document.documentElement.scrollWidth,
          bodyWidth: document.body.scrollWidth,
          viewportMeta: Boolean(document.querySelector('meta[name="viewport"]'))
        }));
        if (!layout.viewportMeta || layout.viewportWidth !== viewport.width ||
            layout.documentWidth > layout.viewportWidth + 2 ||
            layout.bodyWidth > layout.viewportWidth + 2) {
          throw new Error("Responsive layout overflow or viewport configuration on " + path +
            " at " + viewport.width + "px: " + JSON.stringify(layout));
        }
        const unnamedFields = await ownerPage.locator("input, select, textarea").evaluateAll(elements =>
          elements.filter(element => {
            const style = window.getComputedStyle(element);
            const rect = element.getBoundingClientRect();
            const visible = style.display !== "none" && style.visibility !== "hidden" &&
              rect.width > 0 && rect.height > 0 && !element.disabled;
            if (!visible || element.type === "hidden" || element.type === "submit" ||
                element.type === "button" || element.type === "reset") return false;
            const id = element.id;
            const hasLabel = id && Boolean(document.querySelector('label[for="' + CSS.escape(id) + '"]'));
            const wrappedByLabel = Boolean(element.closest("label"));
            const labelledBy = element.getAttribute("aria-labelledby");
            const hasAriaLabel = Boolean(element.getAttribute("aria-label")?.trim());
            const hasTitle = Boolean(element.getAttribute("title")?.trim());
            const hasPlaceholder = Boolean(element.getAttribute("placeholder")?.trim());
            return !(hasLabel || wrappedByLabel || labelledBy || hasAriaLabel || hasTitle || hasPlaceholder);
          }).map(element => ({
            tag: element.tagName.toLowerCase(),
            type: element.getAttribute("type") || null,
            name: element.getAttribute("name") || null,
            id: element.id || null
          }))
        );
        if (unnamedFields.length) {
          throw new Error("Visible form controls lack accessible names on " + path +
            " at " + viewport.width + "px: " + JSON.stringify(unnamedFields.slice(0, 12)));
        }
      }
    }
    if (pageErrors.length) {
      throw new Error("Browser UI raised uncaught client errors: " + pageErrors.join(" | "));
    }
    await Promise.all([
      ownerBrowser.context.close(),
      driverBrowser.context.close(),
      unassignedBrowser.context.close()
    ]);
    process.stdout.write("Browser E2E passed: owner login and reload, shipment/cargo/stop rendering, driver read-only role view, and unassigned-account no-auto-provision behavior.\\n");
  } finally {
    await browser.close();
  }
}

async function assertActualHttpAuthorization({ baseUrl, token, role }) {
  const request = async (path) => {
    const response = await fetch(baseUrl + path, {
      method: "POST",
      headers: {
        authorization: "Bearer " + token,
        "content-type": "application/json"
      },
      body: "{}"
    });
    assert.equal(response.headers.get("cache-control"), "no-store, max-age=0",
      "HTTP route response must not be cached: " + path);
    return { status: response.status, body: await response.json() };
  };
  for (const path of ["/api/ptv-profile-check", "/api/ptv-routing-check"]) {
    const result = await request(path);
    if (role === "owner" || role === "fleet_manager") {
      assert.equal(result.status, 503);
      assert.equal(result.body.reason, "ptv_key_not_configured");
    } else if (role === "driver" || role === "dispatcher" || role === "safety_manager") {
      assert.equal(result.status, 403);
      assert.equal(result.body.reason, "fleet_manager_required");
    } else if (role === "unassigned" || role === "ambiguous") {
      assert.equal(result.status, 403);
      assert.equal(result.body.reason, "fleet_membership_required");
    } else {
      assert.equal(result.status, 401);
    }
  }
  const truck = await request("/api/truck-route");
  if (role === "owner" || role === "fleet_manager" || role === "driver" || role === "dispatcher" || role === "safety_manager") {
    assert.equal(truck.status, 503);
    assert.match(truck.body.error, /כיסוי ארצי ועדכני/);
  } else {
    assert.equal(truck.status, role === "unassigned" || role === "ambiguous" ? 403 : 401);
  }
  process.stdout.write("HTTP server authorization passed for identity: " + role + ".\n");
}

async function main() {
  const { url, anonKey, serviceRoleKey } = readConfig();
  const admin = createAdminClient(url, serviceRoleKey);

  if (process.argv.includes("--cleanup-only")) {
    const removed = await cleanupMarkedFixtureUsers(admin);
    process.stdout.write(`Cleaned ${removed} marked disposable Test Auth fixture user(s) and their marked fleets.\n`);
    return;
  }

  const staleRemoved = await cleanupMarkedFixtureUsers(admin);
  const runId = randomUUID();
  const fleetName = `${FIXTURE_FLEET_PREFIX}${runId}`;
  const roles = ["owner", "fleet_manager", "dispatcher", "safety_manager", "driver", "ambiguous", "unassigned"];
  const fixtures = [];
  const sessionsByUserId = new Map();
  let testError;
  let httpServer;
  let incidentPhotoFixturePath = null;
  let registrationDocumentFixturePath = null;
  let preTripRegistrationDocumentFixturePath = null;
  let tripLifecycleRegistrationDocumentFixturePath = null;
  const deliveryProofFixturePaths = [];

  try {
    httpServer = await startLocalHttpServer(url, anonKey);
    const recoveryFixtureEmail = `${FIXTURE_EMAIL_PREFIX}password-recovery-${runId}@example.com`;
    const recoveryFixturePassword = randomBytes(36).toString("base64url");
    await createFixtureUser(admin, recoveryFixtureEmail, recoveryFixturePassword);
    await assertPasswordRecoveryBrowserFlow({
      admin, baseUrl: httpServer.baseUrl, email: recoveryFixtureEmail
    });
    for (const role of roles) {
      const email = `${FIXTURE_EMAIL_PREFIX}${role}-${runId}@example.com`;
      const password = randomBytes(36).toString("base64url");
      const user = await createFixtureUser(admin, email, password);
      fixtures.push({ role, user, password });
    }

    const owner = fixtures.find(item => item.role === "owner");
    const ownerSession = await signInFixtureUser(url, anonKey, owner.user, owner.password);
    sessionsByUserId.set(owner.user.id, ownerSession);

    // Create only the uniquely marked fixture fleet with the dedicated Test service-role client.
    // The owner membership trigger runs in the database; all authorization assertions below use real signed user JWTs.
    const { data: createdFleet, error: fleetError } = await admin
      .from("fleets")
      .insert({ name: fleetName, owner_user_id: owner.user.id })
      .select("id,name")
      .single();
    if (fleetError || !createdFleet?.id || createdFleet.name !== fleetName) {
      throw new Error(`Unable to create the uniquely marked Test fixture fleet through the dedicated Test service-role client (code: ${fleetError?.code ?? "unknown"}; message: ${String(fleetError?.message ?? "no response").slice(0, 240)}).`);
    }

    const { data: ownerMembership, error: ownerMembershipError } = await ownerSession.client
      .from("fleet_members")
      .select("fleet_id,role")
      .eq("fleet_id", createdFleet.id)
      .eq("user_id", owner.user.id)
      .maybeSingle();
    if (ownerMembershipError || ownerMembership?.role !== "owner") {
      throw new Error("The existing fleet-owner membership trigger did not create the expected owner row.");
    }

    // Exercise the durable idempotency boundary through real signed Auth sessions
    // and simultaneous HTTP RPC requests, not a synthetic SQL JWT claim.
    const concurrentIdempotencyKey = randomUUID();
    const concurrentShipmentArgs = {
      p_fleet_id: createdFleet.id,
      p_customer_name: "Concurrent idempotency fixture",
      p_customer_reference: "IDEMPOTENCY-" + runId,
      p_delivery_reference: "IDEMPOTENCY-" + runId,
      p_scheduled_at: new Date(Date.now() + 60 * 60 * 1000).toISOString(),
      p_assigned_driver_id: null,
      p_assigned_vehicle_id: null,
      p_notes: null,
      p_lines: [{ description: "Concurrent idempotency probe", unit: "pallet", planned_quantity: 1 }],
      p_stops: [{
        address: "Synthetic concurrent test stop",
        stop_type: "delivery",
        items: [{ line_index: 0, planned_quantity: 1 }]
      }],
      p_idempotency_key: concurrentIdempotencyKey
    };
    const concurrentCreates = await Promise.all(
      Array.from({ length: 5 }, () => ownerSession.client.rpc("create_shipment", concurrentShipmentArgs))
    );
    for (const result of concurrentCreates) {
      if (result.error || typeof result.data !== "string") {
        throw new Error("Concurrent create_shipment retries did not all return a shipment ID: " +
          String(result.error?.message ?? "missing result").slice(0, 240));
      }
    }
    const concurrentShipmentIds = new Set(concurrentCreates.map(result => result.data));
    if (concurrentShipmentIds.size !== 1) {
      throw new Error("Concurrent retries with one idempotency key created more than one shipment ID.");
    }
    const { count: concurrentShipmentCount, error: concurrentCountError } = await admin
      .from("shipments")
      .select("id", { count: "exact", head: true })
      .eq("fleet_id", createdFleet.id)
      .eq("customer_reference", "IDEMPOTENCY-" + runId);
    if (concurrentCountError || concurrentShipmentCount !== 1) {
      throw new Error("Concurrent idempotency test did not leave exactly one shipment row.");
    }
    const changedPayloadRetry = await ownerSession.client.rpc("create_shipment", {
      ...concurrentShipmentArgs,
      p_customer_name: "Changed concurrent payload"
    });
    if (!changedPayloadRetry.error ||
        !/different request/i.test(changedPayloadRetry.error.message || "")) {
      throw new Error("A reused shipment idempotency key was not rejected for a changed request payload.");
    }
    process.stdout.write("PASS: five concurrent signed-session shipment retries created exactly one row and rejected payload mismatch.\\n");

    const ambiguous = fixtures.find(item => item.role === "ambiguous");
    const secondFleetName = FIXTURE_FLEET_PREFIX + runId + "-ambiguous";
    const { data: secondFleet, error: secondFleetError } = await admin
      .from("fleets")
      .insert({ name: secondFleetName, owner_user_id: ambiguous.user.id })
      .select("id,name")
      .single();
    if (secondFleetError || !secondFleet?.id || secondFleet.name !== secondFleetName) {
      throw new Error("Unable to create the second marked Test fleet for the ambiguous-membership fixture.");
    }

    // Real Storage RLS test: Fleet A uploads and references a private incident
    // photo. The Fleet B owner must not mint a signed URL, delete the object,
    // or upload into Fleet A's folder by guessing its UUID.
    incidentPhotoFixturePath = createdFleet.id + "/incidents/" + runId + ".jpg";
    const photoBytes = Buffer.from("TruckSafe synthetic private incident photo fixture");
    const { error: photoUploadError } = await ownerSession.client.storage
      .from("incident-photos")
      .upload(incidentPhotoFixturePath, photoBytes, {
        contentType: "image/jpeg",
        upsert: false
      });
    if (photoUploadError) {
      throw new Error("Fleet A owner could not upload its private incident photo fixture: " + photoUploadError.message);
    }

    const { data: photoIncident, error: photoIncidentError } = await ownerSession.client
      .from("incidents")
      .insert({
        fleet_id: createdFleet.id,
        incident_type: "other",
        description: "Synthetic private photo access fixture",
        created_by: owner.user.id,
        photo_path: incidentPhotoFixturePath,
        status: "open"
      })
      .select("id,photo_path")
      .single();
    if (photoIncidentError || photoIncident?.photo_path !== incidentPhotoFixturePath) {
      throw new Error("Fleet A incident could not reference its uploaded private photo.");
    }

    const ownerPhotoUrl = await ownerSession.client.storage
      .from("incident-photos")
      .createSignedUrl(incidentPhotoFixturePath, 60);
    if (ownerPhotoUrl.error || !ownerPhotoUrl.data?.signedUrl) {
      throw new Error("Fleet A owner could not create a short-lived signed URL for its own incident photo.");
    }

    const secondFleetOwner = fixtures.find(item => item.role === "ambiguous");
    const secondFleetOwnerSession = await signInFixtureUser(url, anonKey, secondFleetOwner.user, secondFleetOwner.password);
    sessionsByUserId.set(secondFleetOwner.user.id, secondFleetOwnerSession);

    // Use the explicitly retained Test-only immutable proof fixture to verify
    // real Storage RLS against referenced objects. No immutable rows are added.
    const retainedProofSessions = await signInRetainedLegacyProofUsers(url, anonKey, admin);
    await assertRetainedLegacyProofStorageAccess({
      ownerSession: retainedProofSessions.owner,
      driverSession: retainedProofSessions.driver,
      admin
    });

    // Give the signed driver identity an active driver record and Fleet A membership
    // before creating the delivery fixture, so the Storage policy's assigned-driver
    // branch is exercised with a real signed JWT (not only the owner role).
    const deliveryDriverFixture = fixtures.find(item => item.role === "driver");
    const { error: deliveryDriverMembershipError } = await admin.from("fleet_members").insert({
      fleet_id: createdFleet.id, user_id: deliveryDriverFixture.user.id, role: "driver"
    });
    if (deliveryDriverMembershipError) {
      throw new Error("Unable to create the marked assigned-driver membership for delivery proof.");
    }
    const { data: deliveryDriver, error: deliveryDriverError } = await admin.from("drivers").insert({
      fleet_id: createdFleet.id,
      user_id: deliveryDriverFixture.user.id,
      full_name: "TruckSafe CI Delivery Driver",
      license_expires_at: "2099-12-31",
      status: "active"
    }).select("id").single();
    if (deliveryDriverError || !deliveryDriver?.id) {
      throw new Error("Unable to create the marked active driver record for delivery proof.");
    }
    const deliveryDriverSession = await signInFixtureUser(url, anonKey, deliveryDriverFixture.user, deliveryDriverFixture.password);
    sessionsByUserId.set(deliveryDriverFixture.user.id, deliveryDriverSession);

    // A separate marked vehicle and assigned task let Chromium exercise the
    // pre-trip checklist without starting a real trip or changing fixture state.
    const { data: preTripVehicle, error: preTripVehicleError } = await admin.from("vehicles").insert({
      fleet_id: createdFleet.id,
      registration_number: "CI-TRIP-" + runId.slice(0, 12),
      make: "Synthetic",
      model: "Pre-trip Browser Fixture",
      status: "available"
    }).select("id").single();
    if (preTripVehicleError || !preTripVehicle?.id) {
      throw new Error("Unable to create the marked Test-only pre-trip vehicle fixture.");
    }
    // The trip-start RPC enforces current compliance before it records either
    // a passed or failed inspection. Give this disposable vehicle complete,
    // explicitly verified Test-only registration evidence so the browser test
    // reaches the failed-inspection branch rather than correctly stopping at
    // the earlier legal-document gate.
    preTripRegistrationDocumentFixturePath = createdFleet.id + "/" + preTripVehicle.id + "/pre-trip-" + runId.slice(0, 12) + ".pdf";
    const preTripRegistrationBytes = Buffer.from("%PDF-1.4\\n% TruckSafe synthetic pre-trip registration fixture\\n");
    const { error: preTripRegistrationUploadError } = await ownerSession.client.storage
      .from("vehicle-registrations")
      .upload(preTripRegistrationDocumentFixturePath, preTripRegistrationBytes, {
        contentType: "application/pdf",
        upsert: false
      });
    if (preTripRegistrationUploadError) {
      throw new Error("Unable to upload the marked Test-only pre-trip registration fixture: " + preTripRegistrationUploadError.message);
    }
    const preTripVerifiedAt = new Date().toISOString();
    const { error: preTripVehicleComplianceError } = await ownerSession.client.from("vehicles")
      .update({
        test_due_at: "2099-12-31",
        insurance_due_at: "2099-12-31",
        registration_due_at: "2099-12-31",
        registration_document_path: preTripRegistrationDocumentFixturePath,
        registration_document_uploaded_at: preTripVerifiedAt
      })
      .eq("id", preTripVehicle.id)
      .eq("fleet_id", createdFleet.id);
    if (preTripVehicleComplianceError) {
      throw new Error("Unable to prepare the disposable Test-only pre-trip vehicle documents: " + preTripVehicleComplianceError.message);
    }
    const { data: preTripReview, error: preTripReviewError } = await ownerSession.client.rpc("review_vehicle_registration", {
      p_vehicle_id: preTripVehicle.id,
      p_decision: "verified",
      p_note: "CI synthetic fixture; no real vehicle evidence"
    });
    if (preTripReviewError || preTripReview?.status !== "verified") {
      throw new Error("Unable to approve the disposable Test-only pre-trip registration through the trusted review RPC: " + (preTripReviewError?.message ?? "unexpected review result"));
    }
    const preTripTaskTitle = "TruckSafe CI pre-trip " + runId.slice(0, 12);
    const { data: preTripTask, error: preTripTaskError } = await admin.from("tasks").insert({
      fleet_id: createdFleet.id,
      title: preTripTaskTitle,
      assigned_driver_id: deliveryDriver.id,
      assigned_vehicle_id: preTripVehicle.id,
      status: "assigned",
      created_by: owner.user.id
    }).select("id").single();
    if (preTripTaskError || !preTripTask?.id) {
      throw new Error("Unable to create the marked Test-only pre-trip task fixture: " + (preTripTaskError?.message ?? "missing task id"));
    }

    // A second, clean Test-only vehicle/task exercises the complete successful
    // trip lifecycle in Chromium. Keep it separate from the failed-inspection
    // fixture so the open safety incident remains immutable audit evidence.
    const { data: lifecycleVehicle, error: lifecycleVehicleError } = await admin.from("vehicles").insert({
      fleet_id: createdFleet.id,
      registration_number: "CI-LIFE-" + runId.slice(0, 12),
      make: "Synthetic",
      model: "Trip lifecycle browser fixture",
      status: "available"
    }).select("id").single();
    if (lifecycleVehicleError || !lifecycleVehicle?.id) {
      throw new Error("Unable to create the marked Test-only trip lifecycle vehicle fixture.");
    }
    tripLifecycleRegistrationDocumentFixturePath =
      createdFleet.id + "/" + lifecycleVehicle.id + "/trip-lifecycle-" + runId.slice(0, 12) + ".pdf";
    const lifecycleRegistrationBytes = Buffer.from("%PDF-1.4\\n% TruckSafe synthetic trip lifecycle registration fixture\\n");
    const { error: lifecycleRegistrationUploadError } = await ownerSession.client.storage
      .from("vehicle-registrations")
      .upload(tripLifecycleRegistrationDocumentFixturePath, lifecycleRegistrationBytes, {
        contentType: "application/pdf",
        upsert: false
      });
    if (lifecycleRegistrationUploadError) {
      throw new Error("Unable to upload the marked Test-only trip lifecycle registration fixture: " + lifecycleRegistrationUploadError.message);
    }
    const lifecycleVerifiedAt = new Date().toISOString();
    const { error: lifecycleComplianceError } = await ownerSession.client.from("vehicles")
      .update({
        test_due_at: "2099-12-31",
        insurance_due_at: "2099-12-31",
        registration_due_at: "2099-12-31",
        registration_document_path: tripLifecycleRegistrationDocumentFixturePath,
        registration_document_uploaded_at: lifecycleVerifiedAt
      })
      .eq("id", lifecycleVehicle.id)
      .eq("fleet_id", createdFleet.id);
    if (lifecycleComplianceError) {
      throw new Error("Unable to prepare the disposable trip lifecycle vehicle documents: " + lifecycleComplianceError.message);
    }
    const { data: lifecycleReview, error: lifecycleReviewError } = await ownerSession.client.rpc("review_vehicle_registration", {
      p_vehicle_id: lifecycleVehicle.id,
      p_decision: "verified",
      p_note: "CI synthetic fixture; no real vehicle evidence"
    });
    if (lifecycleReviewError || lifecycleReview?.status !== "verified") {
      throw new Error("Unable to approve the disposable trip lifecycle registration through the trusted review RPC: " + (lifecycleReviewError?.message ?? "unexpected review result"));
    }
    const tripLifecycleTaskTitle = "TruckSafe CI trip lifecycle " + runId.slice(0, 12);
    const { data: tripLifecycleTask, error: tripLifecycleTaskError } = await admin.from("tasks").insert({
      fleet_id: createdFleet.id,
      title: tripLifecycleTaskTitle,
      assigned_driver_id: deliveryDriver.id,
      assigned_vehicle_id: lifecycleVehicle.id,
      status: "assigned",
      created_by: owner.user.id
    }).select("id").single();
    if (tripLifecycleTaskError || !tripLifecycleTask?.id) {
      throw new Error("Unable to create the marked Test-only trip lifecycle task fixture: " + (tripLifecycleTaskError?.message ?? "missing task id"));
    }

    // Safety managers may read same-fleet proof but cannot upload or delete it.
    const safetyManagerFixture = fixtures.find(item => item.role === "safety_manager");
    const { error: safetyManagerMembershipError } = await admin.from("fleet_members").insert({
      fleet_id: createdFleet.id, user_id: safetyManagerFixture.user.id, role: "dispatcher"
    });
    if (safetyManagerMembershipError) {
      throw new Error("Unable to create the marked safety-manager membership for delivery-proof Storage.");
    }
    const safetyManagerSession = await signInFixtureUser(url, anonKey, safetyManagerFixture.user, safetyManagerFixture.password);
    sessionsByUserId.set(safetyManagerFixture.user.id, safetyManagerSession);

    // Real delivery-proof Storage integration: create a marked shipment and
    // stop in Fleet A, upload private signature/photo objects, and prove Fleet B
    // cannot read, upload or delete Fleet A proof objects. Keep this Auth/Storage
    // test free of issued delivery-note rows so fixture fleet cleanup remains
    // compatible with the immutable audit-record retention constraint. The
    // complete_delivery_document RPC is covered by rollback-only SQL integration.
    const { data: deliveryShipmentId, error: deliveryShipmentError } = await ownerSession.client.rpc("create_shipment", {
      p_fleet_id: createdFleet.id,
      p_customer_name: "Synthetic delivery-proof customer",
      p_customer_reference: "CI-" + runId.slice(0, 12),
      p_delivery_reference: "CI-DELIVERY-" + runId.slice(0, 12),
      p_scheduled_at: new Date().toISOString(),
      p_assigned_driver_id: deliveryDriver.id,
      p_assigned_vehicle_id: null,
      p_notes: "Disposable integration fixture",
      p_lines: [{ description: "Synthetic cargo", unit: "package", planned_quantity: 1 }],
      p_stops: [{ stop_type: "delivery", address: "Synthetic Test address", items: [{ line_index: 0, planned_quantity: 1 }] }],
      p_idempotency_key: randomUUID()
    });
    if (deliveryShipmentError || !deliveryShipmentId) {
      throw new Error("Unable to create a marked Test-only shipment for delivery-proof integration: " + (deliveryShipmentError?.message ?? "missing shipment id"));
    }
    const { data: deliveryStop, error: deliveryStopError } = await ownerSession.client
      .from("shipment_stops").select("id,status").eq("shipment_id", deliveryShipmentId).single();
    if (deliveryStopError || !deliveryStop?.id) {
      throw new Error("Unable to read the marked Test delivery stop.");
    }
    const { data: deliveryStopLine, error: deliveryStopLineError } = await ownerSession.client
      .from("shipment_stop_lines")
      .select("id,planned_quantity")
      .eq("shipment_id", deliveryShipmentId)
      .eq("stop_id", deliveryStop.id)
      .single();
    if (deliveryStopLineError || !deliveryStopLine?.id) {
      throw new Error("Unable to read the marked Test delivery stop line.");
    }
    const { error: deliveryStopResultError } = await ownerSession.client.rpc("record_shipment_stop_result", {
      p_fleet_id: createdFleet.id,
      p_shipment_id: deliveryShipmentId,
      p_stop_id: deliveryStop.id,
      p_event_key: randomUUID(),
      p_results: [{
        stop_line_id: deliveryStopLine.id,
        delivered_quantity: deliveryStopLine.planned_quantity,
        damaged_quantity: 0,
        rejected_quantity: 0,
        returned_quantity: 0
      }],
      p_exception_reason: null
    });
    if (deliveryStopResultError) {
      throw new Error("Unable to prepare a completed Test-only delivery stop for browser proof validation: " +
        deliveryStopResultError.message);
    }

    // Use a service-role-only fixture row so cleanup can delete it before the
    // disposable fleet is removed. The customer_created RPC writes immutable
    // audit history by design and is covered by the rollback-only SQL suite.
    const { data: browserCustomer, error: browserCustomerError } = await admin
      .from("customers")
      .insert({
        fleet_id: createdFleet.id,
        display_name: "Synthetic delivery-proof customer",
        customer_code: "CI-LIVE-AUTH-" + runId.slice(0, 12),
        notes: "Disposable live Auth browser fixture",
        created_by: owner.user.id
      })
      .select("id")
      .single();
    if (browserCustomerError || !browserCustomer?.id) {
      throw new Error("Unable to create the marked customer-master fixture for the live browser form: " +
        (browserCustomerError?.message ?? "missing customer id"));
    }

    await assertBrowserWorkspaceAccess({
      baseUrl: httpServer.baseUrl,
      owner,
      driver: deliveryDriverFixture,
      unassigned: fixtures.find(item => item.role === "unassigned"),
      shipmentCustomerName: "Synthetic delivery-proof customer",
      shipmentItemName: "Synthetic cargo",
      stopAddress: "Synthetic Test address",
      preTripTaskTitle,
      tripLifecycleTaskTitle,
      tripLifecycleTask,
      lifecycleVehicle,
      deliveryDriver,
      admin
    });

    const deliveryPrefix = createdFleet.id + "/" + deliveryShipmentId + "/" + deliveryStop.id + "/";
    const deliverySignaturePath = deliveryPrefix + runId + "-signature.png";
    const deliveryPhotoPath = deliveryPrefix + runId + "-photo.png";
    deliveryProofFixturePaths.push(deliverySignaturePath, deliveryPhotoPath);
    const proofBytes = Buffer.from("TruckSafe synthetic delivery proof image fixture");
    const deliveryUploadSessions = [deliveryDriverSession, ownerSession];
    for (let index = 0; index < deliveryProofFixturePaths.length; index += 1) {
      const { error: uploadError } = await deliveryUploadSessions[index].client.storage
        .from("delivery-proof-private")
        .upload(deliveryProofFixturePaths[index], proofBytes, { contentType: "image/png", upsert: false });
      if (uploadError) {
        throw new Error((index === 0 ? "Assigned Fleet A driver" : "Fleet A owner") +
          " could not upload a private delivery-proof fixture: " + uploadError.message);
      }
    }

    const deliveryInvalidMimePath = deliveryPrefix + runId + "-invalid.pdf";
    const deliveryOversizePath = deliveryPrefix + runId + "-oversized.png";
    deliveryProofFixturePaths.push(deliveryInvalidMimePath, deliveryOversizePath);
    const rejectedMimeUpload = await ownerSession.client.storage
      .from("delivery-proof-private").upload(deliveryInvalidMimePath, Buffer.from("not an image"), {
        contentType: "application/pdf", upsert: false
      });
    assert.ok(rejectedMimeUpload.error, "Delivery-proof bucket must reject non-image MIME types");

    const oversizedBytes = Buffer.alloc(10 * 1024 * 1024 + 1, 0x61);
    const rejectedOversizeUpload = await ownerSession.client.storage
      .from("delivery-proof-private").upload(deliveryOversizePath, oversizedBytes, {
        contentType: "image/png", upsert: false
      });
    assert.ok(rejectedOversizeUpload.error, "Delivery-proof bucket must enforce its 10 MiB per-object limit");

    // First upload as dispatcher, then downgrade the same identity to safety_manager.
    // This gives the safety manager ownership of an object while proving that role
    // restrictions still prevent deleting it through the real Storage API.
    const safetyManagerOwnedProofPath = deliveryPrefix + runId + "-safety-manager-owned.png";
    deliveryProofFixturePaths.push(safetyManagerOwnedProofPath);
    const safetyManagerOwnedUpload = await safetyManagerSession.client.storage
      .from("delivery-proof-private").upload(safetyManagerOwnedProofPath, proofBytes, {
        contentType: "image/png", upsert: false
      });
    if (safetyManagerOwnedUpload.error) {
      throw new Error("Temporary dispatcher fixture could not upload the safety-manager ownership test object: " + safetyManagerOwnedUpload.error.message);
    }
    const { data: safetyManagerRoleRows, error: safetyManagerRoleUpdateError } = await admin.from("fleet_members")
      .update({ role: "safety_manager" })
      .eq("fleet_id", createdFleet.id)
      .eq("user_id", safetyManagerFixture.user.id)
      .select("role");
    if (safetyManagerRoleUpdateError || safetyManagerRoleRows?.length !== 1 || safetyManagerRoleRows[0]?.role !== "safety_manager") {
      throw new Error("Unable to change the marked fixture membership to safety_manager for Storage policy verification.");
    }

    const driverDeliveryUrl = await deliveryDriverSession.client.storage
      .from("delivery-proof-private").createSignedUrl(deliverySignaturePath, 60);
    if (driverDeliveryUrl.error || !driverDeliveryUrl.data?.signedUrl) {
      throw new Error("The active assigned driver could not read its own delivery signature.");
    }
    const ownerDeliveryUrl = await ownerSession.client.storage
      .from("delivery-proof-private").createSignedUrl(deliverySignaturePath, 60);
    if (ownerDeliveryUrl.error || !ownerDeliveryUrl.data?.signedUrl) {
      throw new Error("Fleet A owner could not create a short-lived URL for its own delivery signature.");
    }
    const safetyManagerDeliveryUrl = await safetyManagerSession.client.storage
      .from("delivery-proof-private").createSignedUrl(deliverySignaturePath, 60);
    if (safetyManagerDeliveryUrl.error || !safetyManagerDeliveryUrl.data?.signedUrl) {
      throw new Error("Fleet A safety manager must be able to read same-fleet delivery proof.");
    }
    const safetyManagerOwnedRead = await safetyManagerSession.client.storage
      .from("delivery-proof-private").createSignedUrl(safetyManagerOwnedProofPath, 60);
    if (safetyManagerOwnedRead.error || !safetyManagerOwnedRead.data?.signedUrl) {
      throw new Error("Safety manager must retain same-fleet read access to an object they uploaded before role change.");
    }
    const safetyManagerDelete = await safetyManagerSession.client.storage
      .from("delivery-proof-private").remove([safetyManagerOwnedProofPath]);
    assert.equal(safetyManagerDelete.error, null);
    assert.deepEqual(safetyManagerDelete.data, [], "Safety manager must not delete even an object they own");

    const safetyManagerUploadPath = deliveryPrefix + runId + "-safety-manager.png";
    deliveryProofFixturePaths.push(safetyManagerUploadPath);
    const safetyManagerUpload = await safetyManagerSession.client.storage
      .from("delivery-proof-private").upload(safetyManagerUploadPath, proofBytes, {
        contentType: "image/png", upsert: false
      });
    assert.ok(safetyManagerUpload.error, "Safety manager must not upload delivery-proof objects");

    const fleetBDeliveryUrl = await secondFleetOwnerSession.client.storage
      .from("delivery-proof-private").createSignedUrl(deliverySignaturePath, 60);
    assert.ok(fleetBDeliveryUrl.error, "Fleet B owner must not read Fleet A delivery proof by guessed object path");

    const fleetBDeliveryDelete = await secondFleetOwnerSession.client.storage
      .from("delivery-proof-private").remove([deliverySignaturePath]);
    assert.equal(fleetBDeliveryDelete.error, null);
    assert.deepEqual(fleetBDeliveryDelete.data, [], "Fleet B owner must not delete Fleet A's delivery signature");

    const fleetBDeliveryUpload = await secondFleetOwnerSession.client.storage
      .from("delivery-proof-private").upload(deliveryPrefix + runId + "-tamper.png", proofBytes, {
        contentType: "image/png", upsert: false
      });
    assert.ok(fleetBDeliveryUpload.error, "Fleet B owner must not upload into Fleet A's delivery-proof path");

    // An assigned driver may remove only their own unreferenced failed-upload
    // object. The fleet owner cannot delete an object uploaded by that driver.
    const deliveryOrphanPath = deliveryPrefix + runId + "-orphan.png";
    deliveryProofFixturePaths.push(deliveryOrphanPath);
    const { error: orphanUploadError } = await deliveryDriverSession.client.storage
      .from("delivery-proof-private").upload(deliveryOrphanPath, proofBytes, {
        contentType: "image/png", upsert: false
      });
    if (orphanUploadError) {
      throw new Error("Assigned driver could not upload a disposable unreferenced proof object: " + orphanUploadError.message);
    }
    const ownerOrphanDelete = await ownerSession.client.storage
      .from("delivery-proof-private").remove([deliveryOrphanPath]);
    assert.equal(ownerOrphanDelete.error, null);
    assert.deepEqual(ownerOrphanDelete.data, [], "Fleet A owner must not delete a proof object uploaded by a different user");
    const driverOrphanDelete = await deliveryDriverSession.client.storage
      .from("delivery-proof-private").remove([deliveryOrphanPath]);
    assert.equal(driverOrphanDelete.error, null);
    assert.equal(driverOrphanDelete.data?.length, 1, "Assigned driver must be able to clean up their own unreferenced upload");
    const { data: orphanRemainder, error: orphanListError } = await admin.storage
      .from("delivery-proof-private").list(deliveryPrefix, { search: runId + "-orphan.png", limit: 5 });
    if (orphanListError || orphanRemainder?.some(item => item.name === runId + "-orphan.png")) {
      throw new Error("The authorized orphan cleanup did not remove the exact disposable proof object.");
    }

    // These signed Storage fixtures remain intentionally unreferenced: verify
    // ownership-based cleanup of failed uploads without inserting an immutable
    // delivery_proofs row that would prevent the marked fleet from being removed.
    const ownerCannotDeleteDriverSignature = await ownerSession.client.storage
      .from("delivery-proof-private").remove([deliverySignaturePath]);
    assert.equal(ownerCannotDeleteDriverSignature.error, null);
    assert.deepEqual(ownerCannotDeleteDriverSignature.data, [], "Fleet owner cannot delete a proof object uploaded by the assigned driver");

    const ownerOwnPhotoDelete = await ownerSession.client.storage
      .from("delivery-proof-private").remove([deliveryPhotoPath]);
    assert.equal(ownerOwnPhotoDelete.error, null);
    assert.equal(ownerOwnPhotoDelete.data?.length, 1, "Fleet owner can clean up their own unreferenced photo upload");

    const driverOwnSignatureDelete = await deliveryDriverSession.client.storage
      .from("delivery-proof-private").remove([deliverySignaturePath]);
    assert.equal(driverOwnSignatureDelete.error, null);
    assert.equal(driverOwnSignatureDelete.data?.length, 1, "Assigned driver can clean up their own unreferenced signature upload");

    process.stdout.write("Live delivery-proof Storage passed: assigned-driver/owner uploads and reads, cross-fleet denial, immutable proof delete denial, own-unreferenced cleanup, MIME/size rejection, and exact fixture cleanup.\\n");


    const crossFleetPhotoUrl = await secondFleetOwnerSession.client.storage
      .from("incident-photos")
      .createSignedUrl(incidentPhotoFixturePath, 60);
    assert.ok(crossFleetPhotoUrl.error, "Fleet B owner must not mint a signed URL for Fleet A's private incident photo");

    const crossFleetPhotoDelete = await secondFleetOwnerSession.client.storage
      .from("incident-photos")
      .remove([incidentPhotoFixturePath]);
    // Supabase Storage may return an empty successful DELETE when RLS filters
    // the object rather than returning a policy error. Verify the object remains
    // readable by its owning fleet below instead of requiring an error object.
    assert.equal(crossFleetPhotoDelete.error, null, "RLS-filtered Storage deletion should not expose a provider error");
    assert.deepEqual(crossFleetPhotoDelete.data, [], "Fleet B owner must not delete Fleet A's private incident photo");

    const crossFleetPhotoUpload = await secondFleetOwnerSession.client.storage
      .from("incident-photos")
      .upload(createdFleet.id + "/incidents/" + runId + "-tamper.jpg", photoBytes, {
        contentType: "image/jpeg",
        upsert: false
      });
    assert.ok(crossFleetPhotoUpload.error, "Fleet B owner must not upload into Fleet A's folder using a guessed fleet UUID");

    const ownerPhotoStillReadable = await ownerSession.client.storage
      .from("incident-photos")
      .createSignedUrl(incidentPhotoFixturePath, 60);
    if (ownerPhotoStillReadable.error || !ownerPhotoStillReadable.data?.signedUrl) {
      throw new Error("Fleet A incident photo became inaccessible after denied cross-fleet attempts.");
    }

    // Create a second-fleet vehicle and incident using only the dedicated Test
    // service-role fixture client. The signed Fleet A owner then attempts BOLA
    // reads, updates, deletes and inserts against Fleet B identifiers.
    const { data: fleetBVehicle, error: fleetBVehicleError } = await admin
      .from("vehicles")
      .insert({
        fleet_id: secondFleet.id,
        registration_number: `CI-B-${runId.slice(0, 12)}`,
        make: "Synthetic",
        model: "Isolation Fixture"
      })
      .select("id,fleet_id,registration_number")
      .single();
    if (fleetBVehicleError || !fleetBVehicle?.id || fleetBVehicle.fleet_id !== secondFleet.id) {
      throw new Error("Unable to create the uniquely marked Fleet B vehicle fixture.");
    }

    const { data: fleetAVehicle, error: fleetAVehicleError } = await admin
      .from("vehicles")
      .insert({
        fleet_id: createdFleet.id,
        registration_number: `CI-A-${runId.slice(0, 12)}`,
        make: "Synthetic",
        model: "Registration Storage Fixture"
      })
      .select("id,fleet_id,registration_number")
      .single();
    if (fleetAVehicleError || !fleetAVehicle?.id || fleetAVehicle.fleet_id !== createdFleet.id) {
      throw new Error("Unable to create the uniquely marked Fleet A vehicle for registration Storage tests.");
    }

    // Registration documents are stored under fleet UUID / vehicle UUID / filename.
    // Only owners and fleet managers of that same fleet may upload or read them.
    registrationDocumentFixturePath = createdFleet.id + "/" + fleetAVehicle.id + "/" + runId + ".pdf";
    const registrationBytes = Buffer.from("%PDF-1.4\\n% TruckSafe synthetic private registration fixture\\n");
    const { error: registrationUploadError } = await ownerSession.client.storage
      .from("vehicle-registrations")
      .upload(registrationDocumentFixturePath, registrationBytes, {
        contentType: "application/pdf",
        upsert: false
      });
    if (registrationUploadError) {
      throw new Error("Fleet A owner could not upload its private vehicle registration fixture: " + registrationUploadError.message);
    }

    const ownerRegistrationUrl = await ownerSession.client.storage
      .from("vehicle-registrations")
      .createSignedUrl(registrationDocumentFixturePath, 60);
    if (ownerRegistrationUrl.error || !ownerRegistrationUrl.data?.signedUrl) {
      throw new Error("Fleet A owner could not create a short-lived signed URL for its private registration document.");
    }

    const crossFleetRegistrationUrl = await secondFleetOwnerSession.client.storage
      .from("vehicle-registrations")
      .createSignedUrl(registrationDocumentFixturePath, 60);
    assert.ok(crossFleetRegistrationUrl.error, "A non-manager from another fleet must not mint a signed URL for Fleet A's vehicle registration");

    const crossFleetRegistrationDelete = await secondFleetOwnerSession.client.storage
      .from("vehicle-registrations")
      .remove([registrationDocumentFixturePath]);
    assert.equal(crossFleetRegistrationDelete.error, null, "Storage may filter unauthorized registration deletes without an error");
    assert.deepEqual(crossFleetRegistrationDelete.data, [], "A non-manager from another fleet must not delete Fleet A's registration document");

    const crossFleetRegistrationUpload = await secondFleetOwnerSession.client.storage
      .from("vehicle-registrations")
      .upload(createdFleet.id + "/" + fleetAVehicle.id + "/" + runId + "-tamper.pdf", registrationBytes, {
        contentType: "application/pdf",
        upsert: false
      });
    assert.ok(crossFleetRegistrationUpload.error, "A non-manager from another fleet must not upload into Fleet A's vehicle registration folder");

    const ownerRegistrationStillReadable = await ownerSession.client.storage
      .from("vehicle-registrations")
      .createSignedUrl(registrationDocumentFixturePath, 60);
    if (ownerRegistrationStillReadable.error || !ownerRegistrationStillReadable.data?.signedUrl) {
      throw new Error("Fleet A registration document became inaccessible after denied cross-fleet attempts.");
    }


    const { data: fleetBIncident, error: fleetBIncidentError } = await admin
      .from("incidents")
      .insert({
        fleet_id: secondFleet.id,
        incident_type: "other",
        description: "Synthetic Fleet B isolation fixture",
        created_by: ambiguous.user.id,
        status: "open"
      })
      .select("id,fleet_id,description")
      .single();
    if (fleetBIncidentError || !fleetBIncident?.id || fleetBIncident.fleet_id !== secondFleet.id) {
      throw new Error("Unable to create the uniquely marked Fleet B incident fixture.");
    }

    const { data: fleetBMaintenance, error: fleetBMaintenanceError } = await admin
      .from("maintenance_records")
      .insert({
        fleet_id: secondFleet.id,
        vehicle_id: fleetBVehicle.id,
        maintenance_type: "routine",
        description: "Synthetic Fleet B isolation fixture",
        status: "scheduled"
      })
      .select("id,fleet_id,vehicle_id,description")
      .single();
    if (fleetBMaintenanceError || !fleetBMaintenance?.id || fleetBMaintenance.fleet_id !== secondFleet.id) {
      throw new Error("Unable to create the uniquely marked Fleet B maintenance fixture.");
    }

    const crossFleetVehicleRead = await ownerSession.client
      .from("vehicles").select("id,fleet_id").eq("id", fleetBVehicle.id);
    assert.equal(crossFleetVehicleRead.error, null, "cross-fleet vehicle read should be RLS-filtered, not leak an error");
    assert.deepEqual(crossFleetVehicleRead.data, [], "Fleet A owner must not read a Fleet B vehicle by guessed UUID");

    const crossFleetIncidentRead = await ownerSession.client
      .from("incidents").select("id,fleet_id").eq("id", fleetBIncident.id);
    assert.equal(crossFleetIncidentRead.error, null, "cross-fleet incident read should be RLS-filtered");
    assert.deepEqual(crossFleetIncidentRead.data, [], "Fleet A owner must not read a Fleet B incident by guessed UUID");

    const crossFleetMaintenanceRead = await ownerSession.client
      .from("maintenance_records").select("id,fleet_id").eq("id", fleetBMaintenance.id);
    assert.equal(crossFleetMaintenanceRead.error, null, "cross-fleet maintenance read should be RLS-filtered");
    assert.deepEqual(crossFleetMaintenanceRead.data, [], "Fleet A owner must not read Fleet B maintenance by guessed UUID");

    const crossFleetVehicleUpdate = await ownerSession.client
      .from("vehicles").update({ notes: "unauthorized Fleet A mutation" })
      .eq("id", fleetBVehicle.id).select("id");
    assert.equal(crossFleetVehicleUpdate.error, null);
    assert.deepEqual(crossFleetVehicleUpdate.data, [], "Fleet A owner must not update a Fleet B vehicle");

    const crossFleetIncidentUpdate = await ownerSession.client
      .from("incidents").update({ description: "unauthorized Fleet A mutation" })
      .eq("id", fleetBIncident.id).select("id");
    assert.equal(crossFleetIncidentUpdate.error, null);
    assert.deepEqual(crossFleetIncidentUpdate.data, [], "Fleet A owner must not update a Fleet B incident");

    const crossFleetMaintenanceUpdate = await ownerSession.client
      .from("maintenance_records").update({ description: "unauthorized Fleet A mutation" })
      .eq("id", fleetBMaintenance.id).select("id");
    assert.equal(crossFleetMaintenanceUpdate.error, null);
    assert.deepEqual(crossFleetMaintenanceUpdate.data, [], "Fleet A owner must not update Fleet B maintenance");

    const crossFleetVehicleDelete = await ownerSession.client
      .from("vehicles").delete().eq("id", fleetBVehicle.id).select("id");
    assert.equal(crossFleetVehicleDelete.error, null);
    assert.deepEqual(crossFleetVehicleDelete.data, [], "Fleet A owner must not delete a Fleet B vehicle");

    const crossFleetIncidentDelete = await ownerSession.client
      .from("incidents").delete().eq("id", fleetBIncident.id).select("id");
    assert.equal(crossFleetIncidentDelete.error, null);
    assert.deepEqual(crossFleetIncidentDelete.data, [], "Fleet A owner must not delete a Fleet B incident");

    const crossFleetMaintenanceDelete = await ownerSession.client
      .from("maintenance_records").delete().eq("id", fleetBMaintenance.id).select("id");
    assert.equal(crossFleetMaintenanceDelete.error, null);
    assert.deepEqual(crossFleetMaintenanceDelete.data, [], "Fleet A owner must not delete Fleet B maintenance");

    const crossFleetVehicleInsert = await ownerSession.client
      .from("vehicles").insert({
        fleet_id: secondFleet.id,
        registration_number: `CI-X-${runId.slice(0, 12)}`
      }).select("id");
    assert.ok(crossFleetVehicleInsert.error, "Fleet A owner must not insert a vehicle into Fleet B");

    const crossFleetIncidentInsert = await ownerSession.client
      .from("incidents").insert({
        fleet_id: secondFleet.id,
        incident_type: "other",
        description: "unauthorized cross-fleet insert",
        created_by: owner.user.id,
        status: "open"
      }).select("id");
    assert.ok(crossFleetIncidentInsert.error, "Fleet A owner must not insert an incident into Fleet B");

    const fleetBAfterAttempts = await admin
      .from("vehicles").select("id,notes").eq("id", fleetBVehicle.id).single();
    if (fleetBAfterAttempts.error || fleetBAfterAttempts.data?.notes != null) {
      throw new Error("Fleet B vehicle changed after cross-fleet update/delete attempts.");
    }
    const incidentBAfterAttempts = await admin
      .from("incidents").select("id,description").eq("id", fleetBIncident.id).single();
    if (incidentBAfterAttempts.error || incidentBAfterAttempts.data?.description !== "Synthetic Fleet B isolation fixture") {
      throw new Error("Fleet B incident changed after cross-fleet update/delete attempts.");
    }

    const maintenanceBAfterAttempts = await admin
      .from("maintenance_records").select("id,description").eq("id", fleetBMaintenance.id).single();
    if (maintenanceBAfterAttempts.error || maintenanceBAfterAttempts.data?.description !== "Synthetic Fleet B isolation fixture") {
      throw new Error("Fleet B maintenance record changed after cross-fleet update/delete attempts.");
    }

    process.stdout.write("Live cross-fleet BOLA checks passed: Fleet A owner could not read, insert, update or delete Fleet B vehicle, incident and maintenance records by identifier.\\n");

    const additionalMembers = fixtures
      .filter(item => item.role === "fleet_manager" || item.role === "dispatcher" || item.role === "ambiguous")
      .map(item => ({ fleet_id: createdFleet.id, user_id: item.user.id, role: item.role === "ambiguous" ? "driver" : item.role }));
    const { error: memberInsertError } = await admin.from("fleet_members").insert(additionalMembers);
    if (memberInsertError) {
      throw new Error(`Unable to create marked Test-only fleet memberships (code: ${memberInsertError?.code ?? "unknown"}; message: ${String(memberInsertError?.message ?? "no response").slice(0, 240)}).`);
    }

    for (const fixture of fixtures) {
      const session = fixture.role === "owner"
        ? ownerSession
        : await signInFixtureUser(url, anonKey, fixture.user, fixture.password);
      sessionsByUserId.set(fixture.user.id, session);
      if (fixture.role !== "unassigned" && fixture.role !== "ambiguous") {
        await assertMembershipAccess({
          ...session,
          userId: fixture.user.id,
          fleetId: createdFleet.id,
          role: fixture.role
        });
      }
      if (fixture.role === "ambiguous") {
        const { data: visibleMemberships, error: ambiguousReadError } = await session.client
          .from("fleet_members")
          .select("fleet_id,role")
          .eq("user_id", fixture.user.id)
          .limit(2);
        if (ambiguousReadError || !Array.isArray(visibleMemberships) || visibleMemberships.length !== 2) {
          throw new Error("Live RLS did not expose the two self-membership rows needed to detect an ambiguous fleet identity.");
        }
        const ambiguousAccess = await resolveFleetApiAccess(session.client, session.token);
        assert.equal(ambiguousAccess.status, 403, "a signed user with two fleet memberships must be denied");
        assert.equal(ambiguousAccess.reason, "fleet_membership_required");
      }
      await assertActualRouteAuthorization({
        url,
        anonKey,
        token: session.token,
        role: fixture.role
      });
      await assertActualHttpAuthorization({ baseUrl: httpServer.baseUrl, token: session.token, role: fixture.role });
    }
    await assertActualRouteAuthorization({
      url,
      anonKey,
      token: "invalid-signed-token",
      role: "invalid"
    });
    await assertActualHttpAuthorization({ baseUrl: httpServer.baseUrl, token: "invalid-signed-token", role: "invalid" });

    // Membership is re-read from Test Postgres on every API request: removing a row
    // must revoke an otherwise valid, still-signed JWT without requiring re-login.
    const dispatcher = fixtures.find(item => item.role === "dispatcher");
    const dispatcherSession = sessionsByUserId.get(dispatcher.user.id);
    if (!dispatcherSession) throw new Error("Missing signed Auth session for the dispatcher revocation fixture.");
    const { data: removedMembership, error: removeMembershipError } = await admin
      .from("fleet_members")
      .delete()
      .eq("fleet_id", createdFleet.id)
      .eq("user_id", dispatcher.user.id)
      .select("user_id,fleet_id");
    if (removeMembershipError || removedMembership?.length !== 1) {
      throw new Error("Test-only membership revocation fixture did not remove exactly one dispatcher membership.");
    }

    const { data: adminMembershipAfterRemoval, error: adminReadAfterRemovalError } = await admin
      .from("fleet_members")
      .select("fleet_id,role")
      .eq("fleet_id", createdFleet.id)
      .eq("user_id", dispatcher.user.id);
    if (adminReadAfterRemovalError || adminMembershipAfterRemoval?.length !== 0) {
      throw new Error("Test-only membership revocation did not persist: the service-role read still sees the dispatcher membership.");
    }

    const { data: verifiedDispatcher, error: verifyDispatcherError } = await dispatcherSession.authClient.auth.getUser(dispatcherSession.token);
    if (verifyDispatcherError || verifiedDispatcher?.user?.id !== dispatcher.user.id) {
      throw new Error("Membership revocation test session no longer resolves to the expected dispatcher identity.");
    }

    // Use a new PostgREST client after the mutation to ensure this assertion
    // models a new API request rather than relying on any prior client state.
    const revokedSession = await signInFixtureUser(url, anonKey, dispatcher.user, dispatcher.password);
    const { data: dispatcherMembershipAfterRemoval, error: dispatcherReadAfterRemovalError } = await revokedSession.client
      .from("fleet_members")
      .select("fleet_id,role")
      .eq("user_id", dispatcher.user.id)
      .limit(2);
    if (dispatcherReadAfterRemovalError || dispatcherMembershipAfterRemoval?.length !== 0) {
      throw new Error("Dispatcher's still-valid JWT can still read a fleet_members row after service-role membership removal.");
    }

    const revokedAccess = await resolveFleetApiAccess(revokedSession.client, revokedSession.token);
    assert.equal(revokedAccess.status, 403, "a valid JWT must lose fleet access immediately after membership removal");
    assert.equal(revokedAccess.reason, "fleet_membership_required");
    await assertActualRouteAuthorization({ url, anonKey, token: revokedSession.token, role: "unassigned" });
    await assertActualHttpAuthorization({ baseUrl: httpServer.baseUrl, token: revokedSession.token, role: "unassigned" });

    // A manager demotion must also take effect for the same signed JWT immediately.
    const manager = fixtures.find(item => item.role === "fleet_manager");
    const managerSession = sessionsByUserId.get(manager.user.id);
    if (!managerSession) throw new Error("Missing signed Auth session for the manager demotion fixture.");
    const { data: demotedRows, error: demotionError } = await admin
      .from("fleet_members")
      .update({ role: "driver" })
      .eq("fleet_id", createdFleet.id)
      .eq("user_id", manager.user.id)
      .eq("role", "fleet_manager")
      .select("user_id,role");
    if (demotionError || demotedRows?.length !== 1 || demotedRows[0].role !== "driver") {
      throw new Error("Test-only role-demotion fixture did not change exactly one fleet_manager membership to driver.");
    }
    const demotedGeneral = await resolveFleetApiAccess(managerSession.client, managerSession.token);
    assert.equal(demotedGeneral.status, 200, "demoted manager should retain ordinary driver fleet access");
    assert.equal(demotedGeneral.data.membership.role, "driver");
    const demotedManagerOnly = await resolveFleetApiAccess(managerSession.client, managerSession.token, {
      allowedRoles: ["owner", "fleet_manager"]
    });
    assert.equal(demotedManagerOnly.status, 403, "demoted manager must lose manager-only access without re-login");
    assert.equal(demotedManagerOnly.reason, "fleet_manager_required");
    await assertActualRouteAuthorization({ url, anonKey, token: managerSession.token, role: "driver" });
    await assertActualHttpAuthorization({ baseUrl: httpServer.baseUrl, token: managerSession.token, role: "driver" });

    // User-editable profile metadata must never grant fleet privileges.
    // Simulate a malicious profile claiming owner/admin while the authoritative
    // fleet_members row remains driver; keep using the same signed session.
    const { data: forgedProfile, error: forgedProfileError } = await admin.auth.admin.updateUserById(
      manager.user.id,
      { user_metadata: { role: "owner", fleet_role: "owner", is_admin: true } }
    );
    if (forgedProfileError || forgedProfile?.user?.id !== manager.user.id) {
      throw new Error("Test-only user_metadata privilege-forgery fixture could not update the disposable profile.");
    }
    const { data: authoritativeMembership, error: authoritativeMembershipError } = await managerSession.client
      .from("fleet_members")
      .select("role")
      .eq("fleet_id", createdFleet.id)
      .eq("user_id", manager.user.id)
      .maybeSingle();
    if (authoritativeMembershipError || authoritativeMembership?.role !== "driver") {
      throw new Error("User-editable profile metadata changed the authoritative fleet membership role.");
    }
    const forgedGeneral = await resolveFleetApiAccess(managerSession.client, managerSession.token);
    assert.equal(forgedGeneral.status, 200);
    assert.equal(forgedGeneral.data.membership.role, "driver",
      "user_metadata role claims must not override the database fleet_members role");
    const forgedManagerOnly = await resolveFleetApiAccess(managerSession.client, managerSession.token, {
      allowedRoles: ["owner", "fleet_manager"]
    });
    assert.equal(forgedManagerOnly.status, 403,
      "a user_metadata owner/admin claim must not grant manager-only access");
    assert.equal(forgedManagerOnly.reason, "fleet_manager_required");
    await assertActualRouteAuthorization({ url, anonKey, token: managerSession.token, role: "driver" });
    await assertActualHttpAuthorization({ baseUrl: httpServer.baseUrl, token: managerSession.token, role: "driver" });

    process.stdout.write(
      "Live Test Auth passed: seven signed Test identities, RLS visibility, actual route and HTTP authorization, invalid-token denial, immediate membership revocation, immediate manager-role demotion, and resistance to forged user_metadata privilege claims all matched expectations.\\n"
    );
  } catch (error) {
    testError = error instanceof Error
      ? new Error(error.stack || error.message, { cause: error })
      : error;
  } finally {
    for (const session of sessionsByUserId.values()) {
      await session.authClient.auth.signOut({ scope: "global" }).catch(() => {});
    }
    try {
      if (incidentPhotoFixturePath) {
        const { error: photoCleanupError } = await admin.storage
          .from("incident-photos")
          .remove([incidentPhotoFixturePath]);
        if (photoCleanupError) {
          throw new Error("Unable to remove the marked private incident photo fixture from Test Storage.");
        }
      }
      if (preTripRegistrationDocumentFixturePath) {
        const { error: preTripRegistrationCleanupError } = await admin.storage
          .from("vehicle-registrations")
          .remove([preTripRegistrationDocumentFixturePath]);
        if (preTripRegistrationCleanupError) {
          throw new Error("Unable to remove the marked pre-trip registration fixture from Test Storage.");
        }
      }
      if (tripLifecycleRegistrationDocumentFixturePath) {
        const { error: lifecycleRegistrationCleanupError } = await admin.storage
          .from("vehicle-registrations")
          .remove([tripLifecycleRegistrationDocumentFixturePath]);
        if (lifecycleRegistrationCleanupError) {
          throw new Error("Unable to remove the marked trip lifecycle registration fixture from Test Storage.");
        }
      }
      if (registrationDocumentFixturePath) {
        const { error: registrationCleanupError } = await admin.storage
          .from("vehicle-registrations")
          .remove([registrationDocumentFixturePath]);
        if (registrationCleanupError) {
          throw new Error("Unable to remove the marked private vehicle registration fixture from Test Storage.");
        }
      }
      if (deliveryProofFixturePaths.length) {
        const { error: deliveryProofCleanupError } = await admin.storage
          .from("delivery-proof-private")
          .remove(deliveryProofFixturePaths);
        if (deliveryProofCleanupError) {
          throw new Error("Unable to remove the exact marked delivery-proof fixture objects from Test Storage.");
        }
      }
      const removed = await cleanupMarkedFixtureUsers(admin);
      process.stdout.write(`Fixture cleanup completed; removed ${removed} marked Auth user(s) and their fleets.\n`);
    } catch (cleanupError) {
      throw new Error(
        "CRITICAL: disposable Test fixture cleanup failed; marked users and any undeleted fleet were retained for retry.",
        { cause: cleanupError }
      );
    } finally {
      if (httpServer) await httpServer.stop();
    }
  }

  if (testError) throw testError;
  process.stdout.write(`Stale fixtures cleaned before run: ${staleRemoved}.\n`);
}

main().catch(error => {
  process.stderr.write(`Live Test Auth integration failed: ${error.message}\n`);
  process.exitCode = 1;
});
