import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import { chromium } from "playwright";

function required(name) {
  const value = process.env[name];
  if (!value) throw new Error(`Missing required local-only environment value: ${name}`);
  return value;
}

function assertLoopbackUrl(raw, label) {
  const parsed = new URL(raw);
  if (!["127.0.0.1", "localhost", "::1"].includes(parsed.hostname)) {
    throw new Error(`Refusing non-loopback ${label} host: ${parsed.hostname}`);
  }
  return parsed.origin;
}

const url = assertLoopbackUrl(required("TRUCKSAFE_LOCAL_SUPABASE_URL"), "Supabase API");
const anonKey = required("TRUCKSAFE_LOCAL_SUPABASE_ANON_KEY");
const serviceRoleKey = required("TRUCKSAFE_LOCAL_SUPABASE_SERVICE_ROLE_KEY");
const baseUrl = assertLoopbackUrl(required("TRUCKSAFE_LOCAL_APP_URL"), "Next.js app");
assert.notEqual(anonKey, serviceRoleKey, "local anon and service-role keys must be distinct");

const admin = createClient(url, serviceRoleKey, {
  auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
});
const runId = randomUUID();
const suffix = runId.replaceAll("-", "").slice(0, 16);
const password = randomBytes(36).toString("base64url") + "A9!";
const ownerEmail = `local-owner-${runId}@example.invalid`;
const driverEmail = `local-driver-${runId}@example.invalid`;
const fleetName = `TRUCKSAFE_LOCAL_TRIP_${runId}`;
const taskTitle = `TRUCKSAFE LOCAL PERSISTED TRIP ${suffix}`;
const registration = `LOCAL-${suffix}`;
let registrationPath;

let browser;
let ownerId;
let driverId;
let fleetId;
let vehicleId;
let taskId;
let uploaded = false;

async function createConfirmedUser(email, fixtureRole) {
  const { data, error } = await admin.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
    app_metadata: { trucksafe_local_persisted_trip_fixture: runId, fixture_role: fixtureRole }
  });
  if (error || !data?.user?.id) throw new Error(`Local Auth fixture creation failed: ${error?.message ?? "missing user"}`);
  return data.user;
}

async function assertOne(result, label) {
  if (result.error || !result.data) throw new Error(`${label}: ${result.error?.message ?? "row missing"}`);
  return result.data;
}

async function readLifecycleRows(expectedStatus) {
  const [tripResult, taskResult, vehicleResult, inspectionResult] = await Promise.all([
    admin.from("trips").select("id,fleet_id,task_id,driver_id,vehicle_id,status,started_at,ended_at")
      .eq("fleet_id", fleetId).eq("task_id", taskId),
    admin.from("tasks").select("id,fleet_id,status").eq("id", taskId).eq("fleet_id", fleetId).single(),
    admin.from("vehicles").select("id,fleet_id,status").eq("id", vehicleId).eq("fleet_id", fleetId).single(),
    admin.from("inspections").select("id,fleet_id,trip_id,vehicle_id,driver_id,inspection_type,checklist,passed")
      .eq("fleet_id", fleetId).eq("vehicle_id", vehicleId).eq("driver_id", driverId)
      .eq("inspection_type", "pre_trip")
  ]);
  if (tripResult.error) throw tripResult.error;
  if (inspectionResult.error) throw inspectionResult.error;
  const task = await assertOne(taskResult, "Task persistence");
  const vehicle = await assertOne(vehicleResult, "Vehicle persistence");
  assert.equal(tripResult.data.length, 1, "exactly one trip must exist for the fixture task");
  assert.equal(inspectionResult.data.length, 1, "exactly one pre-trip inspection must exist for the fixture vehicle");
  const trip = tripResult.data[0];
  const inspection = inspectionResult.data[0];
  assert.equal(trip.fleet_id, fleetId);
  assert.equal(trip.task_id, taskId);
  assert.equal(trip.driver_id, driverId);
  assert.equal(trip.vehicle_id, vehicleId);
  assert.equal(trip.status, expectedStatus);
  assert.ok(trip.started_at, "trip start timestamp must be persisted");
  assert.equal(inspection.trip_id, trip.id);
  assert.equal(inspection.passed, true);
  assert.equal(inspection.driver_id, driverId);
  assert.equal(inspection.vehicle_id, vehicleId);
  return { trip, task, vehicle, inspection };
}

