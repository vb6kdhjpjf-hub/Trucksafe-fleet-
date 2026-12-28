import { createClient } from "@supabase/supabase-js";
import { readJsonBodyLimited } from "../../../lib/request-body-limits.mjs";
import { resolveFleetApiAccess } from "../../../lib/fleet-api-access.mjs";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

const QUARANTINE_BUCKET = "truck-safe-quarantine";
const MIME_TYPES = new Set(["application/pdf", "image/jpeg", "image/png", "image/webp"]);
const IMAGE_TYPES = new Set(["image/jpeg", "image/png", "image/webp"]);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

const response = (body, status = 200) => Response.json(body, {
  status,
  headers: { "Cache-Control": "no-store, max-age=0", "X-Content-Type-Options": "nosniff" }
});

function userClient(token) {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) return null;
  return createClient(url, key, {
    global: { headers: { Authorization: "Bearer " + token } },
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false }
  });
}

function serviceClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) return null;
  return createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false }
  });
}

function safeName(value) {
  const name = typeof value === "string" ? value.normalize("NFKD").replace(/[^a-zA-Z0-9._-]/g, "_").slice(-100) : "";
  return name || "evidence";
}

function extensionForMime(mime) {
  return mime === "application/pdf" ? "pdf"
    : mime === "image/png" ? "png"
    : mime === "image/webp" ? "webp"
    : mime === "image/jpeg" ? "jpg" : null;
}

async function existsInFleet(db, table, id, fleetId, columns = "id") {
  const { data, error } = await db.from(table).select(columns)
    .eq("id", id).eq("fleet_id", fleetId).maybeSingle();
  return { exists: Boolean(data) && !error, data, error };
}

