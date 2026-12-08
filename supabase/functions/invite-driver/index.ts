import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

function respond(status: number, payload: Record<string, unknown>) {
  return new Response(JSON.stringify(payload), { status, headers: corsHeaders });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return respond(405, { error: "Method not allowed." });

  const authorization = req.headers.get("Authorization") || "";
  const token = authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
  if (!token) return respond(401, { error: "נדרשת התחברות לחשבון מנהל." });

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

  let body: { driver_id?: unknown; email?: unknown };
  try {
    body = await req.json();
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
  if (driverError || !driver) return respond(404, { error: "הנהג לא נמצא." });
  if (driver.status !== "active") return respond(409, { error: "לא ניתן להזמין חשבון לנהג שאינו פעיל." });

  const { data: membership, error: membershipError } = await admin
    .from("fleet_members")
    .select("role")
    .eq("fleet_id", driver.fleet_id)
    .eq("user_id", actorId)
    .maybeSingle();
  if (membershipError || !membership || !["owner", "fleet_manager"].includes(membership.role)) {
    return respond(403, { error: "רק בעל הצי או מנהל צי יכולים להזמין נהג." });
  }
  if (driver.user_id) return respond(409, { error: "לנהג כבר מקושר חשבון משתמש." });

  const { data: invited, error: inviteError } = await admin.auth.admin.inviteUserByEmail(email, {
    data: { full_name: driver.full_name, invited_fleet_id: driver.fleet_id, invited_driver_id: driver.id, invited_role: "driver" },
  });
  if (inviteError || !invited.user) {
    const detail = inviteError?.message || "לא ניתן ליצור הזמנה.";
    const alreadyExists = /already|registered|exists/i.test(detail);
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
    await admin.auth.admin.deleteUser(invitedUserId);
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
    await admin.from("fleet_members").delete().eq("fleet_id", driver.fleet_id).eq("user_id", invitedUserId);
    await admin.auth.admin.deleteUser(invitedUserId);
    return respond(409, { error: "לא ניתן לקשר את החשבון לנהג. ההזמנה בוטלה ולא נשאר שיוך חלקי." });
  }

  return respond(200, { success: true, driver_id: driver.id, role: "driver" });
});