try {
  const owner = await createConfirmedUser(ownerEmail, "owner");
  ownerId = owner.id;
  const driver = await createConfirmedUser(driverEmail, "driver");
  driverId = driver.id;

  const ownerClient = createClient(url, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  const ownerLogin = await ownerClient.auth.signInWithPassword({ email: ownerEmail, password });
  if (ownerLogin.error || ownerLogin.data.user?.id !== ownerId) {
    throw new Error(`Local owner sign-in failed: ${ownerLogin.error?.message ?? "wrong identity"}`);
  }

  const fleet = await assertOne(
    await admin.from("fleets").insert({ name: fleetName, owner_user_id: ownerId }).select("id,name").single(),
    "Fleet fixture creation"
  );
  fleetId = fleet.id;
  assert.equal(fleet.name, fleetName);

  const ownerMembership = await assertOne(
    await admin.from("fleet_members").select("fleet_id,user_id,role")
      .eq("fleet_id", fleetId).eq("user_id", ownerId).single(),
    "Owner membership trigger"
  );
  assert.equal(ownerMembership.role, "owner");

  const driverMembership = await admin.from("fleet_members").insert({
    fleet_id: fleetId, user_id: driverId, role: "driver"
  });
  if (driverMembership.error) throw new Error(`Driver membership fixture failed: ${driverMembership.error.message}`);

  const driverRow = await assertOne(
    await admin.from("drivers").insert({
      fleet_id: fleetId, user_id: driverId,
      full_name: "Synthetic Local Browser Driver",
      license_expires_at: "2099-12-31",
      status: "active"
    }).select("id").single(),
    "Driver fixture creation"
  );
  driverId = driverRow.id;

  vehicleId = randomUUID();
  registrationPath = `${fleetId}/${vehicleId}/local-trip-${suffix}.pdf`;
  const uploadedAt = new Date().toISOString();

  const vehicle = await assertOne(
    await ownerClient.from("vehicles").insert({
      id: vehicleId,
      fleet_id: fleetId,
      registration_number: registration,
      make: "Synthetic",
      model: "Local persisted lifecycle fixture",
      status: "available",
      test_due_at: "2099-12-31",
      insurance_due_at: "2099-12-31",
      registration_due_at: "2099-12-31"
    }).select("id").single(),
    "Vehicle fixture creation with synthetic compliance evidence"
  );
  assert.equal(vehicle.id, vehicleId);

  const upload = await ownerClient.storage.from("vehicle-registrations").upload(
    registrationPath,
    Buffer.from("%PDF-1.4\\n% TruckSafe synthetic local-only registration fixture\\n"),
    { contentType: "application/pdf", upsert: false }
  );
  if (upload.error) throw new Error(`Local private registration upload failed: ${upload.error.message}`);
  uploaded = true;

  // The database guard deliberately strips registration evidence on INSERT.
  // Attach the uploaded private document through the normal owner UPDATE path.
  const attachedDocument = await assertOne(
    await ownerClient.from("vehicles").update({
      registration_document_path: registrationPath,
      registration_document_uploaded_at: uploadedAt
    }).eq("id", vehicleId).eq("fleet_id", fleetId).select("id").single(),
    "Attach uploaded registration document through owner-authorized update"
  );
  assert.equal(attachedDocument.id, vehicleId);

  const review = await ownerClient.rpc("review_vehicle_registration", {
    p_vehicle_id: vehicleId,
    p_decision: "verified",
    p_note: "Local disposable CI fixture; synthetic document, not real vehicle evidence"
  });
  if (review.error || review.data?.status !== "verified") {
    throw new Error(`Trusted local registration review failed: ${review.error?.message ?? JSON.stringify(review.data)}`);
  }

  const task = await assertOne(
    await admin.from("tasks").insert({
      fleet_id: fleetId,
      title: taskTitle,
      description: "Synthetic local-only browser lifecycle test",
      pickup_address: "Local synthetic origin",
      delivery_address: "Local synthetic destination",
      assigned_driver_id: driverId,
      assigned_vehicle_id: vehicleId,
      status: "assigned",
      created_by: ownerId
    }).select("id,title,status").single(),
    "Assigned task fixture creation"
  );
  taskId = task.id;

  const browserClient = await chromium.launch({ headless: true });
  browser = browserClient;
  const context = await browser.newContext();
  const page = await context.newPage();
  const rpcCalls = { start_trip_with_inspection: [], finish_trip: [] };
  const nonLocalPostgrestRequests = [];
  const lifecycleRpcResponses = [];
  page.on("response", async response => {
    if (!response.url().includes("/rest/v1/rpc/start_trip_with_inspection")) return;
    let body = "";
    try { body = await response.text(); } catch {}
    lifecycleRpcResponses.push({ status: response.status(), body });
  });
  page.on("request", request => {
    const parsed = new URL(request.url());
    if (parsed.hostname !== new URL(url).hostname || parsed.port !== new URL(url).port) return;
    const match = parsed.pathname.match(/\/rest\/v1\/rpc\/(start_trip_with_inspection|finish_trip)$/);
    if (match) rpcCalls[match[1]].push(request);
  });
  page.on("request", request => {
    if (request.url().includes("/rest/v1/") && !request.url().startsWith(url + "/")) {
      nonLocalPostgrestRequests.push(request.url());
    }
  });

  await page.goto(baseUrl, { waitUntil: "domcontentloaded" });
  await page.getByLabel("כתובת אימייל").fill(driverEmail);
  await page.getByLabel("סיסמה", { exact: true }).fill(password);
  await page.getByRole("button", { name: "התחברות", exact: true }).click();
  await page.getByText("התחברת בהצלחה.", { exact: true }).waitFor({ timeout: 30000 });
  await page.getByRole("link", { name: /משימות ונסיעות/ }).click();
  await page.waitForURL("**/tasks", { timeout: 30000 });
  await page.locator("section.fleet-panel").filter({ hasText: "מעקב ועדכון נסיעות שהתחילו" }).locator("article.task-card").filter({ hasText: taskTitle }).waitFor({ state: "visible", timeout: 30000 });
  await page.locator("section.fleet-panel").filter({ hasText: "יצירת משימות, שיוך נהגים וכלי רכב ומעקב סטטוס" }).locator("article.task-card").filter({ hasText: taskTitle }).waitFor({ state: "visible", timeout: 30000 });
  await page.locator("section.fleet-panel").filter({ hasText: "יצירת משימות, שיוך נהגים וכלי רכב ומעקב סטטוס" }).locator("article.task-card").filter({ hasText: taskTitle }).waitFor({ state: "visible", timeout: 30000 });

  const taskCard = page.locator("article.task-card").filter({ hasText: taskTitle });
  await taskCard.getByRole("button", { name: /פתיחת נסיעה/ }).click();
  const checklistButton = page.getByRole("button", { name: "אישור בדיקה ופתיחת נסיעה", exact: true });
  await checklistButton.waitFor({ state: "visible" });
  await assert.equal(await checklistButton.isDisabled(), true, "start must remain disabled before all seven checklist answers");
  const checklistLabels = [
    "צמיגים ולחץ אוויר תקינים",
    "בלמים ובלם חניה תקינים",
    "אורות, איתותים וצופר תקינים",
    "מראות, שמשות ומגבים תקינים",
    "אין נזילות או נזק גלוי",
    "המטען מאובטח והמשקל מתאים",
    "מסמכי רכב ורישיון נהיגה בתוקף"
  ];
  for (const label of checklistLabels) await page.getByLabel(label, { exact: true }).selectOption("ok");
  assert.equal(await checklistButton.isDisabled(), false, "start should enable only after all seven answers");
  await checklistButton.click();
  try {
    await page.getByText("בדיקת הרכב נשמרה והנסיעה נפתחה בהצלחה.", { exact: true }).waitFor({ timeout: 30000 });
  } catch (error) {
    const visibleMessages = await page.locator(".auth-message").allTextContents().catch(() => []);
    const rpcRows = await admin.from("trips").select("id,status,task_id,driver_id,vehicle_id").eq("task_id", taskId);
    throw new Error([
      "Browser did not confirm trip start.",
      `Visible messages: ${JSON.stringify(visibleMessages)}`,
      `Start RPC responses: ${JSON.stringify(lifecycleRpcResponses)}`,
      `Persisted trips for fixture task: ${JSON.stringify(rpcRows.data ?? rpcRows.error?.message)}`,
      `Start RPC request count: ${rpcCalls.start_trip_with_inspection.length}`,
      error.message
    ].join("\\n"));
  }
  assert.equal(rpcCalls.start_trip_with_inspection.length, 1, "browser must call the real start RPC exactly once");
  assert.equal(rpcCalls.finish_trip.length, 0);
  assert.deepEqual(nonLocalPostgrestRequests, [], "browser must not contact a hosted PostgREST endpoint");
  let state = await readLifecycleRows("active");
  assert.equal(state.task.status, "in_progress");
  assert.equal(state.vehicle.status, "on_trip");
  const tripId = state.trip.id;

  await page.reload({ waitUntil: "domcontentloaded" });
  await page.locator("article.task-card").filter({ hasText: taskTitle }).waitFor({ state: "visible", timeout: 30000 });
  await page.getByRole("button", { name: "סיום נסיעה", exact: true }).waitFor({ state: "visible", timeout: 30000 });
  assert.equal((await admin.from("trips").select("id").eq("id", tripId).single()).data.id, tripId,
    "same active trip must remain after browser reload");

  await page.getByRole("button", { name: "סיום נסיעה", exact: true }).click();
  await page.getByText("הנסיעה והמשימה הסתיימו וסטטוס הרכב עודכן.", { exact: true }).waitFor({ timeout: 30000 });
  assert.equal(rpcCalls.finish_trip.length, 1, "browser must call the real finish RPC exactly once");
  state = await readLifecycleRows("completed");
  assert.equal(state.trip.id, tripId, "finish must update the same trip");
  assert.ok(state.trip.ended_at, "trip end timestamp must be persisted");
  assert.equal(state.task.status, "completed");
  assert.equal(state.vehicle.status, "available");

  await page.reload({ waitUntil: "domcontentloaded" });
  await page.locator("article.task-card").filter({ hasText: taskTitle }).waitFor({ state: "visible", timeout: 30000 });
  assert.equal(await page.getByRole("button", { name: "סיום נסיעה", exact: true }).count(), 0,
    "completed trip must not reappear as an active trip after reload");
  state = await readLifecycleRows("completed");
  assert.equal(state.trip.id, tripId);
  assert.equal(rpcCalls.start_trip_with_inspection.length, 1);
  assert.equal(rpcCalls.finish_trip.length, 1);
  assert.deepEqual(nonLocalPostgrestRequests, [], "browser must remain local-only for the full lifecycle");

  console.log(JSON.stringify({
    result: "passed",
    isolation: "loopback-only local Supabase",
    runId,
    fleetId,
    driverId,
    vehicleId,
    taskId,
    tripId,
    checks: [
      "real local Auth browser sign-in",
      "seven-item checklist disabled until complete",
      "real start_trip_with_inspection browser RPC",
      "trip, inspection, task and vehicle persisted",
      "active trip survived full page reload",
      "real finish_trip browser RPC",
      "completed state persisted and survived reload",
      "exactly one start and one finish RPC"
    ]
  }, null, 2));
  await context.close();
} catch (error) {
  console.error(error);
  process.exitCode = 1;
} finally {
  if (browser) await browser.close().catch(() => {});
  if (uploaded && fleetId) {
    await admin.storage.from("vehicle-registrations").remove([registrationPath]).catch(() => {});
  }
  // The entire Auth/DB/Storage stack is disposable and is destroyed by the workflow
  // even after failures; no hosted fixture cleanup or remote delete path exists.
}
