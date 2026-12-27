import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

async function sha256Hex(value: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0")).join("");
}

function respond(status: number, payload: Record<string, unknown>) {
  return new Response(JSON.stringify(payload), { status, headers: { ...corsHeaders, "Cache-Control": "no-store, max-age=0" } });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return respond(405, { error: "Method not allowed." });

  const authorization = req.headers.get("Authorization") || "";
  const token = authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
  if (!token || token.length > 8192) return respond(401, { error: "נדרשת התחברות לחשבון מנהל." });

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return respond(500, { error: "שירות ההזמנות אינו מוגדר כראוי." });
  }

  const authClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: authData, error: authError } = await authClient.auth.getUser(token);
  if (authError || !authData.user) return respond(401, { error: "פג תוקף ההתחברות. יש להתחבר מחדש." });
  const actorId = authData.user.id;

  const contentType = req.headers.get("Content-Type") || "";
  if (!contentType.toLowerCase().includes("application/json")) {
    return respond(415, { error: "יש לשלוח בקשה בפורמט JSON." });
  }
  const declaredLength = Number(req.headers.get("Content-Length") || "0");
  if (Number.isFinite(declaredLength) && declaredLength > 8192) {
    return respond(413, { error: "הבקשה גדולה מדי." });
  }

  let body: { driver_id?: unknown; email?: unknown };
  try {
    const reader = req.body?.getReader();
    if (!reader) return respond(400, { error: "בקשה לא תקינה." });
    const chunks: Uint8Array[] = [];
    let byteLength = 0;
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      byteLength += value.byteLength;
      if (byteLength > 8192) {
        await reader.cancel();
        return respond(413, { error: "הבקשה גדולה מדי." });
      }
      chunks.push(value);
    }
    const bytes = new Uint8Array(byteLength);
    let offset = 0;
    for (const chunk of chunks) {
      bytes.set(chunk, offset);
      offset += chunk.byteLength;
    }
    const parsed = JSON.parse(new TextDecoder().decode(bytes));
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return respond(400, { error: "מבנה הבקשה אינו תקין." });
    }
    body = parsed as { driver_id?: unknown; email?: unknown };
  } catch {
    return respond(400, { error: "בקשה לא תקינה." });
  }

  const driverId = typeof body.driver_id === "string" ? body.driver_id : "";
  const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(driverId)) {
    return respond(400, { error: "רשומת הנהג אינה תקינה." });
  }
  if (email.length > 320 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    return respond(400, { error: "יש להזין כתובת מייל תקינה." });
  }

  const { data: driver, error: driverError } = await admin
    .from("drivers")
    .select("id, fleet_id, full_name, user_id, status")
    .eq("id", driverId)
    .maybeSingle();
  if (driverError || !driver) return respond(404, { error: "הנהג לא נמצא או שאין הרשאה לפעולה." });

  const { data: membership, error: membershipError } = await admin
    .from("fleet_members")
    .select("role")
    .eq("fleet_id", driver.fleet_id)
    .eq("user_id", actorId)
    .maybeSingle();
  if (membershipError || !membership || !["owner", "fleet_manager"].includes(membership.role)) {
    // Do not disclose whether a driver exists or is active to a non-manager.
    return respond(404, { error: "הנהג לא נמצא או שאין הרשאה לפעולה." });
  }
  if (driver.status !== "active") return respond(409, { error: "לא ניתן להזמין חשבון לנהג שאינו פעיל." });
  if (driver.user_id) return respond(409, { error: "לנהג כבר מקושר חשבון משתמש." });

  const requestId = crypto.randomUUID();
  const emailHash = await sha256Hex(email);
  const { data: quota, error: quotaError } = await admin.rpc("consume_driver_invitation_quota", {
    p_fleet_id: driver.fleet_id,
    p_actor_id: actorId,
    p_email_hash: emailHash,
  });
  if (quotaError || !quota || typeof quota.allowed !== "boolean") {
    return respond(503, { error: "לא ניתן לאמת כרגע את מגבלת ההזמנות. לא נשלחה הזמנה; נסה שוב מאוחר יותר." });
  }

  if (!quota.allowed) {
    const { error: auditError } = await admin.from("driver_invitation_audit").insert({
      request_id: requestId, fleet_id: driver.fleet_id, driver_id: driver.id, actor_id: actorId,
      email_hash: emailHash, event_type: "rate_limited", details: { reason: quota.reason || "rate_limited" },
    });
    if (auditError) console.error("driver_invitation_audit_insert_failed", auditError.code);
    return respond(429, { error: "נשלחו יותר מדי הזמנות בזמן קצר. המתן לפני ניסיון נוסף." });
  }

  const { data: auditRow, error: auditInsertError } = await admin.from("driver_invitation_audit").insert({
    request_id: requestId, fleet_id: driver.fleet_id, driver_id: driver.id, actor_id: actorId,
    email_hash: emailHash, event_type: "started", details: {},
  }).select("id").single();
  if (auditInsertError || !auditRow?.id) {
    return respond(503, { error: "לא ניתן לרשום את פעולת ההזמנה ביומן הביקורת. לא נשלחה הזמנה." });
  }
  const finalizeAudit = async (eventType: string, details: Record<string, unknown> = {}) => {
    const { error } = await admin.from("driver_invitation_audit").update({ event_type: eventType, details })
      .eq("id", auditRow.id).eq("request_id", requestId);
    if (error) console.error("driver_invitation_audit_update_failed", error.code);
  };

  const { data: invited, error: inviteError } = await admin.auth.admin.inviteUserByEmail(email, {
    data: { full_name: driver.full_name, invited_fleet_id: driver.fleet_id, invited_driver_id: driver.id, invited_role: "driver" },
  });
  if (inviteError || !invited.user) {
    const detail = inviteError?.message || "לא ניתן ליצור הזמנה.";
    const alreadyExists = /already|registered|exists/i.test(detail);
    await finalizeAudit("invite_failed", { reason: alreadyExists ? "account_exists" : "provider_error" });
    return respond(alreadyExists ? 409 : 502, {
      error: alreadyExists
        ? "כתובת המייל כבר משויכת לחשבון קיים. לא קישרנו חשבון אוטומטית כדי למנוע שיוך שגוי; יש לבדוק את החשבון הקיים."
        : "שליחת ההזמנה נכשלה. בדוק שהגדרות הדוא״ל של Supabase פעילות ונסה שוב.",
    });
  }

  const invitedUserId = invited.user.id;
  const { error: memberInsertError } = await admin.from("fleet_members").insert({
    fleet_id: driver.fleet_id,
    user_id: invitedUserId,
    role: "driver",
  });
  if (memberInsertError) {
    const { error: userCleanupError } = await admin.auth.admin.deleteUser(invitedUserId);
    if (userCleanupError) {
      await finalizeAudit("cleanup_failed", { stage: "membership_insert", cleanup_failed: true });
      return respond(500, { error: "שיוך הנהג נכשל ולא ניתן לנקות את החשבון הזמני. נדרשת בדיקת מנהל מערכת." });
    }
    await finalizeAudit("membership_failed", { stage: "membership_insert", cleanup_succeeded: true });
    return respond(409, { error: "לא ניתן להשלים שיוך הרשאות הנהג. ההזמנה בוטלה; לא נוצר שיוך חלקי." });
  }

  const { data: linkedDriver, error: linkError } = await admin
    .from("drivers")
    .update({ user_id: invitedUserId })
    .eq("id", driver.id)
    .eq("fleet_id", driver.fleet_id)
    .is("user_id", null)
    .select("id")
    .maybeSingle();

  if (linkError || !linkedDriver) {
    const { error: membershipCleanupError } = await admin.from("fleet_members")
      .delete().eq("fleet_id", driver.fleet_id).eq("user_id", invitedUserId);
    const { error: userCleanupError } = await admin.auth.admin.deleteUser(invitedUserId);
    if (membershipCleanupError || userCleanupError) {
      await finalizeAudit("cleanup_failed", { stage: "driver_link", membership_cleanup_failed: !!membershipCleanupError, user_cleanup_failed: !!userCleanupError });
      return respond(500, { error: "קישור החשבון לנהג נכשל וניקוי ההרשאות הזמניות לא הושלם. נדרשת בדיקת מנהל מערכת." });
    }
    await finalizeAudit("link_failed", { stage: "driver_link", cleanup_succeeded: true });
    return respond(409, { error: "לא ניתן לקשר את החשבון לנהג. ההזמנה בוטלה ולא נשאר שיוך חלקי." });
  }

  await finalizeAudit("success", { role: "driver", membership_linked: true });
  return respond(200, { success: true, driver_id: driver.id, role: "driver" });
});
