const API_PATH = "/api/file-scan-upload";

async function apiCall(supabase, body) {
  const { data: { session }, error } = await supabase.auth.getSession();
  if (error || !session?.access_token) throw new Error("נדרשת התחברות מחדש.");
  const result = await fetch(API_PATH, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: "Bearer " + session.access_token
    },
    cache: "no-store",
    body: JSON.stringify(body)
  });
  const payload = await result.json().catch(() => null);
  if (!result.ok) throw new Error(payload?.error || "פעולת אבטחת המסמכים נכשלה.");
  return payload;
}

export async function uploadFileToQuarantine(supabase, file, target) {
  if (!supabase || !file || !target?.targetType || !target?.targetId) {
    throw new Error("פרטי העלאת הקובץ אינם מלאים.");
  }
  const requestId = target.requestId || globalThis.crypto.randomUUID();
  const created = await apiCall(supabase, {
    action: "create",
    requestId,
    targetType: target.targetType,
    targetId: target.targetId,
    entityType: target.entityType || null,
    stopId: target.stopId || null,
    fileName: file.name,
    mimeType: file.type,
    fileSize: file.size
  });
  if (created.state === "pending_upload" && created.uploadToken && created.quarantinePath) {
    const { error } = await supabase.storage.from("truck-safe-quarantine")
      .uploadToSignedUrl(created.quarantinePath, created.uploadToken, file, {
        contentType: file.type,
        upsert: false
      });
    if (error) {
      const duplicate = Number(error.statusCode) === 409 ||
        error.error === "Duplicate" || /already exists|duplicate/i.test(error.message || "");
      if (!duplicate) throw error;
    }
    const completed = await apiCall(supabase, { action: "complete", jobId: created.jobId });
    return { jobId: created.jobId, targetPath: created.targetPath, documentId: created.documentId || null, state: completed.state };
  }
  return { jobId: created.jobId, targetPath: created.targetPath, documentId: created.documentId || null, state: created.state };
}

export async function getFileScanStatus(supabase, jobId) {
  return apiCall(supabase, { action: "status", jobId });
}

export async function createCleanFileSignedUrl(supabase, targetBucket, targetPath) {
  const result = await apiCall(supabase, { action: "signed_read", targetBucket, targetPath });
  return result.signedUrl;
}

export async function waitForFileScan(supabase, jobId, options = {}) {
  const timeoutMs = Math.max(5000, Math.min(Number(options.timeoutMs) || 120000, 180000));
  const pollIntervalMs = Math.max(500, Math.min(Number(options.pollIntervalMs) || 1500, 5000));
  const startedAt = Date.now();
  while (Date.now() - startedAt < timeoutMs) {
    const status = await getFileScanStatus(supabase, jobId);
    if (status.state === "clean") return status;
    if (status.state === "infected") throw new Error("הקובץ נדחה בבדיקת האבטחה. יש לבחור קובץ אחר.");
    if (status.state === "expired") throw new Error("לא ניתן להשלים את סריקת הקובץ. יש להעלות אותו מחדש.");
    await new Promise(resolve => setTimeout(resolve, pollIntervalMs));
  }
  throw new Error("הקובץ הועלה וממתין לסריקת אבטחה. רענן ובדוק את מצב המסמך לפני ניסיון נוסף.");
}


export async function getOrCreateFileUploadRequestId(storageKey, file) {
  if (typeof storageKey !== "string" || !storageKey || !file) {
    throw new Error("פרטי ניסיון ההעלאה אינם מלאים.");
  }
  if (!globalThis.crypto?.subtle || typeof file.arrayBuffer !== "function") {
    throw new Error("לא ניתן לאמת את תוכן הקובץ בצורה מאובטחת בדפדפן.");
  }
  const bytes = await file.arrayBuffer();
  const digest = await globalThis.crypto.subtle.digest("SHA-256", bytes);
  const contentHash = Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0")).join("");
  const fingerprint = JSON.stringify([
    String(file.name || ""),
    Number(file.size || 0),
    Number(file.lastModified || 0),
    String(file.type || ""),
    contentHash
  ]);
  try {
    if (typeof window !== "undefined") {
      const stored = JSON.parse(window.sessionStorage.getItem(storageKey) || "null");
      if (stored?.fingerprint === fingerprint &&
          typeof stored.id === "string" &&
          /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(stored.id)) {
        return stored.id;
      }
    }
  } catch {}
  const id = globalThis.crypto?.randomUUID?.();
  if (!id) throw new Error("לא ניתן ליצור מזהה ניסיון מאובטח בדפדפן.");
  try {
    if (typeof window !== "undefined") {
      window.sessionStorage.setItem(storageKey, JSON.stringify({ id, fingerprint, createdAt: Date.now() }));
    }
  } catch {}
  return id;
}

export function clearFileUploadRequestId(storageKey) {
  try {
    if (typeof window !== "undefined" && typeof storageKey === "string" && storageKey) {
      window.sessionStorage.removeItem(storageKey);
    }
  } catch {}
}
