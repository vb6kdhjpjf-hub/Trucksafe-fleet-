import { createClient } from "@supabase/supabase-js";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/iu;

function fail(code, status) {
  return { ok: false, code, status };
}

export async function authenticateEnterpriseImportRequest(request, {
  env = process.env,
  createSupabaseClient = createClient
} = {}) {
  const authorization = request?.headers?.get?.("authorization") || "";
  const match = /^Bearer\\s+([^\\s]+)$/iu.exec(authorization);
  if (!match || match[1].length > 8192) return fail("unauthenticated", 401);

  const supabaseUrl = env.NEXT_PUBLIC_SUPABASE_URL;
  const publishableKey = env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY || env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (typeof supabaseUrl !== "string" || !supabaseUrl.trim() ||
      typeof publishableKey !== "string" || !publishableKey.trim()) {
    return fail("supabase_not_configured", 503);
  }

  const accessToken = match[1];
  let supabase;
  try {
    supabase = createSupabaseClient(supabaseUrl, publishableKey, {
      auth: {
        autoRefreshToken: false,
        persistSession: false,
        detectSessionInUrl: false
      },
      global: {
        headers: { Authorization: "Bearer " + accessToken }
      }
    });
  } catch {
    return fail("auth_service_unavailable", 503);
  }

  let data, error;
  try {
    ({ data, error } = await supabase.auth.getUser(accessToken));
  } catch {
    return fail("auth_service_unavailable", 503);
  }
  const userId = data?.user?.id;
  if (error || typeof userId !== "string" || !UUID.test(userId)) {
    return fail("unauthenticated", 401);
  }

  return { ok: true, supabase, userId };
}

export async function authorizeEnterpriseImportFleetOwner(supabase, userId, requestedFleetId) {
  if (typeof userId !== "string" || !UUID.test(userId) ||
      typeof requestedFleetId !== "string" || !UUID.test(requestedFleetId)) {
    return fail("invalid_fleet_selection", 400);
  }

  let data, error;
  try {
    ({ data, error } = await supabase
      .from("fleet_members")
      .select("fleet_id,role")
      .eq("user_id", userId)
      .eq("fleet_id", requestedFleetId)
      .maybeSingle());
  } catch {
    return fail("membership_lookup_failed", 503);
  }

  if (error) return fail("membership_lookup_failed", 503);
  if (!data) return fail("fleet_not_found", 404);
  if (data.role !== "owner" || data.fleet_id !== requestedFleetId) return fail("migration_permission_required", 403);

  return { ok: true, fleetId: data.fleet_id };
}