async function resolveUploadTarget(db, membership, user, body) {
  const fleetId = membership.fleet_id;
  const role = membership.role;
  const targetType = body.targetType;
  const targetId = body.targetId;
  const mime = body.mimeType;
  const size = Number(body.fileSize);
  if (!UUID_RE.test(targetId || "") || !UUID_RE.test(body.requestId || "")) {
    return { error: "מזהה הבקשה או הרשומה אינו תקין.", status: 400 };
  }
  if (!MIME_TYPES.has(mime) || !Number.isSafeInteger(size) || size < 1 || size > 10485760) {
    return { error: "סוג הקובץ או גודלו אינם נתמכים.", status: 400 };
  }

  if (targetType === "vehicle_registration" || targetType === "special_equipment") {
    if (!["owner", "fleet_manager"].includes(role)) return { error: "אין הרשאה להעלות מסמך רכב.", status: 403 };
    if (mime !== "application/pdf" && !IMAGE_TYPES.has(mime)) return { error: "סוג הקובץ אינו נתמך.", status: 400 };
    if (size > 8 * 1024 * 1024) return { error: "גודל הקובץ המרבי הוא 8MB.", status: 413 };
    const result = await existsInFleet(db, "vehicles", targetId, fleetId, "id,is_demo");
    if (result.error || !result.data || result.data.is_demo) return { error: "הרכב אינו קיים בצי הפעיל או שאינו מורשה למסמכים.", status: 404 };
    const path = fleetId + "/" + targetId + "/" + body.requestId + "-" + safeName(body.fileName);
    return { bucket: "vehicle-registrations", path, size, mime };
  }

  if (targetType === "compliance_document") {
    if (!["owner", "fleet_manager", "safety_manager"].includes(role)) return { error: "אין הרשאה להעלות מסמך ציות.", status: 403 };
    const entityType = body.entityType;
    const table = entityType === "vehicle" || entityType === "equipment" ? "vehicles"
      : entityType === "driver" ? "drivers"
      : entityType === "trailer" ? "trailers"
      : entityType === "maintenance" ? "maintenance_records" : null;
    if (!table) return { error: "סוג הישות אינו נתמך.", status: 400 };
    const result = await existsInFleet(db, table, targetId, fleetId);
    if (result.error || !result.exists) return { error: "הרשומה אינה קיימת בצי הפעיל.", status: 404 };
    if (size > 10 * 1024 * 1024) return { error: "גודל הקובץ המרבי הוא 10MB.", status: 413 };
    const documentId = body.requestId;
    const path = [fleetId, entityType, targetId, documentId, safeName(body.fileName)].join("/");
    return { bucket: "fleet-compliance-documents", path, size, mime, documentId };
  }

  if (targetType === "incident_photo") {
    if (!["owner", "fleet_manager", "dispatcher", "safety_manager", "driver"].includes(role)) {
      return { error: "אין הרשאה להעלות תמונת אירוע.", status: 403 };
    }
    if (!IMAGE_TYPES.has(mime)) return { error: "תמונת אירוע חייבת להיות JPG, PNG או WEBP.", status: 400 };
    if (size > 5 * 1024 * 1024) return { error: "גודל תמונת אירוע מוגבל ל־5MB.", status: 413 };
    if (role === "driver") {
      const { data: driver, error } = await db.from("drivers").select("id")
        .eq("fleet_id", fleetId).eq("user_id", user.id).eq("status", "active").maybeSingle();
      if (error || !driver) return { error: "נדרש נהג פעיל בצי כדי להעלות תמונת אירוע.", status: 403 };
    }
    const { data: existing, error } = await db.from("incidents").select("id,created_by,photo_path")
      .eq("fleet_id", fleetId).eq("id", targetId).maybeSingle();
    if (error) return { error: "לא ניתן לאמת את ניסיון הדיווח.", status: 503 };
    // Incident creation uploads the photo before inserting the incident row; if a row already exists, enforce ownership and path binding.
    const path = fleetId + "/incidents/" + targetId + "." + extensionForMime(mime);
    if (existing && (existing.created_by !== user.id || existing.photo_path !== path)) {
      return { error: "מזהה הדיווח כבר משויך לרשומה אחרת.", status: 409 };
    }
    return { bucket: "incident-photos", path, size, mime };
  }

  if (targetType === "delivery_proof") {
    if (!["owner", "fleet_manager", "dispatcher", "driver"].includes(role)) {
      return { error: "אין הרשאה להעלות אישור מסירה.", status: 403 };
    }
    if (!IMAGE_TYPES.has(mime)) return { error: "אישור מסירה חייב להיות JPG, PNG או WEBP.", status: 400 };
    if (size > 10 * 1024 * 1024) return { error: "גודל תמונת אישור מסירה מוגבל ל־10MB.", status: 413 };
    const stopId = body.stopId;
    if (!UUID_RE.test(stopId || "")) return { error: "תחנת המסירה אינה תקינה.", status: 400 };
    const { data: shipment, error: shipmentError } = await db.from("shipments")
      .select("id,assigned_driver_id").eq("fleet_id", fleetId).eq("id", targetId).maybeSingle();
    if (shipmentError || !shipment) return { error: "המשלוח אינו קיים בצי הפעיל.", status: 404 };
    const { data: stop, error: stopError } = await db.from("shipment_stops").select("id")
      .eq("fleet_id", fleetId).eq("shipment_id", targetId).eq("id", stopId).maybeSingle();
    if (stopError || !stop) return { error: "תחנת המסירה אינה שייכת למשלוח.", status: 404 };
    if (role === "driver") {
      const { data: driver, error } = await db.from("drivers").select("id")
        .eq("fleet_id", fleetId).eq("user_id", user.id).eq("status", "active").maybeSingle();
      if (error || !driver || shipment.assigned_driver_id !== driver.id) {
        return { error: "רק הנהג הפעיל המשויך למשלוח יכול להעלות אישור מסירה.", status: 403 };
      }
    }
    const path = fleetId + "/" + targetId + "/" + stopId + "/" + body.requestId + "." + extensionForMime(mime);
    return { bucket: "delivery-proof-private", path, size, mime };
  }

  return { error: "סוג העלאה אינו נתמך.", status: 400 };
}

