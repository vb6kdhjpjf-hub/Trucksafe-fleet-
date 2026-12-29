"use client";

import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { buildPreTripChecklist } from "../../lib/pre-trip-checklist.mjs";
import { isDriverEligibleForVehicleAssignment } from "../../lib/driver-eligibility.mjs";
import { getIsraelCalendarDate } from "../../lib/israel-date.mjs";
import { isFreshGpsTimestamp, isValidIsraelGpsCoordinates } from "../../lib/map-location-safety.mjs";
import { Truck, ArrowRight, Plus, ClipboardList, MapPin, CalendarClock, Play, CheckCircle2, LogOut, Pencil } from "lucide-react";

const taskTypes = [
  ["cargo_delivery", "הובלת סחורה ללקוח"], ["pickup", "איסוף סחורה"], ["multi_stop_delivery", "חלוקה למספר לקוחות"],
  ["branch_transfer", "העברה בין סניפים"], ["maintenance", "תחזוקה ותיקון"], ["inspection", "בדיקה ובטיחות"],
  ["vehicle_transfer", "העברת רכב"], ["general_transport", "נסיעה תפעולית / הובלה כללית"], ["other", "משימה אחרת"]
];
const taskTypeLabel = value => taskTypes.find(([key]) => key === value)?.[1] || "סוג משימה לא מוכר";
const emptyForm = { title: "", task_type: "general_transport", description: "", pickup_address: "", delivery_address: "", scheduled_at: "", assigned_driver_id: "", assigned_vehicle_id: "" };
const labels = { pending: "ממתינה לשיבוץ", assigned: "שובצה", in_progress: "בתהליך", completed: "הושלמה", cancelled: "בוטלה" };
const shipmentStatusLabels = { planned: "מתוכנן", assigned: "משויך", in_progress: "במסירה", delivered: "נמסר", partially_delivered: "נמסר חלקית", cancelled: "בוטל" };

