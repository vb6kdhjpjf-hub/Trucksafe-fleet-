import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";

const url = process.env.LOCAL_SUPABASE_URL;
const anonKey = process.env.LOCAL_SUPABASE_ANON_KEY;
const serviceRoleKey = process.env.LOCAL_SUPABASE_SERVICE_ROLE_KEY;
if (!url || !anonKey || !serviceRoleKey) throw new Error("Local Supabase URL and keys are required.");
const parsed = new URL(url);
if (!["127.0.0.1", "localhost"].includes(parsed.hostname) ||
    parsed.protocol !== "http:" ||
    /yxxrgblpqzhnnyojbwcr|jqebxlhhffwiebijiug/.test(url) ||
    anonKey === serviceRoleKey) {
  throw new Error("Refusing trip lifecycle E2E: only the disposable local Supabase stack is permitted.");
}
const admin = createClient(url, serviceRoleKey, {
  auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
});
const runId = randomUUID();
const email = `trucksafe-local-trip-${runId}@example.invalid`;
const password = "TruckSafe-Local-" + randomBytes(24).toString("base64url");
const port = 3192;
const baseUrl = `http://127.0.0.1:${port}`;
let server;
let browser;
let userId;
let fleetId;
let vehicleId;
let taskId;
let registrationPath;
const fail = (label, error) => {
  if (error) throw new Error(label + ": " + (error.message || String(error)));
};
async function waitFor(label, read, predicate, timeout = 15000) {
  const until = Date.now() + timeout;
  let last;
  while (Date.now() < until) {
    last = await read();
    if (predicate(last)) return last;
    await new Promise(resolve => setTimeout(resolve, 250));
  }
  throw new Error("Timed out waiting for " + label + "; last result: " + JSON.stringify(last));
}
async function startServer() {
  const env = {
    ...process.env,
    PORT: String(port),
    NEXT_PUBLIC_SUPABASE_URL: url,
    NEXT_PUBLIC_SUPABASE_ANON_KEY: anonKey,
    // Local Supabase has no production CAPTCHA provider. The browser harness
    // supplies a deterministic Turnstile callback before the app loads.
    NEXT_PUBLIC_TURNSTILE_SITE_KEY: "1x00000000000000000000AA",
    TRUCK_ROUTING_PROVIDER: "disabled",
    TRUCK_RESTRICTION_COVERAGE_APPROVED: "false",
    HERE_API_KEY: "",
    PTV_API_KEY: ""
  };
  delete env.SUPABASE_SERVICE_ROLE_KEY;
  delete env.SUPABASE_TEST_SERVICE_ROLE_KEY;
  server = spawn(process.execPath, ["node_modules/next/dist/bin/next", "start", "-H", "127.0.0.1", "-p", String(port)], {
    cwd: process.cwd(), env, stdio: ["ignore", "pipe", "pipe"]
  });
  let output = "";
  server.stdout.on("data", chunk => output += chunk.toString());
  server.stderr.on("data", chunk => output += chunk.toString());
  for (let attempt = 0; attempt < 60; attempt++) {
    if (server.exitCode !== null) throw new Error("Local Next server exited: " + output.slice(-3000));
    try {
      const response = await fetch(baseUrl + "/");
      if (response.status === 200) return;
    } catch {}
    await new Promise(resolve => setTimeout(resolve, 500));
  }
  throw new Error("Local Next server did not become ready: " + output.slice(-3000));
}
async function main() {
  const created = await admin.auth.admin.createUser({
    email, password, email_confirm: true,
    app_metadata: { trucksafe_local_trip_e2e: runId }
  });
  fail("Create local Auth user", created.error);
  userId = created.data.user.id;

  const fleet = await admin.from("fleets").insert({
    name: "TRUCKSAFE_LOCAL_TRIP_" + runId,
    owner_user_id: userId
  }).select("id").single();
  fail("Create local fleet", fleet.error);
  fleetId = fleet.data.id;

  const membership = await admin.from("fleet_members").select("role")
    .eq("fleet_id", fleetId).eq("user_id", userId).maybeSingle();
  fail("Read owner membership", membership.error);
  assert.equal(membership.data?.role, "owner", "Fleet owner membership trigger must create owner role.");

  const driverEmail = `trucksafe-local-driver-${runId}@example.invalid`;
  const driverPassword = "TruckSafe-Driver-" + randomBytes(24).toString("base64url");
  const driverCreated = await admin.auth.admin.createUser({
    email: driverEmail, password: driverPassword, email_confirm: true,
    app_metadata: { trucksafe_local_trip_e2e: runId }
  });
  fail("Create local driver Auth user", driverCreated.error);
  const driverUserId = driverCreated.data.user.id;
  const driverMember = await admin.from("fleet_members").insert({
    fleet_id: fleetId, user_id: driverUserId, role: "driver"
  });
  fail("Create local driver membership", driverMember.error);
  const driver = await admin.from("drivers").insert({
    fleet_id: fleetId, user_id: driverUserId, full_name: "TruckSafe Local E2E Driver",
    license_class: "C", license_expires_at: "2099-12-31", status: "active"
  }).select("id").single();
  fail("Create local driver record", driver.error);
  const driverId = driver.data.id;

  const vehicle = await admin.from("vehicles").insert({
    fleet_id: fleetId, registration_number: "LOCAL-" + runId.slice(0, 8),
    make: "Synthetic", model: "Local E2E Vehicle", status: "available"
  }).select("id").single();
  fail("Create local vehicle", vehicle.error);
  vehicleId = vehicle.data.id;
  registrationPath = fleetId + "/" + vehicleId + "/local-trip-" + runId + ".pdf";

  // The disposable local Storage bucket is test fixture configuration, not copied from Test.
  const bucket = await admin.storage.createBucket("vehicle-registrations", { public: false });
  if (bucket.error && !/already exists/i.test(bucket.error.message || "")) {
    fail("Create local vehicle registration bucket", bucket.error);
  }
  const ownerClient = createClient(url, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  const ownerLogin = await ownerClient.auth.signInWithPassword({ email, password });
  fail("Sign in local owner", ownerLogin.error);
  const ownerSession = createClient(url, anonKey, {
    global: { headers: { Authorization: "Bearer " + ownerLogin.data.session.access_token } },
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  const upload = await ownerSession.storage.from("vehicle-registrations").upload(
    registrationPath, Buffer.from("%PDF-1.4\\n% Synthetic local-only registration fixture\\n"),
    { contentType: "application/pdf", upsert: false }
  );
  fail("Upload synthetic local registration evidence", upload.error);
  const compliance = await ownerSession.from("vehicles").update({
    test_due_at: "2099-12-31", insurance_due_at: "2099-12-31",
    registration_due_at: "2099-12-31", registration_document_path: registrationPath,
    registration_document_uploaded_at: new Date().toISOString()
  }).eq("fleet_id", fleetId).eq("id", vehicleId);
  fail("Set local vehicle compliance evidence", compliance.error);
  const review = await ownerSession.rpc("review_vehicle_registration", {
    p_vehicle_id: vehicleId, p_decision: "verified",
    p_note: "Synthetic local-only E2E fixture; not real vehicle evidence"
  });
  fail("Verify local synthetic vehicle registration", review.error);
  assert.equal(review.data?.status, "verified", "Registration review RPC must approve the local synthetic fixture.");

  // Trip-start compliance is intentionally enforced by the real database trigger.
  // Upload actual PDF objects and create/review document rows as the authenticated
  // fleet owner; never seed storage.objects metadata or bypass verification.
  const complianceBucket = await admin.storage.createBucket("fleet-compliance-documents", { public: false });
  if (complianceBucket.error && !/already exists/i.test(complianceBucket.error.message || "")) {
    fail("Create local fleet compliance document bucket", complianceBucket.error);
  }
  const compliancePdf = Buffer.from(
    "%PDF-1.4\\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\\n" +
    "2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\\n" +
    "trailer<</Root 1 0 R>>\\n%%EOF\\n",
    "utf8"
  );
  async function createVerifiedComplianceDocument({ entityType, entityId, documentType, filename, title }) {
    const documentId = randomUUID();
    const filePath = [fleetId, entityType, entityId, documentId, filename].join("/");
    const uploaded = await ownerSession.storage.from("fleet-compliance-documents").upload(
      filePath, compliancePdf, { contentType: "application/pdf", upsert: false }
    );
    fail("Upload local " + documentType + " PDF through Supabase Storage", uploaded.error);
    const inserted = await ownerSession.from("fleet_compliance_documents").insert({
      id: documentId,
      fleet_id: fleetId,
      entity_type: entityType,
      vehicle_id: entityType === "vehicle" ? entityId : null,
      driver_id: entityType === "driver" ? entityId : null,
      document_type: documentType,
      title,
      file_path: filePath,
      original_filename: filename,
      mime_type: "application/pdf",
      file_size_bytes: compliancePdf.length,
      issued_at: "2026-01-01",
      expires_at: "2099-12-31",
      uploaded_by: userId
    }).select("id,verification_status").single();
    fail("Create pending local " + documentType + " document record", inserted.error);
    assert.equal(inserted.data.verification_status, "pending");
    const verified = await ownerSession.from("fleet_compliance_documents").update({
      verification_status: "verified",
      verified_at: new Date().toISOString(),
      verified_by: userId,
      verification_note: "Synthetic local-only E2E fixture reviewed by the authenticated fleet owner"
    }).eq("fleet_id", fleetId).eq("id", documentId)
      .select("id,verification_status,verified_by,verified_at").single();
    fail("Verify local " + documentType + " document through authenticated review update", verified.error);
    assert.equal(verified.data.verification_status, "verified");
    assert.equal(verified.data.verified_by, userId);
    assert.ok(verified.data.verified_at);
  }
  await createVerifiedComplianceDocument({
    entityType: "driver", entityId: driverId, documentType: "driver_license",
    filename: "local-trip-driver-license.pdf", title: "Local E2E driver licence"
  });
  await createVerifiedComplianceDocument({
    entityType: "vehicle", entityId: vehicleId, documentType: "vehicle_test",
    filename: "local-trip-vehicle-test.pdf", title: "Local E2E vehicle inspection"
  });
  await createVerifiedComplianceDocument({
    entityType: "vehicle", entityId: vehicleId, documentType: "vehicle_insurance",
    filename: "local-trip-vehicle-insurance.pdf", title: "Local E2E vehicle insurance"
  });

  const taskTitle = "TruckSafe Local Trip E2E " + runId.slice(0, 8);
  const task = await admin.from("tasks").insert({
    fleet_id: fleetId, title: taskTitle, assigned_driver_id: driverId,
    assigned_vehicle_id: vehicleId, status: "assigned", created_by: userId
  }).select("id").single();
  fail("Create local assigned task", task.error);
  taskId = task.data.id;

  // Capture the exact local fixture relationships before the authenticated browser flow.
  const [fixtureDriver, fixtureTask, fixtureVehicle, fixtureMembership] = await Promise.all([
    admin.from("drivers").select("id,user_id,fleet_id,status").eq("id", driverId).single(),
    admin.from("tasks").select("id,fleet_id,assigned_driver_id,assigned_vehicle_id,status").eq("id", taskId).single(),
    admin.from("vehicles").select("id,fleet_id,assigned_driver_id,status").eq("id", vehicleId).single(),
    admin.from("fleet_members").select("role").eq("fleet_id", fleetId).eq("user_id", driverUserId).single()
  ]);
  for (const result of [fixtureDriver, fixtureTask, fixtureVehicle, fixtureMembership]) {
    fail("Read local trip authorization fixture", result.error);
  }
  assert.equal(fixtureDriver.data.user_id, driverUserId);
  assert.equal(fixtureTask.data.assigned_driver_id, driverId);
  assert.equal(fixtureTask.data.assigned_vehicle_id, vehicleId);
  assert.equal(fixtureTask.data.status, "assigned");
  assert.equal(fixtureVehicle.data.fleet_id, fleetId);
  assert.equal(fixtureMembership.data.role, "driver");
  const driverAuthClient = createClient(url, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  const driverAuth = await driverAuthClient.auth.signInWithPassword({ email: driverEmail, password: driverPassword });
  fail("Sign in local driver for authorization diagnostics", driverAuth.error);
  assert.equal(driverAuth.data.user.id, driverUserId);
  process.stdout.write("PASS: local driver JWT, fleet membership, task assignment, and vehicle fleet linkage match before browser trip start.\\n");

  await startServer();
  const { chromium } = await import("playwright");
  browser = await chromium.launch({ headless: true, args: ["--no-sandbox"] });
  const context = await browser.newContext({ viewport: { width: 1440, height: 1000 } });
  const page = await context.newPage();
  await page.addInitScript(() => {
    window.turnstile = {
      render(_container, options) {
        queueMicrotask(() => options.callback("trucksafe-local-e2e-turnstile-token"));
        return "trucksafe-local-e2e-widget";
      },
      reset() {},
      remove() {}
    };
  });
  const pageErrors = [];
  const consoleErrors = [];
  const failedRequests = [];
  page.on("pageerror", error => pageErrors.push(error.message));
  page.on("console", message => { if (message.type() === "error") consoleErrors.push(message.text()); });
  page.on("requestfailed", request => failedRequests.push({ url: request.url(), error: request.failure()?.errorText || "unknown" }));
  const rpcRequests = [];
  const rpcResponses = [];
  page.on("request", request => {
    if (request.method() === "POST" && /\/rest\/v1\/rpc\/(start_trip_with_inspection|finish_trip)/.test(request.url())) {
      rpcRequests.push({ url: request.url(), payload: request.postDataJSON() });
    }
  });
  page.on("response", async response => {
    if (response.request().method() === "POST" &&
        /\/rest\/v1\/rpc\/(start_trip_with_inspection|finish_trip)/.test(response.url())) {
      let body = null;
      try { body = await response.json(); } catch {}
      rpcResponses.push({ url: response.url(), status: response.status(), body });
    }
  });
  const response = await page.goto(baseUrl + "/", { waitUntil: "domcontentloaded" });
  assert.equal(response?.status(), 200, "Local app homepage must return HTTP 200.");
  await page.locator('form.auth-form input[type="email"]').fill(driverEmail);
  await page.locator('form.auth-form input[type="password"]').fill(driverPassword);
  await page.locator('form.auth-form button[type="submit"]').click();
  await page.locator(".auth-message").filter({ hasText: "התחברת בהצלחה." }).waitFor({ state: "visible", timeout: 20000 });
  await page.waitForFunction(() => Object.keys(localStorage).some(key => key.startsWith("sb-") && key.endsWith("-auth-token")), { timeout: 10000 });
  // The test authenticates through the real login form, then opens the protected
  // task route directly. This avoids coupling the lifecycle test to dashboard
  // navigation markup while still exercising the driver's authenticated route.
  await page.goto(baseUrl + "/tasks", { waitUntil: "domcontentloaded" });
  try {
    await page.getByRole("heading", { name: "משימות ונסיעות" }).waitFor({ state: "visible", timeout: 30000 });
  } catch (error) {
    const diagnostics = {
      url: page.url(),
      body: (await page.locator("body").innerText().catch(() => "")).slice(0, 5000),
      pageErrors,
      consoleErrors: consoleErrors.slice(-20),
      failedRequests: failedRequests.slice(-20)
    };
    throw new Error("Driver task page did not load after login: " + JSON.stringify(diagnostics) + "; " + error.message);
  }
  const card = page.locator(".task-card").filter({ hasText: taskTitle });
  await card.waitFor({ state: "visible", timeout: 20000 });
  await card.getByRole("button", { name: /פתיחת נסיעה/ }).click();
  await page.getByRole("heading", { name: "בדיקת רכב לפני יציאה" }).waitFor({ state: "visible", timeout: 10000 });
  const items = [
    "צמיגים ולחץ אוויר תקינים", "בלמים ובלם חניה תקינים",
    "אורות, איתותים וצופר תקינים", "מראות, שמשות ומגבים תקינים",
    "אין נזילות או נזק גלוי", "המטען מאובטח והמשקל מתאים",
    "מסמכי רכב ורישיון נהיגה בתוקף"
  ];
  for (const item of items) await page.getByLabel(item).selectOption("ok");
  const startButton = page.getByRole("button", { name: "אישור בדיקה ופתיחת נסיעה" });
  assert.equal(await startButton.isEnabled(), true, "All seven passing checks must enable trip start.");
  await startButton.click();
  const startResultMessage = page.locator(".auth-message").filter({
    hasText: /בדיקת הרכב נשמרה והנסיעה נפתחה בהצלחה|לא ניתן לפתוח נסיעה או לשמור בדיקת רכב|הבדיקה נשמרה, אך הנסיעה לא נפתחה/
  });
  await startResultMessage.waitFor({ state: "visible", timeout: 20000 });
  const startResultText = await startResultMessage.innerText();
  assert.equal(startResultText, "בדיקת הרכב נשמרה והנסיעה נפתחה בהצלחה.",
    `Trip start must succeed; application reported: ${startResultText}; database response: ${JSON.stringify(rpcResponses)}`);
  assert.equal(rpcRequests.length, 1, "Exactly one real trip-start RPC must be sent.");
  assert.match(rpcRequests[0].url, /start_trip_with_inspection/);
  assert.equal(rpcRequests[0].payload.p_task_id, taskId);
  assert.equal(rpcRequests[0].payload.p_driver_id, driverId);
  assert.equal(rpcRequests[0].payload.p_vehicle_id, vehicleId);
  const started = await waitFor("persisted active trip and pre-trip inspection", async () => {
    const [trips, inspections, tasks, vehicles] = await Promise.all([
      admin.from("trips").select("id,status,task_id,driver_id,vehicle_id,started_at,ended_at").eq("task_id", taskId),
      admin.from("inspections").select("id,trip_id,vehicle_id,driver_id,inspection_type,checklist,passed").eq("vehicle_id", vehicleId).eq("inspection_type", "pre_trip"),
      admin.from("tasks").select("status").eq("id", taskId).single(),
      admin.from("vehicles").select("status").eq("id", vehicleId).single()
    ]);
    for (const result of [trips, inspections, tasks, vehicles]) fail("Read persisted active lifecycle state", result.error);
    return { trips: trips.data, inspections: inspections.data, task: tasks.data, vehicle: vehicles.data };
  }, x => x.trips?.length === 1 && x.inspections?.length === 1 &&
    x.task?.status === "in_progress" && x.vehicle?.status === "on_trip");
  const trip = started.trips[0];
  assert.equal(trip.status, "active");
  assert.equal(trip.driver_id, driverId);
  assert.equal(trip.vehicle_id, vehicleId);
  assert.ok(trip.started_at);
  assert.equal(trip.ended_at, null);
  assert.equal(started.inspections[0].trip_id, trip.id);
  assert.equal(started.inspections[0].passed, true);
  const activePanel = page.locator(".fleet-panel").filter({
    has: page.getByRole("heading", { name: "נסיעות פעילות" })
  });
  const activeCard = activePanel.locator(".task-card").filter({ hasText: taskTitle });
  await activeCard.waitFor({ state: "visible", timeout: 15000 });
  await activeCard.getByRole("button", { name: "סיום נסיעה" }).click();
  await page.getByText("הנסיעה והמשימה הסתיימו וסטטוס הרכב עודכן.", { exact: true })
    .waitFor({ state: "visible", timeout: 20000 });
  assert.equal(rpcRequests.length, 2, "Exactly one real trip-finish RPC must follow trip start.");
  assert.match(rpcRequests[1].url, /finish_trip/);
  assert.equal(rpcRequests[1].payload.p_trip_id, trip.id);
  const finished = await waitFor("persisted completed trip, task and available vehicle", async () => {
    const [trips, tasks, vehicles] = await Promise.all([
      admin.from("trips").select("id,status,ended_at").eq("id", trip.id).single(),
      admin.from("tasks").select("status").eq("id", taskId).single(),
      admin.from("vehicles").select("status").eq("id", vehicleId).single()
    ]);
    for (const result of [trips, tasks, vehicles]) fail("Read persisted completed lifecycle state", result.error);
    return { trip: trips.data, task: tasks.data, vehicle: vehicles.data };
  }, x => x.trip?.status === "completed" && !!x.trip?.ended_at &&
    x.task?.status === "completed" && x.vehicle?.status === "available");
  assert.ok(finished.trip.ended_at);
  assert.deepEqual(pageErrors, [], "Chromium must not report uncaught page errors.");


  // Exercise the real start/finish RPCs concurrently against the same driver
  // and vehicle. Both operations must serialize on task -> driver -> vehicle;
  // this is a local disposable-DB regression, not hosted Test/Production.
  const raceChecklist = Object.fromEntries(items.map(item => [item, true]));
  async function createRaceTask(label) {
    const result = await admin.from("tasks").insert({
      fleet_id: fleetId,
      title: "TruckSafe local concurrency " + label + " " + runId.slice(0, 8),
      assigned_driver_id: driverId,
      assigned_vehicle_id: vehicleId,
      status: "assigned",
      created_by: userId
    }).select("id").single();
    fail("Create local concurrency task " + label, result.error);
    return result.data.id;
  }
  const raceFinishTaskId = await createRaceTask("finish");
  const raceStartTaskId = await createRaceTask("start");
  const raceSeed = await ownerSession.rpc("start_trip_with_inspection", {
    p_fleet_id: fleetId,
    p_task_id: raceFinishTaskId,
    p_driver_id: driverId,
    p_vehicle_id: vehicleId,
    p_origin_address: "Local concurrency origin",
    p_destination_address: "Local concurrency destination",
    p_checklist: raceChecklist
  });
  fail("Seed active trip for concurrent finish/start test", raceSeed.error);
  assert.ok(raceSeed.data, "Concurrency seed trip must be created.");

  const [raceFinish, raceStart] = await Promise.all([
    ownerSession.rpc("finish_trip", {
      p_fleet_id: fleetId,
      p_trip_id: raceSeed.data
    }),
    ownerSession.rpc("start_trip_with_inspection", {
      p_fleet_id: fleetId,
      p_task_id: raceStartTaskId,
      p_driver_id: driverId,
      p_vehicle_id: vehicleId,
      p_origin_address: "Local concurrent origin",
      p_destination_address: "Local concurrent destination",
      p_checklist: raceChecklist
    })
  ]);
  fail("Concurrent finish_trip RPC", raceFinish.error);
  if (raceStart.error) {
    assert.notEqual(raceStart.error.code, "40P01", "Concurrent start/finish must not deadlock.");
    assert.doesNotMatch(raceStart.error.message || "", /deadlock detected|40P01/i,
      "Concurrent start/finish must not report a deadlock.");
    assert.match(raceStart.error.message || "",
      /הרכב אינו זמין לנסיעה|כבר קיימת נסיעה פעילה לרכב זה/,
      "A rejected concurrent start must be rejected only because finish had not yet released the vehicle.");
  }

  const [raceTrips, raceTasks, raceVehicle] = await Promise.all([
    admin.from("trips").select("id,status,task_id,driver_id,vehicle_id").in("task_id", [raceFinishTaskId, raceStartTaskId]),
    admin.from("tasks").select("id,status").in("id", [raceFinishTaskId, raceStartTaskId]),
    admin.from("vehicles").select("status").eq("id", vehicleId).single()
  ]);
  for (const result of [raceTrips, raceTasks, raceVehicle]) fail("Read concurrent trip lifecycle state", result.error);
  const finishedSeed = raceTrips.data.find(row => row.id === raceSeed.data);
  assert.equal(finishedSeed?.status, "completed", "The finishing trip must be completed exactly once.");
  const activeRaceTrips = raceTrips.data.filter(row => row.status === "active");
  assert.equal(activeRaceTrips.length, raceStart.error ? 0 : 1,
    "Concurrent operations must leave either no active trip or exactly the newly started trip.");
  const startTaskState = raceTasks.data.find(row => row.id === raceStartTaskId)?.status;
  assert.equal(startTaskState, raceStart.error ? "assigned" : "in_progress",
    "The second task must change state only if its trip was created.");
  assert.equal(raceVehicle.data.status, raceStart.error ? "available" : "on_trip",
    "Vehicle status must match the persisted active-trip state.");
  process.stdout.write("PASS: concurrent real finish_trip/start_trip_with_inspection RPCs serialized without deadlock; persisted trip, task and vehicle states remained consistent.\n");

  // Verify the fleet owner's real dashboard navigation at an iPhone-sized viewport.
  const mobileContext = await browser.newContext({
    viewport: { width: 320, height: 844 },
    isMobile: true,
    hasTouch: true
  });
  const mobilePage = await mobileContext.newPage();
  await mobilePage.addInitScript(() => {
    window.turnstile = {
      render(_container, options) {
        queueMicrotask(() => options.callback("trucksafe-local-e2e-turnstile-token"));
        return "trucksafe-local-e2e-widget";
      },
      reset() {},
      remove() {}
    };
  });
  mobilePage.on("pageerror", error => pageErrors.push(error.message));
  const mobileResponse = await mobilePage.goto(baseUrl + "/", { waitUntil: "domcontentloaded" });
  assert.equal(mobileResponse?.status(), 200, "Mobile dashboard must return HTTP 200.");
  await mobilePage.locator('form.auth-form input[type="email"]').fill(email);
  await mobilePage.locator('form.auth-form input[type="password"]').fill(password);
  await mobilePage.locator('form.auth-form button[type="submit"]').click();
  const mobileNav = mobilePage.locator(".drivers-header-actions");
  await mobileNav.waitFor({ state: "visible", timeout: 30000 });
  const navMetrics = await mobileNav.evaluate(element => {
    const firstSummary = element.querySelector(".fleet-nav-group > summary");
    const logout = element.querySelector(".logout-btn");
    return {
      overflowX: getComputedStyle(element).overflowX,
      flexWrap: getComputedStyle(element).flexWrap,
      clientWidth: element.clientWidth,
      scrollWidth: element.scrollWidth,
      summaryHeight: firstSummary?.getBoundingClientRect().height ?? 0,
      logoutHeight: logout?.getBoundingClientRect().height ?? 0,
      linkCount: element.querySelectorAll(".fleet-nav-groups .fleet-nav-menu a[href]").length
    };
  });
  assert.equal(navMetrics.overflowX, "auto", "Mobile navigation must scroll horizontally instead of expanding the header into many rows.");
  assert.equal(navMetrics.flexWrap, "nowrap", "Mobile navigation links must remain on one horizontal row.");
  assert.ok(navMetrics.scrollWidth > navMetrics.clientWidth, `The full navigation must be reachable by horizontal scrolling: ${JSON.stringify(navMetrics)}`);
  assert.ok(navMetrics.summaryHeight >= 44, "Navigation group controls must meet the 44px mobile touch target.");
  assert.ok(navMetrics.logoutHeight >= 44, "The logout control must meet the 44px mobile touch target.");
  assert.ok(navMetrics.linkCount >= 10, "The fleet dashboard must expose its operational navigation links.");
  const scrollPositions = await mobileNav.evaluate(element => {
    const before = element.scrollLeft;
    const direction = getComputedStyle(element).direction;
    element.scrollLeft = direction === "rtl" ? -element.scrollWidth : element.scrollWidth;
    return { before, after: element.scrollLeft, direction };
  });
  assert.notEqual(scrollPositions.after, scrollPositions.before,
    "Mobile navigation must allow scrolling to links beyond the initial viewport.");
  await mobileContext.close();
  assert.deepEqual(pageErrors, [], "Desktop and mobile Chromium sessions must not report uncaught page errors.");
  process.stdout.write("PASS: real Chromium trip lifecycle and 320px mobile fleet navigation; persisted trip lifecycle and 44px horizontally scrollable navigation verified.\n");
  await context.close();
}

let testError;
try {
  await main();
} catch (error) {
  testError = error;
} finally {
  if (browser) await browser.close().catch(() => {});
  if (server && server.exitCode === null) {
    server.kill("SIGTERM");
    await Promise.race([
      new Promise(resolve => server.once("exit", resolve)),
      new Promise(resolve => setTimeout(resolve, 3000))
    ]);
    if (server.exitCode === null) server.kill("SIGKILL");
  }
  // The workflow always destroys the entire disposable local Supabase stack.
  // No hosted project URL or credentials are accepted by this test.
}
if (testError) {
  process.stderr.write("Local persisted trip lifecycle E2E failed: " + (testError.stack || testError.message) + "\n");
  process.exitCode = 1;
}