async function findQuarantineObject(admin, quarantinePath) {
  const parts = quarantinePath.split("/");
  const fileName = parts.pop();
  const { data, error } = await admin.storage.from(QUARANTINE_BUCKET)
    .list(parts.join("/"), { search: fileName, limit: 10 });
  if (error) return { error };
  return { object: (data || []).find(item => item.name === fileName) || null };
}

function quarantineMetadataMatches(object, expectedSize, expectedMime) {
  return Boolean(object) &&
    Number(object.metadata?.size) === Number(expectedSize) &&
    (object.metadata?.mimetype || object.metadata?.mimeType) === expectedMime;
}

async function loadJob(admin, jobId) {
  const { data, error } = await admin.rpc("get_file_scan_job", { p_job_id: jobId });
  if (error || !data || typeof data !== "object") return null;
  return data;
}

async function authenticate(request) {
  const authorization = request.headers.get("authorization") || "";
  const token = authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
  if (!token || token.length > 8192) return { error: response({ error: "נדרשת התחברות מחדש." }, 401) };
  const db = userClient(token);
  if (!db) return { error: response({ error: "חיבור מסד הנתונים אינו מוגדר." }, 503) };
  const gate = await resolveFleetApiAccess(db, token);
  if (gate.status !== 200) return { error: response({ error: gate.reason }, gate.status) };
  const admin = serviceClient();
  if (!admin) return { error: response({ error: "שירות מסמכים מאובטח אינו מוגדר בשרת." }, 503) };
  return { db, admin, user: gate.data.user, membership: gate.data.membership };
}

export async function GET() {
  return response({ error: "method_not_allowed" }, 405);
}

