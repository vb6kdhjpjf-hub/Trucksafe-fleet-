const ACTUAL_MAINTENANCE_COST_KINDS = new Set(["actual_service", "direct_repair"]);

function relatedMaintenanceRecord(row) {
  const related = row?.maintenance_records;
  return Array.isArray(related) ? related[0] || null : related || null;
}

export function buildMaintenanceCostReportRows(financialRows, { sinceDate } = {}) {
  const grouped = new Map();

  for (const row of financialRows || []) {
    if (row?.status !== "active" || !ACTUAL_MAINTENANCE_COST_KINDS.has(row?.cost_kind)) continue;
    if (row.currency_code !== "ILS") {
      throw new Error("דוח הוצאות התחזוקה תומך כרגע בשקלים בלבד; לא ניתן לערבב מטבעות.");
    }

    const maintenance = relatedMaintenanceRecord(row);
    if (!maintenance || maintenance.status !== "completed" || !maintenance.completed_at) {
      throw new Error("רשומת הוצאה אינה מקושרת לטיפול שהושלם; הדוח לא יציג סכום חלקי.");
    }
    if (sinceDate && maintenance.completed_at < sinceDate) continue;
    if (!row.maintenance_record_id || row.maintenance_record_id !== maintenance.id ||
        !row.vehicle_id || row.vehicle_id !== maintenance.vehicle_id) {
      throw new Error("שיוך הוצאת התחזוקה לרכב או לטיפול אינו תואם.");
    }

    const amount = Number(row.amount);
    if (!Number.isFinite(amount) || amount <= 0 || Math.abs(amount * 100 - Math.round(amount * 100)) > 1e-7) {
      throw new Error("נמצאה הוצאת תחזוקה עם סכום לא תקין; הדוח לא יציג סכום חלקי.");
    }

    const current = grouped.get(maintenance.id) || {
      id: maintenance.id,
      vehicle_id: maintenance.vehicle_id,
      maintenance_type: maintenance.maintenance_type,
      completed_at: maintenance.completed_at,
      scheduled_at: maintenance.scheduled_at,
      status: maintenance.status,
      cost: 0,
      financial_count: 0,
      currency_code: "ILS"
    };
    current.cost = Math.round((current.cost + amount) * 100) / 100;
    current.financial_count += 1;
    grouped.set(maintenance.id, current);
  }

  return [...grouped.values()].sort((a, b) =>
    String(b.completed_at).localeCompare(String(a.completed_at)) || String(a.id).localeCompare(String(b.id))
  );
}