export default function TasksPage() {
  const router = useRouter();
  const [session, setSession] = useState(null);
  const [fleet, setFleet] = useState(null);
  const [tasks, setTasks] = useState([]);
  const [trips, setTrips] = useState([]);
  const [routeTasks, setRouteTasks] = useState([]);
  const [routeShipments, setRouteShipments] = useState([]);
  const [routeStops, setRouteStops] = useState([]);
  const [inspections, setInspections] = useState([]);
  const [drivers, setDrivers] = useState([]);
  const [currentDriverId, setCurrentDriverId] = useState(null);
  const [vehicles, setVehicles] = useState([]);
  const [form, setForm] = useState(emptyForm);
  const [showForm, setShowForm] = useState(false);
  const [editingTaskId, setEditingTaskId] = useState(null);
  const [editingTaskRevision, setEditingTaskRevision] = useState(null);
  const [newTaskDraftId, setNewTaskDraftId] = useState(null);
  const [taskWriteRecoveryRequired, setTaskWriteRecoveryRequired] = useState(false);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [trackingTripId, setTrackingTripId] = useState(null);
  const [preTripTask, setPreTripTask] = useState(null);
  const [preTripChecks, setPreTripChecks] = useState({});
  const [preTripDefectDetails, setPreTripDefectDetails] = useState("");
  const preTripItems = ["צמיגים ולחץ אוויר תקינים","בלמים ובלם חניה תקינים","אורות, איתותים וצופר תקינים","מראות, שמשות ומגבים תקינים","אין נזילות או נזק גלוי","המטען מאובטח והמשקל מתאים","מסמכי רכב ורישיון נהיגה בתוקף"];
  const watchIdRef = useRef(null);
  const lastLocationWriteRef = useRef(0);
  const locationWriteInFlightRef = useRef(false);
  const trackingGenerationRef = useRef(0);
  const authGenerationRef = useRef(0);
  const authUserIdRef = useRef(null);
  const taskWriteRequestIdsRef = useRef(new Map());

  function taskWriteRequestScope(taskId, action, revision = "new", draftId = null) {
    const target = taskId || `create-${draftId || "missing-draft"}`;
    return `trucksafe.task-write.${fleet?.id || "no-fleet"}.${authUserIdRef.current || "no-user"}.${target}.${action}.${revision || "new"}`;
  }

  function taskWriteDraftScope() {
    return `trucksafe.task-write.${fleet?.id || "no-fleet"}.${authUserIdRef.current || "no-user"}.create-draft`;
  }

  function getTaskWriteDraftId() {
    const scope = taskWriteDraftScope();
    let draftId = null;
    try { draftId = typeof window !== "undefined" ? window.sessionStorage.getItem(scope) : null; } catch {}
    if (!draftId) {
      if (typeof crypto === "undefined" || typeof crypto.randomUUID !== "function") return null;
      draftId = crypto.randomUUID();
      try { if (typeof window !== "undefined") window.sessionStorage.setItem(scope, draftId); } catch {}
    }
    return draftId;
  }

  function clearTaskWriteDraftId() {
    try { if (typeof window !== "undefined") window.sessionStorage.removeItem(taskWriteDraftScope()); } catch {}
  }

  function getTaskWriteRequestId(scope) {
    const cached = taskWriteRequestIdsRef.current.get(scope);
    if (cached) return cached;
    let requestId = null;
    try { requestId = typeof window !== "undefined" ? window.sessionStorage.getItem(scope) : null; } catch {}
    if (!requestId) {
      if (typeof crypto === "undefined" || typeof crypto.randomUUID !== "function") {
        throw new Error("המכשיר אינו תומך ביצירת מזהה שמירה מאובטח. יש לרענן או לעדכן את הדפדפן.");
      }
      requestId = crypto.randomUUID();
      try { if (typeof window !== "undefined") window.sessionStorage.setItem(scope, requestId); } catch {}
    }
    taskWriteRequestIdsRef.current.set(scope, requestId);
    return requestId;
  }

  function clearTaskWriteRequestId(scope) {
    taskWriteRequestIdsRef.current.delete(scope);
    try { if (typeof window !== "undefined") window.sessionStorage.removeItem(scope); } catch {}
  }

  function isCurrentAuthSession(generation = authGenerationRef.current, userId = authUserIdRef.current) {
    return generation === authGenerationRef.current
      && Boolean(userId)
      && userId === authUserIdRef.current
      && userId === session?.user?.id;
  }

  useEffect(() => () => {
    trackingGenerationRef.current += 1;
    if (watchIdRef.current !== null && typeof navigator !== "undefined" && navigator.geolocation) navigator.geolocation.clearWatch(watchIdRef.current);
  }, []);

  useEffect(() => {
    if (!isSupabaseConfigured) { setMessage("החיבור למסד הנתונים אינו מוגדר."); setLoading(false); return; }
    let alive = true;
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, nextSession) => {
      const nextUserId = nextSession?.user?.id || null;
      if (nextUserId && authUserIdRef.current && nextUserId !== authUserIdRef.current) {
        authGenerationRef.current += 1;
        trackingGenerationRef.current += 1;
        if (watchIdRef.current !== null && typeof navigator !== "undefined" && navigator.geolocation) navigator.geolocation.clearWatch(watchIdRef.current);
        watchIdRef.current = null;
        setTrackingTripId(null);
        setSession(null); setFleet(null); setTasks([]); setTrips([]); setRouteTasks([]); setRouteShipments([]); setRouteStops([]); setInspections([]);
        setDrivers([]); setVehicles([]); setCurrentDriverId(null);
        setForm(emptyForm); setShowForm(false); setBusy(false); setEditingTaskId(null); setEditingTaskRevision(null); setNewTaskDraftId(null); taskWriteRequestIdsRef.current.clear();
        setPreTripTask(null); setPreTripChecks({}); setPreTripDefectDetails(""); setMessage("");
        authUserIdRef.current = nextUserId;
        if (typeof window !== "undefined") window.location.reload();
        return;
      }
      if (nextUserId) authUserIdRef.current = nextUserId;
      if (!nextSession) {
        authUserIdRef.current = null;
        authGenerationRef.current += 1;
        trackingGenerationRef.current += 1;
        if (watchIdRef.current !== null && typeof navigator !== "undefined" && navigator.geolocation) navigator.geolocation.clearWatch(watchIdRef.current);
        watchIdRef.current = null;
        setTrackingTripId(null);
        setSession(null); setFleet(null); setTasks([]); setTrips([]); setRouteTasks([]); setRouteShipments([]); setInspections([]);
        setDrivers([]); setVehicles([]); setCurrentDriverId(null);
        setForm(emptyForm); setShowForm(false); setBusy(false); setEditingTaskId(null); setEditingTaskRevision(null); setNewTaskDraftId(null); taskWriteRequestIdsRef.current.clear();
        setPreTripTask(null); setPreTripChecks({}); setPreTripDefectDetails(""); setMessage("");
        router.replace("/");
      }
    });
    const initialAuthGeneration = authGenerationRef.current;
    supabase.auth.getSession().then(async ({ data, error }) => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (error || !data.session) { router.replace("/"); return; }
      authUserIdRef.current = data.session.user.id;
      setSession(data.session);
      await loadWorkspace(data.session.user, initialAuthGeneration);
      if (alive && initialAuthGeneration === authGenerationRef.current) setLoading(false);
    }).catch(error => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      setMessage("לא הצלחנו לטעון את המשימות: " + (error?.message || "שגיאה לא ידועה"));
      setLoading(false);
    });
    return () => { alive = false; authGenerationRef.current += 1; subscription.unsubscribe(); };
  }, [router]);

  async function loadWorkspace(user, authGeneration = authGenerationRef.current) {
    const { data, error } = await resolveFleetWorkspace(supabase, user.id);
    if (authGeneration !== authGenerationRef.current) return;
    if (error) {
      if (error.code === "AUTH_REQUIRED" || error.code === "NO_FLEET") router.replace("/");
      else setMessage("לא הצלחנו לאמת את הצי: " + error.message);
      return;
    }
    const current = data.fleet;
    setFleet(current);
    const [t, d, v, tr, routeTaskResult, currentDriver] = await Promise.all([
      supabase.from("tasks").select("id,reference_code,title,task_type,description,pickup_address,delivery_address,scheduled_at,assigned_driver_id,assigned_vehicle_id,status,created_at,updated_at,revision").eq("fleet_id", current.id).order("created_at", { ascending: false }),
      supabase.from("drivers").select("id,full_name,status,license_expires_at").eq("fleet_id", current.id).order("created_at", { ascending: false }),
      supabase.from("vehicles").select("id,registration_number,make,vehicle_type,status,is_demo").eq("fleet_id", current.id).order("created_at", { ascending: false }),
      supabase.from("trips").select("id,task_id,daily_work_plan_id,driver_id,vehicle_id,status,origin_address,destination_address,started_at,ended_at").eq("fleet_id", current.id).order("created_at", { ascending: false }).limit(50),
      supabase.from("daily_work_plan_tasks").select("id,plan_id,task_id").eq("fleet_id", current.id),
      supabase.from("drivers").select("id").eq("fleet_id", current.id).eq("user_id", user.id).maybeSingle()
    ]);
    if (authGeneration !== authGenerationRef.current) return;
    if (t.error) setMessage("שגיאה בטעינת המשימות: " + t.error.message); else setTasks(t.data || []);
    if (d.error) setMessage("שגיאה בטעינת הנהגים: " + d.error.message); else setDrivers(d.data || []);
    if (v.error) setMessage("שגיאה בטעינת כלי הרכב: " + v.error.message); else setVehicles(v.data || []);
    if (tr.error) setMessage("שגיאה בטעינת הנסיעות: " + tr.error.message); else setTrips(tr.data || []);
    if (routeTaskResult.error) setMessage("שגיאה בטעינת המשימות בקווי החלוקה: " + routeTaskResult.error.message); else setRouteTasks(routeTaskResult.data || []);
    const activePlanIds = new Set((tr.data || []).filter(trip => trip.status === "active" && trip.daily_work_plan_id).map(trip => trip.daily_work_plan_id));
    const activeRouteTaskIds = [...new Set((routeTaskResult.data || []).filter(link => activePlanIds.has(link.plan_id)).map(link => link.task_id))];
    if (activeRouteTaskIds.length) {
      const { data: routeShipmentRows, error: routeShipmentError } = await supabase.from("shipments")
        .select("id,task_id,customer_name,delivery_reference,status,assigned_driver_id,assigned_vehicle_id")
        .eq("fleet_id", current.id).in("task_id", activeRouteTaskIds).limit(200);
      if (authGeneration !== authGenerationRef.current) return;
      if (routeShipmentError) setMessage("לא ניתן לטעון את פרטי המשלוחים בקו: " + routeShipmentError.message);
      else setRouteShipments(routeShipmentRows || []);
    } else setRouteShipments([]);
    if (activePlanIds.size) {
      const { data: activeRouteStopRows, error: activeRouteStopError } = await supabase.from("daily_work_stops")
        .select("id,plan_id,sequence_no,operation_kind,address,status,planned_quantity_kg,actual_quantity_kg,skipped_reason")
        .eq("fleet_id", current.id).in("plan_id", [...activePlanIds]).order("sequence_no");
      if (authGeneration !== authGenerationRef.current) return;
      if (activeRouteStopError) setMessage("לא ניתן לטעון את סדר התחנות בקו: " + activeRouteStopError.message);
      else setRouteStops(activeRouteStopRows || []);
    } else setRouteStops([]);
    setCurrentDriverId(currentDriver?.data?.id || null);
    if (currentDriver?.error) setMessage("לא הצלחנו לאמת את שיוך הנהג לחשבון. פעולות נסיעה יישארו חסומות עד לבדיקה.");
    const { data: inspectionRows, error: inspectionError } = await supabase.from("inspections").select("id,trip_id,vehicle_id,driver_id,inspection_type,checklist,defects,passed,inspected_at").eq("fleet_id", current.id).order("inspected_at", { ascending: false }).limit(30);
    if (authGeneration !== authGenerationRef.current) return;
    if (inspectionError) setMessage("שגיאה בטעינת היסטוריית בדיקות הרכב: " + inspectionError.message); else setInspections(inspectionRows || []);
  }

  const canManageTasks = ["owner", "fleet_manager", "dispatcher"].includes(fleet?.role);
  const isAssignedDriver = driverId => Boolean(currentDriverId && currentDriverId === driverId);
  const canOperateTrip = trip => canManageTasks || isAssignedDriver(trip?.driver_id);
  function vehicleAssignmentLabel(vehicle) {
    const label = `${vehicle?.registration_number || "רכב ללא מספר"} · ${vehicle?.make || vehicle?.vehicle_type || "רכב"}`;
    if (vehicle?.is_demo) return `${label} · חסום: רכב הדגמה`;
    if (vehicle?.status === "on_trip") return `${label} · חסום: בנסיעה פעילה`;
    if (vehicle?.status === "maintenance") return `${label} · חסום: בטיפול / תחזוקה`;
    if (vehicle?.status === "inactive") return `${label} · חסום: מושבת`;
    if (vehicle?.status === "available" || vehicle?.status === "assigned") return `${label} · זמין לשיבוץ`;
    return `${label} · חסום: סטטוס לא מוכר`;
  }

  function getTaskAssignmentWarnings(task) {
    const warnings = [];
    const driver = drivers.find(item => item.id === task?.assigned_driver_id);
    const vehicle = vehicles.find(item => item.id === task?.assigned_vehicle_id);
    if (task?.assigned_driver_id && !driver) warnings.push("הנהג המשויך לא נמצא ברשימת הצי");
    else if (driver && !isDriverEligibleForVehicleAssignment(driver)) warnings.push(driverAssignmentLabel(driver));
    if (task?.assigned_vehicle_id && !vehicle) warnings.push("הרכב המשויך לא נמצא ברשימת הצי");
    else if (vehicle && (vehicle.is_demo || (task?.status === "in_progress" ? vehicle.status !== "on_trip" : !["available", "assigned"].includes(vehicle.status)))) warnings.push(vehicleAssignmentLabel(vehicle));
    if (task?.status === "assigned" && (!task.assigned_driver_id || !task.assigned_vehicle_id)) warnings.push("המשימה מסומנת כשובצה אך חסר נהג או רכב");
    return warnings;
  }

  function driverAssignmentLabel(driver) {
    if (isDriverEligibleForVehicleAssignment(driver)) return `${driver.full_name} · פעיל, תוקף רשום תקין`;
    if (driver?.status !== "active") return `${driver?.full_name || "נהג ללא שם"} · לא זמין: הנהג אינו פעיל`;
    const expiry = typeof driver?.license_expires_at === "string" ? driver.license_expires_at : "";
    if (!expiry) return `${driver?.full_name || "נהג ללא שם"} · לא זמין: חסר תאריך תוקף לרישיון`;
    if (expiry < getIsraelCalendarDate()) return `${driver?.full_name || "נהג ללא שם"} · לא זמין: תוקף הרישיון הרשום פג`;
    return `${driver?.full_name || "נהג ללא שם"} · לא זמין: תאריך התוקף אינו תקין`;
  }

  async function beginEditTask(task) {
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    if (!isCurrentAuthSession(generation, requestingUserId) || !fleet || !canManageTasks) return;
    if (!["pending", "assigned"].includes(task?.status)) {
      setMessage("אפשר לערוך משימה רק לפני תחילת הנסיעה.");
      return;
    }
    setBusy(true); setMessage("");
    try {
      const [latestTask, linkedTrip] = await Promise.all([
        supabase.from("tasks").select("id,status,updated_at,revision,title,task_type,description,pickup_address,delivery_address,scheduled_at,assigned_driver_id,assigned_vehicle_id").eq("id", task.id).eq("fleet_id", fleet.id).maybeSingle(),
        supabase.from("trips").select("id,status").eq("task_id", task.id).limit(1).maybeSingle()
      ]);
      if (!isCurrentAuthSession(generation, requestingUserId)) return;
      if (latestTask.error || linkedTrip.error) {
        setMessage("לא הצלחנו לאמת את מצב המשימה והנסיעה. לא ניתן לפתוח עריכה כרגע.");
        return;
      }
      if (!latestTask.data || latestTask.data.revision == null || !["pending", "assigned"].includes(latestTask.data.status) || linkedTrip.data) {
        setMessage("לא ניתן לערוך משימה שכבר נפתחה לה נסיעה או שמצבה השתנה. רענן את הרשימה ובדוק שוב.");
        await loadWorkspace(session.user, generation);
        return;
      }
      setForm({
        title: latestTask.data.title || "",
        task_type: latestTask.data.task_type || "general_transport",
        description: latestTask.data.description || "",
        pickup_address: latestTask.data.pickup_address || "",
        delivery_address: latestTask.data.delivery_address || "",
        scheduled_at: latestTask.data.scheduled_at ? new Date(new Date(latestTask.data.scheduled_at).getTime() - new Date(latestTask.data.scheduled_at).getTimezoneOffset() * 60000).toISOString().slice(0,16) : "",
        assigned_driver_id: latestTask.data.assigned_driver_id || "",
        assigned_vehicle_id: latestTask.data.assigned_vehicle_id || ""
      });
      setEditingTaskId(task.id);
      setEditingTaskRevision(latestTask.data.revision);
      setTaskWriteRecoveryRequired(false);
      setNewTaskDraftId(null);
      setShowForm(true);
      setMessage("עריכת המשימה פתוחה. השינויים יישמרו רק לאחר לחיצה על שמירת שינויים.");
      if (typeof window !== "undefined") window.scrollTo({ top: 0, behavior: "smooth" });
    } catch (error) {
      if (isCurrentAuthSession(generation, requestingUserId)) setMessage("לא הצלחנו לפתוח עריכת משימה: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      if (isCurrentAuthSession(generation, requestingUserId)) setBusy(false);
    }
  }

  function closeTaskForm() {
    // Closing explicitly discards this draft. Its request key remains scoped to the
    // old draft ID, while a new task receives a fresh draft ID.
    clearTaskWriteDraftId();
    setTaskWriteRecoveryRequired(false);
    setShowForm(false);
    setEditingTaskId(null);
    setEditingTaskRevision(null);
    setNewTaskDraftId(null);
    setForm(emptyForm);
  }

  async function saveTask(e) {
    e.preventDefault();
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    if (!isCurrentAuthSession(generation, requestingUserId)) return;
    if (!fleet || !form.title.trim()) return;
    if (taskWriteRecoveryRequired) {
      setMessage("השמירה נעולה כדי למנוע כפילות. בדוק ברשימת המשימות אם הבקשה הקודמת נשמרה; אל תנסה לשמור שוב את אותה טיוטה.");
      return;
    }
    if (!canManageTasks) { setMessage("אין לך הרשאה לניהול משימות."); return; }
    if (form.assigned_driver_id) {
      const selectedDriver = drivers.find(driver => driver.id === form.assigned_driver_id);
      if (!isDriverEligibleForVehicleAssignment(selectedDriver)) {
        setMessage("לא ניתן לשבץ נהג שאינו פעיל או שתוקף רישיונו חסר או פג. יש לעדכן את פרטי הנהג לפני השיבוץ.");
        return;
      }
    }
    if (Boolean(form.assigned_driver_id) !== Boolean(form.assigned_vehicle_id)) {
      setMessage("כדי לשבץ משימה יש לבחור גם נהג וגם רכב, או להשאיר את שניהם ללא שיבוץ.");
      return;
    }
    if (form.assigned_vehicle_id) {
      const selectedVehicle = vehicles.find(vehicle => vehicle.id === form.assigned_vehicle_id);
      if (!selectedVehicle || selectedVehicle.is_demo || !["available", "assigned"].includes(selectedVehicle.status)) {
        setMessage(selectedVehicle ? `לא ניתן לשבץ את הרכב: ${vehicleAssignmentLabel(selectedVehicle)}.` : "הרכב שנבחר אינו נמצא ברשימת הרכבים של הצי. יש לרענן ולבחור רכב זמין.");
        return;
      }
    }
    setBusy(true); setMessage("");
    try {
      const payload = {
        fleet_id: fleet.id,
        title: form.title.trim(),
        task_type: form.task_type,
        description: form.description.trim() || null,
        pickup_address: form.pickup_address.trim() || null,
        delivery_address: form.delivery_address.trim() || null,
        scheduled_at: form.scheduled_at ? new Date(form.scheduled_at).toISOString() : null,
        assigned_driver_id: form.assigned_driver_id || null,
        assigned_vehicle_id: form.assigned_vehicle_id || null,
        status: form.assigned_driver_id && form.assigned_vehicle_id ? "assigned" : "pending",
      };
      if (!editingTaskId && !newTaskDraftId) {
        throw new Error("לא ניתן לזהות את טופס המשימה. סגור ופתח טופס חדש לפני השמירה.");
      }
      const requestScope = taskWriteRequestScope(
        editingTaskId,
        editingTaskId ? "edit" : "create",
        editingTaskRevision || "new",
        newTaskDraftId
      );
      const requestId = getTaskWriteRequestId(requestScope);
      const { data: savedTaskId, error } = await supabase.rpc("save_task", {
        p_fleet_id: fleet.id,
        p_task_id: editingTaskId || null,
        p_title: payload.title,
        p_task_type: payload.task_type,
        p_description: payload.description,
        p_pickup_address: payload.pickup_address,
        p_delivery_address: payload.delivery_address,
        p_scheduled_at: payload.scheduled_at,
        p_assigned_driver_id: payload.assigned_driver_id,
        p_assigned_vehicle_id: payload.assigned_vehicle_id,
        p_status: payload.status,
        p_expected_revision: editingTaskId ? editingTaskRevision : null,
        p_request_id: requestId
      });
      if (!isCurrentAuthSession(generation, requestingUserId)) return;
      if (error) {
        if (error.message?.includes("already been used with different data")) {
          // Preserve the draft and do not rotate the key automatically: the earlier
          // request may have committed, so a fresh key could create a duplicate.
          setTaskWriteRecoveryRequired(true);
          await loadWorkspace(session.user, generation);
          if (isCurrentAuthSession(generation, requestingUserId)) {
            setMessage(editingTaskId
              ? "מזהה השמירה כבר שויך לבקשה אחרת. רעננתי את המשימות ושמרתי את הטיוטה פתוחה לקריאה בלבד כדי למנוע דריסת נתונים. בדוק את הגרסה שנשמרה לפני שתמשיך."
              : "מזהה השמירה כבר שויך לבקשה אחרת. רעננתי את רשימת המשימות ושמרתי את הטיוטה פתוחה לקריאה בלבד כדי למנוע יצירת כפילות. בדוק אם המשימה כבר נוצרה לפני שתסגור את הטיוטה.");
          }
          return;
        }
        setMessage("לא הצלחנו לשמור את המשימה: " + error.message);
        return;
      }
      if (!savedTaskId) { setMessage("שמירת המשימה לא הושלמה. רענן ונסה שוב."); return; }
      clearTaskWriteRequestId(requestScope);
      if (!editingTaskId) clearTaskWriteDraftId();
      setTaskWriteRecoveryRequired(false);
      setForm(emptyForm); setShowForm(false); setEditingTaskId(null); setEditingTaskRevision(null); setNewTaskDraftId(null);
      await loadWorkspace(session.user, generation);
      if (isCurrentAuthSession(generation, requestingUserId)) {
        setMessage(editingTaskId ? "השינויים במשימה נשמרו בהצלחה." : "המשימה נשמרה בהצלחה.");
      }
    } catch (error) {
      if (isCurrentAuthSession(generation, requestingUserId)) setMessage("שמירת המשימה נכשלה: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      if (isCurrentAuthSession(generation, requestingUserId)) setBusy(false);
    }
  }

  async function updateStatus(task, status) {
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    if (!isCurrentAuthSession(generation, requestingUserId)) return;
    if (!fleet || !canManageTasks) { setMessage("אין לך הרשאה לעדכון סטטוס משימה."); return; }
    if (!["pending", "assigned", "cancelled"].includes(status)) { setMessage("סטטוס זה אינו ניתן לעדכון ידני."); return; }
    if (task.revision == null) { setMessage("לא ניתן לאמת את גרסת המשימה. רענן את הרשימה ונסה שוב."); return; }
    setBusy(true); setMessage("");
    try {
      const requestScope = taskWriteRequestScope(task.id, `status-${status}`, task.revision);
      const requestId = getTaskWriteRequestId(requestScope);
      const { data: savedTaskId, error } = await supabase.rpc("save_task", {
        p_fleet_id: fleet.id,
        p_task_id: task.id,
        p_title: task.title,
        p_task_type: task.task_type,
        p_description: task.description || null,
        p_pickup_address: task.pickup_address || null,
        p_delivery_address: task.delivery_address || null,
        p_scheduled_at: task.scheduled_at || null,
        p_assigned_driver_id: task.assigned_driver_id || null,
        p_assigned_vehicle_id: task.assigned_vehicle_id || null,
        p_status: status,
        p_expected_revision: task.revision,
        p_request_id: requestId
      });
      if (!isCurrentAuthSession(generation, requestingUserId)) return;
      if (error) { setMessage("לא הצלחנו לעדכן סטטוס: " + error.message); return; }
      if (!savedTaskId) { setMessage("עדכון הסטטוס לא הושלם. רענן ונסה שוב."); return; }
      clearTaskWriteRequestId(requestScope);
      await loadWorkspace(session.user, generation);
      if (isCurrentAuthSession(generation, requestingUserId)) setMessage("סטטוס המשימה עודכן.");
    } catch (error) {
      if (isCurrentAuthSession(generation, requestingUserId)) setMessage("עדכון סטטוס המשימה נכשל: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      if (isCurrentAuthSession(generation, requestingUserId)) setBusy(false);
    }
  }

  async function startTrip(task) {
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    if (!isCurrentAuthSession(generation, requestingUserId)) return;
    if (!canManageTasks && !isAssignedDriver(task?.assigned_driver_id)) { setMessage("רק מנהל מורשה או הנהג המשויך למשימה יכולים לפתוח נסיעה."); return; }
    if (!task.assigned_driver_id || !task.assigned_vehicle_id) { setMessage("כדי להתחיל נסיעה יש לשייך למשימה גם נהג וגם רכב."); return; }
    if (!["general_transport","cargo_delivery","multi_stop_delivery"].includes(task.task_type)) {
      setMessage("סוג המשימה הזה עדיין ללא תהליך השלמה מאומת. לא ניתן להתחיל נסיעה עד להשלמת תהליך התיעוד המתאים.");
      return;
    }
    if (["cargo_delivery","multi_stop_delivery"].includes(task.task_type)) {
      const { data: linkedShipments, error: shipmentError } = await supabase
        .from("shipments")
        .select("id,customer_id,assigned_driver_id,assigned_vehicle_id")
        .eq("fleet_id", fleet.id)
        .eq("task_id", task.id);
      if (!isCurrentAuthSession(generation, requestingUserId)) return;
      if (shipmentError) { setMessage("לא ניתן לאמת את המשלוחים המקושרים. נסה לרענן או פנה למנהל הצי: " + shipmentError.message); return; }
      if (!linkedShipments?.length) {
        setMessage("לפני פתיחת נסיעת הובלה יש ליצור משלוח ולקשר אותו למשימה במסך המשלוחים.");
        return;
      }
      if (linkedShipments.some(shipment => !shipment.customer_id
        || shipment.assigned_driver_id !== task.assigned_driver_id
        || shipment.assigned_vehicle_id !== task.assigned_vehicle_id)) {
        setMessage("שיבוץ הנהג והרכב או פרטי הלקוח באחד המשלוחים אינם תואמים למשימה. יש לתקן לפני היציאה.");
        return;
      }
      if (task.task_type === "multi_stop_delivery" && new Set(linkedShipments.map(shipment => shipment.customer_id)).size < 2) {
        setMessage("משימת חלוקה למספר לקוחות מחייבת משלוחים לשני לקוחות שונים לפחות.");
        return;
      }
      const shipmentIds = linkedShipments.map(shipment => shipment.id);
      const { data: linkedStops, error: stopError } = await supabase
        .from("shipment_stops")
        .select("id,shipment_id,stop_type")
        .eq("fleet_id", fleet.id)
        .in("shipment_id", shipmentIds);
      if (!isCurrentAuthSession(generation, requestingUserId)) return;
      if (stopError) { setMessage("לא ניתן לאמת את תחנות המשלוח לפני היציאה: " + stopError.message); return; }
      if (!linkedStops?.length || linkedStops.some(stop => stop.stop_type !== "delivery")
        || shipmentIds.some(id => !linkedStops.some(stop => stop.shipment_id === id))) {
        setMessage("לכל משלוח מקושר חייבת להיות לפחות תחנת מסירה תקינה לפני פתיחת הנסיעה.");
        return;
      }
    }
    setPreTripTask(task); setPreTripChecks({}); setPreTripDefectDetails(""); setMessage("");
  }

  async function confirmPreTrip() {
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    const task = preTripTask;
    if (!isCurrentAuthSession(generation, requestingUserId) || !task || !fleet || !session?.user) return;
    const result = buildPreTripChecklist(preTripItems, preTripChecks, preTripDefectDetails);
    if (!result.valid) { setMessage(result.message); return; }
    setBusy(true); setMessage("");
    try {
      const { data: startedTripId, error } = await supabase.rpc("start_trip_with_inspection", {
        p_fleet_id: fleet.id, p_task_id: task.id, p_driver_id: task.assigned_driver_id,
        p_vehicle_id: task.assigned_vehicle_id, p_origin_address: task.pickup_address,
        p_destination_address: task.delivery_address, p_checklist: result.checklist
      });
      if (!isCurrentAuthSession(generation, requestingUserId)) return;
      if (error) { setMessage("לא ניתן לפתוח נסיעה או לשמור בדיקת רכב: " + error.message); return; }
      setPreTripTask(null);
      setPreTripDefectDetails("");
      await loadWorkspace(session.user, generation);
      if (!isCurrentAuthSession(generation, requestingUserId)) return;
      if (!startedTripId) {
        setMessage(result.hasDefects
          ? "נמצאו ליקויים. הבדיקה נשמרה ונפתח אירוע בטיחות, אך הנסיעה לא נפתחה. יש לטפל בליקוי ולקבל אישור לפני יציאה."
          : "הבדיקה נשמרה, אך הנסיעה לא נפתחה. יש לבדוק את תנאי הכשירות של הנהג והרכב לפני יציאה.");
        return;
      }
      setMessage("בדיקת הרכב נשמרה והנסיעה נפתחה בהצלחה.");
    } catch (error) {
      if (isCurrentAuthSession(generation, requestingUserId)) setMessage("אירעה שגיאה בפתיחת הנסיעה: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      if (isCurrentAuthSession(generation, requestingUserId)) setBusy(false);
    }
  }

  async function endTrip(trip) {
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    if (!isCurrentAuthSession(generation, requestingUserId)) return;
    if (!canOperateTrip(trip)) { setMessage("רק מנהל מורשה או הנהג המשויך לנסיעה יכולים לסיים אותה."); return; }
    if (!fleet || !session?.user || !trip?.id) return;
    setBusy(true); setMessage("");
    try {
      const { error } = await supabase.rpc("finish_trip", {
        p_fleet_id: fleet.id,
        p_trip_id: trip.id
      });
      if (!isCurrentAuthSession(generation, requestingUserId)) return;
      if (error) { setMessage("לא הצלחנו לסיים נסיעה: " + error.message); return; }
      if (trackingTripId === trip.id) {
        trackingGenerationRef.current += 1;
        if (watchIdRef.current !== null && navigator.geolocation) navigator.geolocation.clearWatch(watchIdRef.current);
        watchIdRef.current = null;
        setTrackingTripId(null);
      }
      await loadWorkspace(session.user, generation);
      if (isCurrentAuthSession(generation, requestingUserId)) setMessage(trip.daily_work_plan_id ? "נסיעת החלוקה הסתיימה וקו החלוקה נסגר. סטטוס הרכב עודכן." : "הנסיעה והמשימה הסתיימו וסטטוס הרכב עודכן.");
    } catch (error) {
      if (isCurrentAuthSession(generation, requestingUserId)) setMessage("אירעה שגיאה בסיום הנסיעה: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      if (isCurrentAuthSession(generation, requestingUserId)) setBusy(false);
    }
  }

  function stopTracking() {
    trackingGenerationRef.current += 1;
    if (watchIdRef.current !== null && navigator.geolocation) navigator.geolocation.clearWatch(watchIdRef.current);
    watchIdRef.current = null;
    setTrackingTripId(null);
    setMessage("מעקב המיקום הופסק.");
  }

  function startTracking(trip) {
    if (!isAssignedDriver(trip?.driver_id)) { setMessage("מעקב GPS יכול להתחיל רק ממכשיר הנהג המשויך לנסיעה."); return; }
    if (!navigator.geolocation) { setMessage("המכשיר או הדפדפן אינם תומכים בשיתוף מיקום."); return; }
    trackingGenerationRef.current += 1;
    const generation = trackingGenerationRef.current;
    if (watchIdRef.current !== null) navigator.geolocation.clearWatch(watchIdRef.current);
    setMessage("מבקש הרשאת מיקום ומתחיל מעקב...");
    lastLocationWriteRef.current = 0;
    watchIdRef.current = navigator.geolocation.watchPosition(async position => {
      if (generation !== trackingGenerationRef.current) return;
      const now = Date.now();
      if (locationWriteInFlightRef.current || now - lastLocationWriteRef.current < 10000) return;
      const { latitude, longitude, speed, heading, accuracy } = position.coords;
      if (!isValidIsraelGpsCoordinates(latitude, longitude)
        || !isFreshGpsTimestamp(position.timestamp, now)
        || !Number.isFinite(accuracy) || accuracy < 0 || accuracy > 500) {
        setMessage("נקודת GPS לא נשמרה: המיקום מחוץ לאזור הפעילות, הנתון ישן או שהדיוק אינו מספיק.");
        return;
      }
      locationWriteInFlightRef.current = true;
      lastLocationWriteRef.current = now;
      try {
        const { error } = await supabase.from("trip_locations").insert({
          trip_id: trip.id, driver_id: trip.driver_id, latitude, longitude,
          speed_kmh: speed == null || !Number.isFinite(speed) || speed < 0 ? null : Math.round(speed * 3.6 * 10) / 10,
          heading_degrees: heading == null || !Number.isFinite(heading) || heading < 0 || heading > 360 ? null : heading
        });
        if (generation !== trackingGenerationRef.current) return;
        if (error) {
          lastLocationWriteRef.current = 0;
          setMessage("המעקב פעיל אך שמירת נקודת מיקום נכשלה: " + error.message);
        } else {
          setMessage("מעקב GPS פעיל — נקודת מיקום נשמרה. דיוק משוער: " + Math.round(accuracy) + " מטר.");
        }
      } catch (error) {
        if (generation !== trackingGenerationRef.current) return;
        lastLocationWriteRef.current = 0;
        setMessage("המעקב פעיל אך שמירת נקודת מיקום נכשלה: " + (error?.message || "שגיאה לא ידועה"));
      } finally {
        locationWriteInFlightRef.current = false;
      }
    }, error => {
      if (generation !== trackingGenerationRef.current) return;
      setMessage(error.code === 1 ? "לא אושרה הרשאת מיקום. יש לאשר מיקום בדפדפן כדי להתחיל מעקב." : "שגיאה בקבלת מיקום GPS. בדוק שהמיקום מופעל במכשיר.");
      if (watchIdRef.current !== null) navigator.geolocation.clearWatch(watchIdRef.current);
      watchIdRef.current = null;
      trackingGenerationRef.current += 1;
      setTrackingTripId(null);
    }, { enableHighAccuracy: true, timeout: 20000, maximumAge: 0 });
    setTrackingTripId(trip.id);
  }

  async function signOut() { await supabase.auth.signOut(); router.replace("/"); }

  if (loading) return <main className="auth-wrap"><section className="auth-card">טוען משימות...</section></main>;

  return <main className="fleet-home" dir="rtl">
    <header className="fleet-header">
      <div className="auth-brand"><span><Truck size={24}/></span><div><h1>TruckSafe</h1><small>ניהול צי חכם</small></div></div>
      <div className="drivers-header-actions"><a className="nav-link" href="/"><ArrowRight size={16}/> לוח הבקרה</a><a className="nav-link" href="/drivers">ניהול נהגים</a><a className="nav-link" href="/daily-work">קווי חלוקה</a><button className="logout-btn" onClick={signOut}><LogOut size={16}/> יציאה</button></div>
    </header>
    <section className="fleet-content">
      <div className="fleet-welcome"><div><small>תכנון ותפעול</small><h2>משימות ונסיעות</h2><p>{fleet?.name || "הצי שלך"} · {tasks.length} משימות</p></div><span className="role-pill"><ClipboardList size={14}/> ניהול משימות</span></div>
      {message && <div className="auth-message">{message}</div>}
      {preTripTask && <section className="fleet-panel"><div className="auth-message" role="note">בדיקה זו אינה מאמתת דרגת רישיון או התאמה חוקית בין הנהג, הרכב והנגרר. יש לוודא את הרישיון והמסמכים מול גורם מוסמך לפני פתיחת הנסיעה.</div><div className="fleet-panel-head"><div><h3>בדיקת רכב לפני יציאה</h3><p>{preTripTask.title} · יש לאשר כל סעיף לאחר בדיקה בפועל</p></div><span className="role-pill">בדיקת בטיחות</span></div><div className="task-list">{preTripItems.map((item, i) => <div className="task-assignees" key={item} style={{ padding: "10px 4px", alignItems: "center", justifyContent: "space-between", gap: 12 }}><span>{item}</span><select aria-label={item} value={preTripChecks[i] === true ? "ok" : preTripChecks[i] === false ? "defect" : ""} onChange={e => setPreTripChecks(old => ({ ...old, [i]: e.target.value === "ok" ? true : e.target.value === "defect" ? false : undefined }))}><option value="">בחר מצב</option><option value="ok">תקין</option><option value="defect">לא תקין</option></select></div>)}</div>{preTripItems.some((_, i) => preTripChecks[i] === false) && <label style={{ display: "grid", gap: 6, marginTop: 12 }}>פירוט הליקוי (חובה, לפחות 5 תווים)<textarea rows={3} maxLength={1000} value={preTripDefectDetails} onChange={e => setPreTripDefectDetails(e.target.value)} placeholder="תאר מה נמצא, באיזה רכיב ומה דורש טיפול" /></label>}<div className="task-actions"><button className="primary-btn" disabled={busy || !preTripItems.every((_, i) => typeof preTripChecks[i] === "boolean") || (preTripItems.some((_, i) => preTripChecks[i] === false) && preTripDefectDetails.trim().length < 5)} onClick={confirmPreTrip}>{preTripItems.some((_, i) => preTripChecks[i] === false) ? "שמירת בדיקה ודיווח תקלה" : "אישור בדיקה ופתיחת נסיעה"}</button><button className="secondary-btn" disabled={busy} onClick={() => { setPreTripTask(null); setPreTripDefectDetails(""); }}>ביטול</button></div></section>}
      <section className="fleet-panel">
        <div className="fleet-panel-head"><div><h3>נסיעות פעילות</h3><p>מעקב ועדכון נסיעות שהתחילו</p></div><span className="role-pill">{trips.filter(t=>t.status==="active").length} פעילות</span></div>
        {trips.filter(t=>t.status==="active").length === 0 ? <div className="fleet-empty">אין כרגע נסיעות פעילות.</div> :
          <div className="task-list">{trips.filter(t=>t.status==="active").map(trip => <article className="task-card" key={trip.id}>
            <div className="task-card-top"><div><b>{trip.daily_work_plan_id ? "קו חלוקה מרובה לקוחות" : tasks.find(t=>t.id===trip.task_id)?.title || "נסיעה ללא משימה"}</b><small>התחלה: {trip.started_at ? new Date(trip.started_at).toLocaleString("he-IL") : "לא צוין"}</small></div><span className="task-status task-in_progress">בנסיעה</span></div>
            <div className="task-assignees"><span>נהג: {drivers.find(d=>d.id===trip.driver_id)?.full_name || "לא ידוע"}</span><span>רכב: {vehicles.find(v=>v.id===trip.vehicle_id)?.registration_number || "לא ידוע"}</span></div>
            <div className="task-route"><span><MapPin size={14}/> {trip.origin_address || "מוצא לא צוין"}</span><span><MapPin size={14}/> {trip.destination_address || "יעד לא צוין"}</span></div>
            {trip.daily_work_plan_id && (() => { const stops = routeStops.filter(stop => stop.plan_id === trip.daily_work_plan_id).sort((a,b) => a.sequence_no - b.sequence_no); const nextStop = stops.find(stop => stop.status === "pending"); return <div className="task-route task-route-stops" aria-label="סדר התחנות בקו"><b>סדר התחנות בקו · {stops.length} תחנות</b>{nextStop ? <div className="task-route-next-stop"><span>התחנה הבאה</span><strong>{nextStop.sequence_no}. {nextStop.address || "כתובת לא צוינה"}</strong><small>{nextStop.operation_kind === "load" ? "טעינה" : "פריקה"} · יעד מתוכנן: {Number(nextStop.planned_quantity_kg || 0).toLocaleString("he-IL")} ק״ג</small></div> : <p className="task-description">{stops.length ? "כל התחנות הושלמו או דולגו." : "לא נמצאו תחנות פיזיות משויכות לקו."}</p>}{stops.map(stop => <div className="task-route-stop" key={stop.id}><span>{stop.sequence_no}. {stop.operation_kind === "load" ? "טעינה" : "פריקה"} · {stop.address || "כתובת לא צוינה"}</span><small>{stop.status === "completed" ? "הושלמה" : stop.status === "skipped" ? "דולגה" : "ממתינה"}{stop.status === "completed" && stop.actual_quantity_kg ? " · בפועל: " + Number(stop.actual_quantity_kg).toLocaleString("he-IL") + " ק״ג" : ""}{stop.status === "skipped" && stop.skipped_reason ? " · סיבה: " + stop.skipped_reason : ""}</small>{nextStop?.id === stop.id && <a className="task-route-stop-action" href={"/daily-work#daily-stop-" + stop.id}>פתיחת התחנה ואישור השקילה</a>}</div>)}</div>; })()}
            {trip.daily_work_plan_id && <div className="task-route task-route-deliveries" aria-label="משימות ומשלוחים בקו"><b>משימות ומשלוחים בקו:</b>{routeTasks.filter(link => link.plan_id === trip.daily_work_plan_id).map(link => tasks.find(task => task.id === link.task_id)).filter(Boolean).map(task => <div className="task-route-delivery" key={task.id}><span><b>{task.reference_code || task.title}</b> · {labels[task.status] || task.status}</span>{routeShipments.filter(shipment => shipment.task_id === task.id).map(shipment => <a className="nav-link" key={shipment.id} href={"/shipments#shipment-" + shipment.id}>{shipment.customer_name || "לקוח"}{shipment.delivery_reference ? " · " + shipment.delivery_reference : ""} · {shipmentStatusLabels[shipment.status] || shipment.status} · פתיחת מסירה</a>)}</div>)}</div>}
            <div className="task-actions">{isAssignedDriver(trip.driver_id) ? (trackingTripId===trip.id ? <button className="secondary-btn" disabled={busy} onClick={stopTracking}>עצירת מעקב GPS</button> : <button className="secondary-btn" disabled={busy || trackingTripId!==null} onClick={()=>startTracking(trip)}>התחלת מעקב GPS רציף</button>) : <span className="task-description">מעקב GPS זמין ממכשיר הנהג המשויך בלבד</span>}{canOperateTrip(trip) && <button className="primary-btn" disabled={busy} onClick={()=>endTrip(trip)}><CheckCircle2 size={14}/> סיום נסיעה</button>}</div>
          </article>)}</div>}
      </section>
      <section className="fleet-panel">
        <div className="fleet-panel-head"><div><h3>היסטוריית בדיקות רכב</h3><p>בדיקות לפני נסיעה שנשמרו במערכת</p></div><span className="role-pill">{inspections.length} בדיקות</span></div>
        {inspections.length === 0 ? <div className="fleet-empty">עדיין לא נשמרו בדיקות רכב.</div> : <div className="task-list">{inspections.map(item => <article className="task-card" key={item.id}>
          <div className="task-card-top"><div><b>{item.inspection_type === "pre_trip" ? "בדיקה לפני נסיעה" : item.inspection_type}</b><small>{item.inspected_at ? new Date(item.inspected_at).toLocaleString("he-IL") : "מועד לא צוין"}</small></div><span className={"task-status " + (item.passed ? "task-completed" : "task-in_progress")}>{item.passed ? "עבר" : "נמצאו ליקויים"}</span></div>
          <div className="task-assignees"><span>נהג: {drivers.find(d => d.id === item.driver_id)?.full_name || "לא ידוע"}</span><span>רכב: {vehicles.find(v => v.id === item.vehicle_id)?.registration_number || "לא ידוע"}</span></div>
          <div className="task-route">{Object.entries(item.checklist || {}).map(([label, checked]) => <span key={label}>{checked ? "✓" : "✕"} {label}</span>)}</div>
          {item.defects && <p className="task-description">ליקויים: {item.defects}</p>}
        </article>)}</div>}
      </section>
      <section className="fleet-panel">
        <div className="fleet-panel-head"><div><h3>משימות הצי</h3><p>יצירת משימות, שיוך נהגים וכלי רכב ומעקב סטטוס</p></div>{canManageTasks&&<button className="primary-btn" onClick={() => { if (showForm) closeTaskForm(); else { setEditingTaskId(null); setEditingTaskRevision(null); setNewTaskDraftId(getTaskWriteDraftId()); setTaskWriteRecoveryRequired(false); setForm(emptyForm); setShowForm(true); } setMessage(""); }}><Plus size={16}/> משימה חדשה</button>}</div>
        {showForm && canManageTasks && <form className="task-form" onSubmit={saveTask}>
          <div className="driver-form-title">{editingTaskId ? "עריכת פרטי משימה" : "פרטי המשימה"}</div>
          {taskWriteRecoveryRequired && <div className="auth-message" role="alert">הטיוטה נשמרה כדי שלא תאבד, אך השמירה חסומה כרגע למניעת כפילות. בדוק ברשימה אם המשימה כבר קיימת. אל תנסה לשמור שוב את אותה טיוטה.</div>}
          <div className="auth-message" role="note">לפני שיבוץ: המערכת בודקת פעילות ותוקף תאריך בלבד. היא אינה מאשרת התאמה חוקית בין דרגת הרישיון, סיווג הרכב והנגרר. חובה לבצע אימות מסמכים ידני מול גורם מוסמך.</div>
          <div className="task-form-grid">
            <label>כותרת המשימה *<input required value={form.title} onChange={e=>setForm({...form,title:e.target.value})} placeholder="לדוגמה: הובלת מטען ללקוח"/></label>
            <label>סוג המשימה *<select required value={form.task_type} onChange={e=>setForm({...form,task_type:e.target.value})}>{taskTypes.map(([value,label])=><option key={value} value={value}>{label}</option>)}</select></label>
            <label>כתובת איסוף<input value={form.pickup_address} onChange={e=>setForm({...form,pickup_address:e.target.value})} placeholder="כתובת או נקודת איסוף"/></label>
            <label>כתובת יעד<input value={form.delivery_address} onChange={e=>setForm({...form,delivery_address:e.target.value})} placeholder="כתובת היעד"/></label>
            <label>מועד מתוכנן<input type="datetime-local" value={form.scheduled_at} onChange={e=>setForm({...form,scheduled_at:e.target.value})}/></label>
            <label>שיוך נהג<select value={form.assigned_driver_id} onChange={e=>setForm({...form,assigned_driver_id:e.target.value})}><option value="">ללא נהג</option>{drivers.map(d=><option key={d.id} value={d.id} disabled={!isDriverEligibleForVehicleAssignment(d)}>{driverAssignmentLabel(d)}</option>)}</select></label>
            <label>שיוך רכב<select value={form.assigned_vehicle_id} onChange={e=>setForm({...form,assigned_vehicle_id:e.target.value})}><option value="">ללא רכב</option>{vehicles.map(v=><option key={v.id} value={v.id} disabled={v.is_demo || !["available","assigned"].includes(v.status)}>{vehicleAssignmentLabel(v)}</option>)}</select></label>
            <label className="task-wide">הערות / תיאור<textarea rows="3" value={form.description} onChange={e=>setForm({...form,description:e.target.value})} placeholder="פרטים נוספים לנהג או למנהל הצי"/></label>
          </div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={busy || taskWriteRecoveryRequired}>{busy ? "שומר..." : taskWriteRecoveryRequired ? "השמירה נעולה — נדרשת בדיקה" : editingTaskId ? "שמירת שינויים" : "שמירת משימה"}</button><button type="button" className="secondary-btn" disabled={busy} onClick={closeTaskForm}>ביטול</button></div>
        </form>}
        {tasks.length === 0 ? <div className="fleet-empty"><ClipboardList size={30}/><p>עדיין אין משימות בצי.</p><span>לחץ על "משימה חדשה" כדי ליצור את המשימה הראשונה.</span></div> :
          <div className="task-list">{tasks.map(task => <article className="task-card" key={task.id}>
            <div className="task-card-top"><div><b>{task.title}</b><small>{task.reference_code || "משימה"} · {taskTypeLabel(task.task_type || "general_transport")} · {new Date(task.created_at).toLocaleDateString("he-IL")}</small></div><span className={"task-status task-"+task.status}>{labels[task.status] || task.status}</span></div>
            {(task.pickup_address || task.delivery_address) && <div className="task-route"><span><MapPin size={14}/> איסוף: {task.pickup_address || "לא צוין"}</span><span><MapPin size={14}/> יעד: {task.delivery_address || "לא צוין"}</span></div>}
            <div className="task-assignees"><span>נהג: {drivers.find(d=>d.id===task.assigned_driver_id)?.full_name || "לא שובץ"}</span><span>רכב: {vehicles.find(v=>v.id===task.assigned_vehicle_id)?.registration_number || "לא שובץ"}</span>{task.scheduled_at && <span><CalendarClock size={13}/> {new Date(task.scheduled_at).toLocaleString("he-IL")}</span>}</div>
            {getTaskAssignmentWarnings(task).length > 0 && <div role="alert" className="task-description" style={{ marginTop: 8, padding: 10, borderRadius: 8, background: "#fff4e5", border: "1px solid #f2cf9b", color: "#8a4b12" }}><b>נדרשת בדיקת שיבוץ לפני פתיחת נסיעה:</b><ul style={{ margin: "6px 0 0", paddingRight: 20 }}>{getTaskAssignmentWarnings(task).map((warning, index) => <li key={index}>{warning}</li>)}</ul></div>}
            {task.description && <p className="task-description">{task.description}</p>}
            {["cargo_delivery","multi_stop_delivery"].includes(task.task_type) && !["completed","cancelled"].includes(task.status) && <p className="task-description">{task.status === "assigned" && task.assigned_driver_id && task.assigned_vehicle_id ? <>המשימה משויכת לנהג ולרכב. להשלמת פרטי המשלוח, פריטי המטען ותחנות המסירה לחצו על „השלמת פרטי משלוח”. בכל מסירה יידרשו אישור מסירה ותעודת משלוח.</> : <>לאחר שיבוץ נהג ורכב, ניתן להשלים את פרטי המשלוח במסך <a href="/shipments">המשלוחים</a>. בכל מסירה יידרשו אישור מסירה ותעודת משלוח.</>}</p>}
            {!["general_transport","cargo_delivery","multi_stop_delivery"].includes(task.task_type) && <p role="status" className="task-description">תהליך ההשלמה לסוג משימה זה עדיין אינו פעיל. המשימה נשמרת, אך פתיחת נסיעה חסומה כדי למנוע עבודה ללא תיעוד מתאים.</p>}
            <div className="task-actions">{canManageTasks && ["pending", "assigned"].includes(task.status) && <button type="button" className="secondary-btn" disabled={busy} onClick={() => beginEditTask(task)}><Pencil size={14}/> עריכת משימה</button>}{canManageTasks && ["cargo_delivery","multi_stop_delivery"].includes(task.task_type) && task.status === "assigned" && task.assigned_driver_id && task.assigned_vehicle_id && <a className="primary-btn" href={"/shipments?taskId="+encodeURIComponent(task.id)}>השלמת פרטי משלוח</a>}<label>סטטוס<select disabled={busy||!canManageTasks} value={task.status} onChange={e=>updateStatus(task,e.target.value)}>{Object.entries(labels).filter(([value])=>["pending","assigned","cancelled"].includes(value)||value===task.status).map(([value,label])=><option key={value} value={value}>{label}</option>)}</select></label>{!["completed","cancelled"].includes(task.status) && (canManageTasks || isAssignedDriver(task.assigned_driver_id)) && <button className="primary-btn" disabled={busy||!["general_transport","cargo_delivery","multi_stop_delivery"].includes(task.task_type||"general_transport")} onClick={()=>startTrip(task)}><Play size={14}/> פתיחת נסיעה</button>}</div>
          </article>)}</div>}
      </section>
      <p className="fleet-foot">TruckSafe Fleet V1 · המשימות והנסיעות נשמרות במסד הנתונים</p>
    </section>
  </main>;
}