export async function POST(request) {
  try {
    if (!request.headers.get("content-type")?.includes("application/json")) {
      return response({ error: "יש לשלוח בקשה בפורמט JSON." }, 415);
    }
    const parsed = await readJsonBodyLimited(request, 12000);
    if (!parsed.ok) return response({ error: "גוף הבקשה אינו תקין או גדול מדי." }, parsed.status);
    const body = parsed.value;
    if (!body || typeof body !== "object" || Array.isArray(body)) return response({ error: "בקשה לא תקינה." }, 400);
    const auth = await authenticate(request);
    if (auth.error) return auth.error;
    const { db, admin, user, membership } = auth;

    if (body.action === "create") {
      const target = await resolveUploadTarget(db, membership, user, body);
      if (target.error) return response({ error: target.error }, target.status);
      const { data, error } = await admin.rpc("create_file_scan_job", {
        p_fleet_id: membership.fleet_id,
        p_created_by: user.id,
        p_request_id: body.requestId,
        p_target_bucket: target.bucket,
        p_target_path: target.path,
        p_expected_size: target.size,
        p_expected_mime: target.mime
      });
      const job = Array.isArray(data) ? data[0] : data;
      if (error || !job?.job_id || !job?.quarantine_path) {
        const status = error?.code === "54000" ? 429 : error?.code === "23505" ? 409 : 503;
        const message = error?.code === "54000"
          ? "יש יותר מדי קבצים שממתינים לסריקה. נסה שוב לאחר שהסריקות הקיימות יסתיימו."
          : error?.code === "23505"
            ? "מפתח ניסיון זה כבר שימש לקובץ אחר."
            : "לא ניתן ליצור בקשת סריקה.";
        return response({ error: message }, status);
      }
      if (job.state !== "pending_upload") {
        return response({ jobId: job.job_id, targetPath: target.path, documentId: target.documentId || null, state: job.state });
      }
      const existingObject = await findQuarantineObject(admin, job.quarantine_path);
      if (existingObject.error) return response({ error: "לא ניתן לאמת את הקובץ באזור ההסגר." }, 503);
      if (existingObject.object) {
        if (!quarantineMetadataMatches(existingObject.object, target.size, target.mime)) {
          await admin.storage.from(QUARANTINE_BUCKET).remove([job.quarantine_path]);
          await admin.rpc("expire_pending_file_scan_job", { p_job_id: job.job_id, p_created_by: user.id });
          return response({ error: "הקובץ הקיים אינו תואם לבקשת ההעלאה." }, 409);
        }
        const { data: state, error: markError } = await admin.rpc("mark_file_scan_uploaded", {
          p_job_id: job.job_id, p_created_by: user.id
        });
        if (markError) return response({ error: "לא ניתן להעביר את הקובץ לסריקה." }, 503);
        return response({ jobId: job.job_id, targetPath: target.path, documentId: target.documentId || null, state });
      }
      const { data: signed, error: signError } = await admin.storage.from(QUARANTINE_BUCKET)
        .createSignedUploadUrl(job.quarantine_path, { upsert: false });
      if (signError || !signed?.token) {
        await admin.rpc("expire_pending_file_scan_job", { p_job_id: job.job_id, p_created_by: user.id });
        return response({ error: "לא ניתן ליצור קישור העלאה מאובטח." }, 503);
      }
      return response({
        jobId: job.job_id,
        targetPath: target.path,
        quarantinePath: job.quarantine_path,
        uploadToken: signed.token,
        state: job.state
      }, 201);
    }

    if (body.action === "complete" || body.action === "status") {
      if (!UUID_RE.test(body.jobId || "")) return response({ error: "מזהה משימת הסריקה אינו תקין." }, 400);
      const job = await loadJob(admin, body.jobId);
      if (!job || job.fleet_id !== membership.fleet_id || job.created_by !== user.id) {
        return response({ error: "משימת הסריקה אינה קיימת או שאין הרשאה לצפות בה." }, 404);
      }
      if (body.action === "status") {
        return response({
          jobId: job.id,
          state: job.state,
          targetPath: job.state === "clean" ? job.target_path : null,
          errorCode: job.state === "infected" || job.state === "expired" ? job.error_code : null
        });
      }
      if (job.state !== "pending_upload") return response({ jobId: job.id, state: job.state });
      const inspected = await findQuarantineObject(admin, job.quarantine_path);
      const object = inspected.object;
      if (inspected.error) return response({ error: "לא ניתן לאמת את הקובץ באזור ההסגר." }, 503);
      if (!object) return response({ error: "הקובץ עדיין לא התקבל במלואו באזור ההסגר." }, 409);
      if (!quarantineMetadataMatches(object, job.expected_size, job.expected_mime)) {
        await admin.storage.from(QUARANTINE_BUCKET).remove([job.quarantine_path]);
        await admin.rpc("expire_pending_file_scan_job", { p_job_id: job.id, p_created_by: user.id });
        return response({ error: "גודל או סוג הקובץ שהתקבל אינם תואמים לבקשה." }, 400);
      }
      const { data: state, error: markError } = await admin.rpc("mark_file_scan_uploaded", {
        p_job_id: job.id, p_created_by: user.id
      });
      if (markError) return response({ error: "לא ניתן להעביר את הקובץ לסריקה." }, 503);
      return response({ jobId: job.id, state });
    }

    if (body.action === "signed_read") {
      const bucket = body.targetBucket;
      const path = body.targetPath;
      if (!["vehicle-registrations", "fleet-compliance-documents", "incident-photos", "delivery-proof-private"].includes(bucket) ||
          typeof path !== "string" || path.length > 1024 || !path.startsWith(membership.fleet_id + "/")) {
        return response({ error: "נתיב המסמך אינו תקין." }, 400);
      }
      const { data: scanJob, error: scanError } = await admin.rpc("get_clean_file_scan_job_by_path", {
        p_fleet_id: membership.fleet_id, p_target_bucket: bucket, p_target_path: path
      });
      if (scanError || !scanJob) return response({ error: "המסמך עדיין לא עבר סריקת אבטחה נקייה." }, 423);
      const { data: signed, error: signedError } = await db.storage.from(bucket).createSignedUrl(path, 60);
      if (signedError || !signed?.signedUrl) return response({ error: "אין הרשאה לצפות במסמך או שהמסמך אינו זמין." }, 403);
      return response({ signedUrl: signed.signedUrl, expiresIn: 60 });
    }

    return response({ error: "פעולה לא נתמכת." }, 400);
  } catch {
    return response({ error: "בקשת אבטחת המסמכים נכשלה." }, 500);
  }
}
