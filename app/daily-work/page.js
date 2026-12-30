"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { getIsraelCalendarDate } from "../../lib/israel-date.mjs";
import { isDriverEligibleForVehicleAssignment } from "../../lib/driver-eligibility.mjs";
import { buildPreTripChecklist } from "../../lib/pre-trip-checklist.mjs";
import { createRequestStorageKey, fingerprintCreateRequest, getOrCreateCreateRequestAttempt, clearCreateRequestAttempt } from "../../lib/create-request-idempotency.mjs";
import { ArrowRight, ClipboardList, Plus, Scale, Truck, UserRound, MapPin, CheckCircle2, Play, RefreshCw } from "lucide-react";

const blankStop = () => ({ operation_kind: "unload", address: "", planned_quantity_kg: "" });
const blankForm = () => ({
  work_date: getIsraelCalendarDate(),
  driver_id: "",
  vehicle_id: "",
  tare_weight_kg: "",
  registered_gross_limit_kg: "",
  registered_axle_limit_kg: "",
  initial_gross_weight_kg: "",
  initial_heaviest_axle_kg: "",
  measurement_source: "weighbridge_ticket",
  measurement_reference: "",
  stops: [blankStop()]
});
const sourceLabels = { weighbridge_ticket: "תעודת שקילה", certified_onboard_scale: "משקל מובנה מאושר" };
const normalizeAddress = value => String(value || "").trim().replace(/\s+/g, " ").toLocaleLowerCase("he-IL");
const israelDate = value => {
  const parts = new Intl.DateTimeFormat("en-GB", { timeZone: "Asia/Jerusalem", year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(new Date(value));
  const values = Object.fromEntries(parts.map(part => [part.type, part.value]));
  return values.year + "-" + values.month + "-" + values.day;
};
const preTripItems = ["צמיגים ולחץ אוויר תקינים","בלמים ובלם חניה תקינים","אורות, איתותים וצופר תקינים","מראות, שמשות ומגבים תקינים","אין נזילות או נזק גלוי","המטען מאובטח והמשקל מתאים","מסמכי רכב ורישיון נהיגה בתוקף"];
function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}

async function loadAllRows(buildQuery,{pageSize=500,maxRows=10000,message="טעינת הרשומות נכשלה."}={}){
 const rows=[];
 try{
  for(let offset=0;offset<maxRows;offset+=pageSize){
   const {data,error}=await withTimeout(buildQuery().range(offset,Math.min(offset+pageSize,maxRows)-1),15000,message+" הבקשה ארכה יותר מדי.");
   if(error)return {data:null,error};
   const page=data||[];rows.push(...page);
   if(page.length<pageSize)return {data:rows,error:null};
  }
  const {data,error}=await withTimeout(buildQuery().range(maxRows,maxRows),15000,message+" בדיקת שלמות הנתונים ארכה יותר מדי.");
  if(error)return {data:null,error};
  if((data||[]).length)return {data:null,error:{message:message+" מספר הרשומות חרג ממגבלת הטעינה הבטוחה; לא הוצגה רשימה חלקית."}};
  return {data:rows,error:null};
 }catch(error){return {data:null,error:{message:error?.message||message}};}
}

export default function DailyWorkPage() {
  const router = useRouter();
  const [session, setSession] = useState(null);
  const [fleet, setFleet] = useState(null);
  const [drivers, setDrivers] = useState([]);
  const [vehicles, setVehicles] = useState([]);
  const [plans, setPlans] = useState([]);
  const [stopsByPlan, setStopsByPlan] = useState({});
  const [tripsByPlan, setTripsByPlan] = useState({});
  const [preTripPlan, setPreTripPlan] = useState(null);
  const [preTripChecks, setPreTripChecks] = useState({});
  const [preTripDefectDetails, setPreTripDefectDetails] = useState("");
  const [shipments, setShipments] = useState([]);
  const [shipmentStops, setShipmentStops] = useState([]);
  const [runStopAssignments, setRunStopAssignments] = useState([]);
  const [tasks, setTasks] = useState([]);
  const [routeTasks, setRouteTasks] = useState([]);
  const [selectedTaskByPlan, setSelectedTaskByPlan] = useState({});
  const [selectedShipmentStopIdsByDailyStop, setSelectedShipmentStopIdsByDailyStop] = useState({});
  const [form, setForm] = useState(blankForm);
  const [measurements, setMeasurements] = useState({});
  const [showForm, setShowForm] = useState(false);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [messageKind, setMessageKind] = useState("info");
  const authGenerationRef = useRef(0);
  const loadRequestGenerationRef = useRef(0);
  const authUserIdRef = useRef(null);
  const createPlanInFlightRef = useRef(false);
  const createPlanAttemptRef = useRef(null);

  const canManage = ["owner", "fleet_manager", "dispatcher"].includes(fleet?.role);
  const canRead = Boolean(fleet?.id);
  const selectedVehicle = vehicles.find(vehicle => vehicle.id === form.vehicle_id);
  const driverNames = useMemo(() => new Map(drivers.map(d => [d.id, d.full_name])), [drivers]);
  const vehicleNames = useMemo(() => new Map(vehicles.map(v => [v.id, v.registration_number])), [vehicles]);
  const shipmentsById = useMemo(() => new Map(shipments.map(shipment => [shipment.id, shipment])), [shipments]);

  const notify = (text, kind = "info") => { setMessage(text); setMessageKind(kind); };

  const loadData = useCallback(async (user, authGeneration = authGenerationRef.current) => {
    const requestGeneration=++loadRequestGenerationRef.current;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadRequestGenerationRef.current;
    const { data, error } = await withTimeout(resolveFleetWorkspace(supabase, user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
    if (!isCurrent()) return false;
    if (error) {
      if (error.code === "AUTH_REQUIRED" || error.code === "NO_FLEET") router.replace("/");
      else notify("לא הצלחנו לאמת את סביבת העבודה: " + error.message, "error");
      return false;
    }
    const current = data.fleet;
    setFleet(current);
    const [d, v, p, shipmentResult, shipmentStopResult, assignmentResult, taskResult, routeTaskResult] = await withTimeout(Promise.all([
      loadAllRows(()=>supabase.from("drivers").select("id,user_id,full_name,status,license_expires_at").eq("fleet_id", current.id).order("full_name").order("id"),{message:"טעינת הנהגים נכשלה."}),
      loadAllRows(()=>supabase.from("vehicles").select("id,registration_number,vehicle_type,status,empty_weight_kg,gross_weight_kg,weight_per_axle_kg,registration_verification_status").eq("fleet_id", current.id).order("registration_number").order("id"),{message:"טעינת כלי הרכב נכשלה."}),
      loadAllRows(()=>supabase.from("daily_work_plans").select("id,fleet_id,work_date,driver_id,vehicle_id,status,tare_weight_kg,registered_gross_limit_kg,registered_axle_limit_kg,current_gross_weight_kg,current_heaviest_axle_kg,load_revision,measurement_at,measurement_source,measurement_reference,created_at").eq("fleet_id", current.id).order("work_date", { ascending: false }).order("id"),{message:"טעינת תוכניות קווי החלוקה נכשלה."}),
      loadAllRows(()=>supabase.from("shipments").select("id,fleet_id,task_id,customer_id,customer_name,delivery_reference,scheduled_at,status,assigned_driver_id,assigned_vehicle_id").eq("fleet_id", current.id).order("created_at",{ascending:false}).order("id"),{message:"טעינת המשלוחים נכשלה."}),
      loadAllRows(()=>supabase.from("shipment_stops").select("id,fleet_id,shipment_id,sequence_no,stop_type,address,status").eq("fleet_id", current.id).order("sequence_no").order("id"),{message:"טעינת תחנות המשלוח נכשלה."}),
      loadAllRows(()=>supabase.from("daily_work_stop_shipment_stops").select("id,fleet_id,daily_work_stop_id,shipment_id,shipment_stop_id").eq("fleet_id", current.id).order("id"),{message:"טעינת שיוכי תחנות המשלוח נכשלה."}),
      loadAllRows(()=>supabase.from("tasks").select("id,reference_code,title,task_type,status,assigned_driver_id,assigned_vehicle_id").eq("fleet_id", current.id).order("created_at", { ascending: false }).order("id"),{message:"טעינת המשימות נכשלה."}),
      loadAllRows(()=>supabase.from("daily_work_plan_tasks").select("id,fleet_id,plan_id,task_id,created_at").eq("fleet_id", current.id).order("created_at",{ascending:false}).order("id"),{message:"טעינת שיוכי המשימות לקווים נכשלה."})
    ]),60000,"טעינת נתוני קווי החלוקה ארכה יותר מדי.");
    if (!isCurrent()) return;
    if (d.error) notify("שגיאה בטעינת הנהגים: " + d.error.message, "error"); else setDrivers(d.data || []);
    if (v.error) notify("שגיאה בטעינת כלי הרכב: " + v.error.message, "error"); else setVehicles(v.data || []);
    if (shipmentResult.error) notify("שגיאה בטעינת המשלוחים המשויכים לנסיעות: " + shipmentResult.error.message, "error");
    else setShipments(shipmentResult.data || []);
    if (shipmentStopResult.error) notify("שגיאה בטעינת תחנות משלוח: " + shipmentStopResult.error.message, "error");
    else setShipmentStops(shipmentStopResult.data || []);
    if (assignmentResult.error) notify("שגיאה בטעינת שיוכי המשלוחים לנסיעות: " + assignmentResult.error.message, "error");
    else setRunStopAssignments(assignmentResult.data || []);
    if (taskResult.error) notify("שגיאה בטעינת משימות: " + taskResult.error.message, "error");
    else setTasks(taskResult.data || []);
    if (routeTaskResult.error) notify("שגיאה בטעינת המשימות בקווי החלוקה: " + routeTaskResult.error.message, "error");
    else setRouteTasks(routeTaskResult.data || []);
    if (p.error) { notify("שגיאה בטעינת תוכניות העבודה: " + p.error.message, "error"); setPlans([]); setStopsByPlan({}); setTripsByPlan({}); return false; }
    const rows = p.data || [];
    setPlans(rows);
    if (!rows.length) { setStopsByPlan({}); setTripsByPlan({}); return true; }
    const [stopResult, tripResult] = await withTimeout(Promise.all([
      loadAllRows(()=>supabase.from("daily_work_stops")
        .select("id,fleet_id,plan_id,sequence_no,operation_kind,address,planned_quantity_kg,status,actual_quantity_kg,completed_at,skipped_reason,skipped_at,skipped_by")
        .eq("fleet_id", current.id).in("plan_id", rows.map(row => row.id)).order("sequence_no").order("id"),{message:"טעינת תחנות קווי החלוקה נכשלה."}),
      loadAllRows(()=>supabase.from("trips")
        .select("id,fleet_id,daily_work_plan_id,driver_id,vehicle_id,status,origin_address,destination_address,started_at,ended_at")
        .eq("fleet_id", current.id).in("daily_work_plan_id", rows.map(row => row.id)).order("created_at", { ascending: false }).order("id"),{message:"טעינת נסיעות קווי החלוקה נכשלה."})
    ]),15000,"טעינת תחנות ונסיעות קווי החלוקה ארכה יותר מדי.");
    if (!isCurrent()) return;
    if (stopResult.error) notify("שגיאה בטעינת תחנות העבודה: " + stopResult.error.message, "error");
    else {
      const grouped = {};
      for (const stop of stopResult.data || []) (grouped[stop.plan_id] ||= []).push(stop);
      setStopsByPlan(grouped);
    }
    if (tripResult.error) notify("שגיאה בטעינת נסיעות קו החלוקה: " + tripResult.error.message, "error");
    else {
      const groupedTrips = {};
      for (const trip of tripResult.data || []) (groupedTrips[trip.daily_work_plan_id] ||= []).push(trip);
      setTripsByPlan(groupedTrips);
    }
    return !d.error&&!v.error&&!shipmentResult.error&&!shipmentStopResult.error&&!assignmentResult.error&&!taskResult.error&&!routeTaskResult.error&&!stopResult.error&&!tripResult.error;
  }, [router]);

  useEffect(() => {
    if (!isSupabaseConfigured) { notify("החיבור למסד הנתונים אינו מוגדר.", "error"); setLoading(false); return; }
    let alive = true;
    const clearPrivateState = () => {
      authGenerationRef.current += 1;
      loadRequestGenerationRef.current += 1;
      setSession(null); setFleet(null); setDrivers([]); setVehicles([]); setPlans([]); setStopsByPlan({});
      setShipments([]); setShipmentStops([]); setRunStopAssignments([]); setTasks([]); setRouteTasks([]); setSelectedTaskByPlan({}); setSelectedShipmentStopByDailyStop({});
      setTripsByPlan({}); setPreTripPlan(null); setPreTripChecks({}); setPreTripDefectDetails("");
      setForm(blankForm()); setMeasurements({}); setShowForm(false); createPlanInFlightRef.current = false; createPlanAttemptRef.current = null; setBusy(false); setMessage(""); setMessageKind("info"); setLoading(true);
    };
    const initialAuthGeneration = authGenerationRef.current;
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, nextSession) => {
      const nextUserId = nextSession?.user?.id || null;
      if (nextUserId && authUserIdRef.current && nextUserId !== authUserIdRef.current) {
        clearPrivateState();
        authUserIdRef.current = nextUserId;
        if (typeof window !== "undefined") window.location.reload();
        return;
      }
      if (nextUserId) authUserIdRef.current = nextUserId;
      if (!nextSession) {
        authUserIdRef.current = null;
        clearPrivateState();
        router.replace("/");
      }
    });
    withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.").then(async ({ data, error }) => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (error || !data.session) { router.replace("/"); return; }
      authUserIdRef.current = data.session.user.id;
      setSession(data.session);
      await loadData(data.session.user, initialAuthGeneration);
      if (alive && initialAuthGeneration === authGenerationRef.current) setLoading(false);
    }).catch(error => {
      if (alive && initialAuthGeneration === authGenerationRef.current) { notify("לא הצלחנו לטעון את תוכניות העבודה: " + (error?.message || "שגיאה לא ידועה"), "error"); setLoading(false); }
    });
    return () => { alive = false; authGenerationRef.current += 1; loadRequestGenerationRef.current += 1; subscription.unsubscribe(); };
  }, [router, loadData]);

  function updateStop(index, field, value) {
    setForm(old => ({ ...old, stops: old.stops.map((stop, i) => i === index ? { ...stop, [field]: value } : stop) }));
  }

  async function createPlan(event) {
    event.preventDefault();
    if (!canManage || !fleet || busy || createPlanInFlightRef.current) return;
    const actionAuthGeneration = authGenerationRef.current;
    const f = form;
    if (f.driver_id && !isDriverEligibleForVehicleAssignment(drivers.find(driver => driver.id === f.driver_id))) {
      notify("לא ניתן לשבץ נהג ללא תוקף רישיון רשום או עם רישיון שפג תוקפו.", "error"); return;
    }
    if (!f.driver_id || !f.vehicle_id || !f.work_date || !f.measurement_reference.trim()) {
      notify("יש למלא תאריך, נהג, רכב ואסמכתת שקילה.", "error"); return;
    }
    if (!f.stops.length || f.stops.some(stop => !stop.address.trim() || !Number.isSafeInteger(Number(stop.planned_quantity_kg)) || Number(stop.planned_quantity_kg) <= 0)) {
      notify("יש להשלים כתובת וכמות מתוכננת חיובית בכל תחנה.", "error"); return;
    }
    const numeric = ["tare_weight_kg","registered_gross_limit_kg","registered_axle_limit_kg","initial_gross_weight_kg","initial_heaviest_axle_kg"];
    if (numeric.some(key => !Number.isSafeInteger(Number(f[key])) || Number(f[key]) <= 0)) {
      notify("יש להזין משקלים שלמים וחיוביים בקילוגרמים.", "error"); return;
    }
    createPlanInFlightRef.current = true;
    setBusy(true); notify("");
    let storage = null;
    try { if (typeof window !== "undefined") storage = window.localStorage; } catch {}
    let attempt = null;
    try {
      const requestArgs = {
        p_fleet_id: fleet.id,
        p_work_date: f.work_date,
        p_driver_id: f.driver_id,
        p_vehicle_id: f.vehicle_id,
        p_tare_weight_kg: Number(f.tare_weight_kg),
        p_registered_gross_limit_kg: Number(f.registered_gross_limit_kg),
        p_registered_axle_limit_kg: Number(f.registered_axle_limit_kg),
        p_initial_gross_weight_kg: Number(f.initial_gross_weight_kg),
        p_initial_heaviest_axle_kg: Number(f.initial_heaviest_axle_kg),
        p_measurement_source: f.measurement_source,
        p_measurement_reference: f.measurement_reference.trim(),
        p_stops: f.stops.map(stop => ({
          operation_kind: stop.operation_kind,
          address: stop.address.trim(),
          planned_quantity_kg: Number(stop.planned_quantity_kg)
        }))
      };
      const fingerprint = await fingerprintCreateRequest(requestArgs);
      if (actionAuthGeneration !== authGenerationRef.current) return;
      const storageKey = createRequestStorageKey("create_daily_work_plan", fleet.id, session.user.id);
      attempt = createPlanAttemptRef.current;
      if (!attempt || attempt.fingerprint !== fingerprint) {
        attempt = getOrCreateCreateRequestAttempt({
          storage, storageKey, fingerprint,
          metadata: { measurementAt: new Date().toISOString() }
        });
        createPlanAttemptRef.current = { ...attempt, storageKey };
      } else if (!attempt.storageKey) {
        attempt.storageKey = storageKey;
      }
      const { data, error } = await withTimeout(supabase.rpc("create_daily_work_plan", {
        ...requestArgs,
        p_measurement_at: attempt.metadata?.measurementAt || new Date().toISOString(),
        p_idempotency_key: attempt.key
      }),20000,"יצירת תוכנית העבודה ארכה יותר מדי. ניתן לנסות שוב בבטחה; מזהה הבקשה נשמר כדי למנוע כפילות.");
      if (actionAuthGeneration !== authGenerationRef.current) return;
      if (error) { notify("לא ניתן ליצור תוכנית עבודה: " + error.message + " אפשר לנסות שוב; ניסיון זה יזוהה ולא ייצור תוכנית כפולה.", "error"); return; }
      clearCreateRequestAttempt({ storage, storageKey: attempt.storageKey, key: attempt.key });
      createPlanAttemptRef.current = null;
      setForm(blankForm()); setShowForm(false);
      let refreshed=false;
      try{refreshed=await loadData(session.user, actionAuthGeneration);}catch(refreshError){refreshed=false;}
      if (actionAuthGeneration === authGenerationRef.current) notify(refreshed?"תוכנית העבודה ותחנותיה נשמרו יחד בהצלחה. התוכנית ממתינה להפעלה.":"תוכנית העבודה נשמרה, אך הרשימה לא התרעננה. רענן את המסך לפני ניסיון נוסף.", refreshed?"success":"error");
    } catch (error) {
      if (actionAuthGeneration === authGenerationRef.current) notify("יצירת התוכנית נכשלה: " + (error?.message || "שגיאה לא ידועה") + " אפשר לנסות שוב; ניסיון זה יזוהה ולא ייצור תוכנית כפולה.", "error");
    } finally { if (actionAuthGeneration === authGenerationRef.current) { createPlanInFlightRef.current = false; setBusy(false); } }
  }

  function availableShipmentStops(plan, dailyStop) {
    if (!plan || !dailyStop || dailyStop.operation_kind !== "unload") return [];
    const assignedStopIds = new Set(runStopAssignments.map(link => link.shipment_stop_id));
    return shipmentStops.filter(stop => {
      const shipment = shipmentsById.get(stop.shipment_id);
      return stop.stop_type === "delivery" && stop.status === "pending" &&
        !assignedStopIds.has(stop.id) &&
        shipment?.customer_id &&
        ["planned","assigned"].includes(shipment.status) &&
        shipment.assigned_driver_id === plan.driver_id &&
        shipment.assigned_vehicle_id === plan.vehicle_id &&
        (!shipment.scheduled_at || israelDate(shipment.scheduled_at) === plan.work_date) &&
        normalizeAddress(stop.address) === normalizeAddress(dailyStop.address);
    });
  }

  async function attachSelectedShipmentStops(plan, dailyStop) {
    if (!canManage || !plan || plan.status !== "planned" || busy) return;
    const candidates = availableShipmentStops(plan, dailyStop);
    const selectedIds = [...new Set(selectedShipmentStopIdsByDailyStop[dailyStop.id] || [])];
    const selected = candidates.filter(candidate => selectedIds.includes(candidate.id));
    if (!selected.length) {
      notify("בחר לפחות תחנת משלוח אחת לשיוך.", "error");
      return;
    }
    if (selected.length > 60) {
      notify("אפשר לשייך עד 60 תחנות משלוח בפעולה אחת. פצל את הבחירה לקבוצות קטנות יותר.", "error");
      return;
    }
    const confirmed = window.confirm(
      "לשייך " + selected.length + " תחנות משלוח שנבחרו לכתובת הפיזית הזו? כל לקוח, משלוח ואישור מסירה יישארו נפרדים."
    );
    if (!confirmed) return;
    const generation = authGenerationRef.current;
    setBusy(true); notify("");
    try {
      const { error } = await withTimeout(supabase.rpc("attach_daily_work_stop_shipment_stops", {
        p_fleet_id: fleet.id,
        p_plan_id: plan.id,
        p_assignments: selected.map(candidate => ({
          daily_work_stop_id: dailyStop.id,
          shipment_stop_id: candidate.id
        }))
      }), 20000, "שיוך משלוחי הלקוחות שנבחרו ארך יותר מדי.");
      if (generation !== authGenerationRef.current) return;
      if (error) throw error;
      setSelectedShipmentStopIdsByDailyStop(old => ({ ...old, [dailyStop.id]: [] }));
      let refreshed = false;
      try { refreshed = await loadData(session.user, generation); } catch (refreshError) { refreshed = false; }
      if (generation === authGenerationRef.current) {
        notify(
          refreshed
            ? selected.length + " תחנות משלוח שנבחרו שויכו לקו. כל לקוח נשאר עם מסמכי מסירה נפרדים."
            : "השיוך נשמר, אך הרשימה לא התרעננה. רענן את המסך לפני פעולה נוספת.",
          refreshed ? "success" : "error"
        );
      }
    } catch (error) {
      if (generation === authGenerationRef.current) {
        notify("לא ניתן לשייך את משלוחי הלקוחות שנבחרו: " + (error?.message || "שגיאה לא ידועה"), "error");
      }
    } finally {
      if (generation === authGenerationRef.current) setBusy(false);
    }
  }

  async function attachAllMatchingShipmentStops(plan, dailyStop) {
    if (!canManage || !plan || plan.status !== "planned" || busy) return;
    const candidates = availableShipmentStops(plan, dailyStop);
    if (!candidates.length) {
      notify("אין תחנות משלוח מתאימות לשיוך בכתובת התחנה הזו.", "error");
      return;
    }
    if (candidates.length > 60) {
      notify("נמצאו יותר מ־60 תחנות למשלוח בכתובת זו. יש לפצל את השיוך לקבוצות קטנות יותר.", "error");
      return;
    }
    const confirmed = window.confirm(
      "לשייך " + candidates.length + " תחנות משלוח לכתובת הפיזית הזו? כל משלוח, לקוח ואישור מסירה יישארו נפרדים."
    );
    if (!confirmed) return;
    const generation = authGenerationRef.current;
    setBusy(true); notify("");
    try {
      const { error } = await withTimeout(supabase.rpc("attach_daily_work_stop_shipment_stops", {
        p_fleet_id: fleet.id,
        p_plan_id: plan.id,
        p_assignments: candidates.map(candidate => ({
          daily_work_stop_id: dailyStop.id,
          shipment_stop_id: candidate.id
        }))
      }), 20000, "שיוך קבוצת תחנות המשלוח ארך יותר מדי.");
      if (generation !== authGenerationRef.current) return;
      if (error) throw error;
      let refreshed = false;
      try { refreshed = await loadData(session.user, generation); } catch (refreshError) { refreshed = false; }
      if (generation === authGenerationRef.current) {
        notify(
          refreshed
            ? candidates.length + " תחנות משלוח שויכו לתחנה הפיזית. כל לקוח נשאר עם משלוח, חתימה ותעודת משלוח נפרדים."
            : "השיוך נשמר, אך הרשימה לא התרעננה. רענן את המסך לפני פעולה נוספת.",
          refreshed ? "success" : "error"
        );
      }
    } catch (error) {
      if (generation === authGenerationRef.current) {
        notify("לא ניתן לשייך את קבוצת תחנות המשלוח: " + (error?.message || "שגיאה לא ידועה"), "error");
      }
    } finally {
      if (generation === authGenerationRef.current) setBusy(false);
    }
  }

  async function detachShipmentStop(plan, assignment) {
    if (!canManage || !plan || plan.status !== "planned" || busy) return;
    const reason = window.prompt("סיבה להסרת תחנת הלקוח מקו החלוקה (לפחות 8 תווים):");
    if (!reason || reason.trim().length < 8) return;
    const generation = authGenerationRef.current;
    setBusy(true); notify("");
    try {
      const { error } = await withTimeout(supabase.rpc("detach_daily_work_stop_shipment_stop", {
        p_fleet_id: fleet.id,
        p_plan_id: plan.id,
        p_assignment_id: assignment.id,
        p_reason: reason.trim()
      }),15000,"הסרת תחנת המשלוח ארכה יותר מדי.");
      if (generation !== authGenerationRef.current) return;
      if (error) throw error;
      let refreshed=false;try{refreshed=await loadData(session.user,generation);}catch(refreshError){}
      if (generation === authGenerationRef.current) notify(refreshed?"תחנת הלקוח הוסרה מהקו והפעולה נשמרה ביומן הביקורת.":"תחנת הלקוח הוסרה, אך הרשימה לא התרעננה. רענן את המסך.", refreshed?"success":"error");
    } catch (error) {
      if (generation === authGenerationRef.current) notify("לא ניתן להסיר את תחנת הלקוח: " + (error?.message || "שגיאה לא ידועה"), "error");
    } finally {
      if (generation === authGenerationRef.current) setBusy(false);
    }
  }

  async function attachTaskToPlan(plan) {
    if (!canManage || !plan || plan.status !== "planned" || busy) return;
    const taskId = selectedTaskByPlan[plan.id];
    if (!taskId) { notify("בחר משימה לפני השיוך לקו.", "error"); return; }
    const generation = authGenerationRef.current;
    setBusy(true); notify("");
    try {
      const { error } = await withTimeout(supabase.rpc("attach_daily_work_plan_tasks", {
        p_fleet_id: fleet.id,
        p_plan_id: plan.id,
        p_task_ids: [taskId]
      }),15000,"שיוך המשימה לקו החלוקה ארך יותר מדי.");
      if (generation !== authGenerationRef.current) return;
      if (error) throw error;
      setSelectedTaskByPlan(old => ({ ...old, [plan.id]: "" }));
      const refreshed = await loadData(session.user,generation);
      if (generation === authGenerationRef.current) notify(refreshed ? "המשימה צורפה לקו. כל משלוח ולקוח נשארים מתועדים בנפרד." : "המשימה צורפה, אך הרשימה לא התרעננה. רענן לפני פעולה נוספת.", refreshed ? "success" : "error");
    } catch (error) {
      if (generation === authGenerationRef.current) notify("לא ניתן לצרף את המשימה: " + (error?.message || "שגיאה לא ידועה"), "error");
    } finally {
      if (generation === authGenerationRef.current) setBusy(false);
    }
  }

  function openPlanPreTrip(plan) {
    const assignedDriver = drivers.find(driver => driver.id === plan?.driver_id);
    const isAssignedDriver = assignedDriver?.user_id === session?.user?.id;
    if (!canManage && !isAssignedDriver) { notify("רק מנהל מורשה או הנהג המשויך לקו יכולים לפתוח את הנסיעה.", "error"); return; }
    if (!plan || plan.status !== "active") { notify("יש להפעיל את קו החלוקה לפני פתיחת נסיעה.", "error"); return; }
    setPreTripPlan(plan);
    setPreTripChecks({});
    setPreTripDefectDetails("");
    notify("");
  }

  async function confirmPlanPreTrip() {
    const generation = authGenerationRef.current;
    const plan = preTripPlan;
    if (!plan || !fleet || !session?.user || generation !== authGenerationRef.current) return;
    const result = buildPreTripChecklist(preTripItems, preTripChecks, preTripDefectDetails);
    if (!result.valid) { notify(result.message, "error"); return; }
    setBusy(true); notify("");
    try {
      const { data: tripId, error } = await withTimeout(supabase.rpc("start_daily_work_plan_trip", {
        p_fleet_id: fleet.id,
        p_plan_id: plan.id,
        p_checklist: result.checklist
      }),20000,"פתיחת נסיעת קו החלוקה ארכה יותר מדי.");
      if (generation !== authGenerationRef.current) return;
      if (error) throw error;
      setPreTripPlan(null);
      setPreTripDefectDetails("");
      let refreshed=false;try{refreshed=await loadData(session.user,generation);}catch(refreshError){}
      if (generation !== authGenerationRef.current) return;
      if(!refreshed){notify(tripId?"נסיעת החלוקה נפתחה ונשמרה, אך הרשימה לא התרעננה. רענן את המסך.":"בדיקת היציאה נשמרה, אך הרשימה לא התרעננה. בדוק את סטטוס הקו לפני פעולה נוספת.","error");return;}
      if (!tripId) {
        notify(result.hasDefects
          ? "נמצאו ליקויים. הבדיקה נשמרה ונפתח אירוע בטיחות, אך נסיעת החלוקה לא נפתחה. יש לטפל בליקוי ולקבל אישור לפני יציאה."
          : "הבדיקה נשמרה, אך הנסיעה לא נפתחה. יש לבדוק את כשירות הנהג והרכב לפני יציאה.", "error");
        return;
      }
      notify("בדיקת הרכב נשמרה ונסיעת החלוקה נפתחה. מעקב GPS זמין במסך משימות ונסיעות.", "success");
    } catch (error) {
      if (generation === authGenerationRef.current) notify("לא ניתן לפתוח את נסיעת החלוקה: " + (error?.message || "שגיאה לא ידועה"), "error");
    } finally {
      if (generation === authGenerationRef.current) setBusy(false);
    }
  }

  async function skipDailyWorkStop(plan, stop) {
    const assignedDriver = drivers.find(driver => driver.id === plan?.driver_id);
    if (!canManage && assignedDriver?.user_id !== session?.user?.id) {
      notify("רק מנהל מורשה או הנהג המשויך לקו יכולים לדלג על תחנה.", "error");
      return;
    }
    const reason = window.prompt("סיבת דילוג על התחנה (לפחות 8 תווים):");
    if (!reason || reason.trim().length < 8) return;
    const generation = authGenerationRef.current;
    setBusy(true); notify("");
    try {
      const { error } = await withTimeout(supabase.rpc("skip_daily_work_stop", {
        p_fleet_id: fleet.id,
        p_plan_id: plan.id,
        p_stop_id: stop.id,
        p_reason: reason.trim()
      }),15000,"דילוג על התחנה ארך יותר מדי.");
      if (generation !== authGenerationRef.current) return;
      if (error) throw error;
      let refreshed=false;try{refreshed=await loadData(session.user,generation);}catch(refreshError){}
      if (generation === authGenerationRef.current) notify(refreshed?"התחנה סומנה כדילוג והסיבה נשמרה ביומן הביקורת.":"התחנה סומנה כדילוג, אך הרשימה לא התרעננה. רענן את המסך.", refreshed?"success":"error");
    } catch (error) {
      if (generation === authGenerationRef.current) notify("לא ניתן לדלג על התחנה: " + (error?.message || "שגיאה לא ידועה"), "error");
    } finally {
      if (generation === authGenerationRef.current) setBusy(false);
    }
  }

  async function activatePlan(plan) {
    if (!canManage || plan.status !== "planned" || busy) return;
    const actionAuthGeneration = authGenerationRef.current;
    setBusy(true); notify("");
    try {
      const { error } = await withTimeout(supabase.rpc("activate_daily_work_plan", {
        p_fleet_id: fleet.id,
        p_plan_id: plan.id
      }),15000,"הפעלת קו החלוקה ארכה יותר מדי.");
      if (actionAuthGeneration !== authGenerationRef.current) return;
      if (error) { notify("לא ניתן להפעיל את התוכנית. ייתכן שכבר קיים שיבוץ פעיל לאותו נהג או רכב: " + error.message, "error"); return; }
      let refreshed=false;try{refreshed=await loadData(session.user,actionAuthGeneration);}catch(refreshError){}
      if (actionAuthGeneration === authGenerationRef.current) notify(refreshed?"קו החלוקה הופעל. הנהג יכול לבצע בדיקת בטיחות לפני יציאה, לפתוח נסיעה ולהתחיל מעקב GPS.":"קו החלוקה הופעל, אך הרשימה לא התרעננה. רענן את המסך.", refreshed?"success":"error");
    } catch (error) {
      if (actionAuthGeneration === authGenerationRef.current) notify("הפעלת התוכנית נכשלה: " + (error?.message || "שגיאה לא ידועה") + ". אפשר לנסות שוב.", "error");
    } finally { if (actionAuthGeneration === authGenerationRef.current) setBusy(false); }
  }

  async function completeStop(plan, stop) {
    const actionAuthGeneration = authGenerationRef.current;
    const input = measurements[stop.id] || {};
    const quantity = Number(input.quantity_kg ?? stop.planned_quantity_kg);
    const gross = Number(input.measured_gross_weight_kg);
    const axle = Number(input.measured_heaviest_axle_kg);
    if (!Number.isSafeInteger(quantity) || quantity <= 0 || quantity > Number(stop.planned_quantity_kg)) {
      notify("הכמות בפועל חייבת להיות חיובית ולא לחרוג מהכמות המתוכננת.", "error"); return;
    }
    if (![gross, axle].every(value => Number.isSafeInteger(value) && value > 0) || !input.reference?.trim()) {
      notify("נדרשים משקל כולל, עומס הסרן הכבד ביותר ואסמכתת מדידה.", "error"); return;
    }
    setBusy(true); notify("");
    try {
      if (typeof window === "undefined" || !window.sessionStorage) {
        throw new Error("אחסון ניסיונות חוזרים אינו זמין. לא נשלחה פעולת השקילה.");
      }
      const stablePayload = {
        fleet_id: fleet.id,
        plan_id: plan.id,
        stop_id: stop.id,
        operation_kind: stop.operation_kind,
        quantity_kg: quantity,
        measured_gross_weight_kg: gross,
        measured_heaviest_axle_kg: axle,
        measurement_source: input.source || "weighbridge_ticket",
        measurement_reference: input.reference.trim()
      };
      const fingerprint = await fingerprintCreateRequest(stablePayload);
      const storageKey = createRequestStorageKey("daily-load-stop:" + plan.id + ":" + stop.id, fleet.id, session.user.id);
      const attempt = getOrCreateCreateRequestAttempt({
        storage: window.sessionStorage,
        storageKey,
        fingerprint,
        metadata: { expectedRevision: plan.load_revision, measuredAt: new Date().toISOString() }
      });
      const stored = JSON.parse(window.sessionStorage.getItem(storageKey) || "[]");
      if (!stored.some(item => item.key === attempt.key && item.fingerprint === fingerprint) ||
          !Number.isInteger(attempt.metadata?.expectedRevision) ||
          typeof attempt.metadata?.measuredAt !== "string") {
        throw new Error("לא ניתן לשחזר את פרטי ניסיון השקילה הקודם. רענן את הנתונים ובדוק את מצב התחנה.");
      }
      const { data, error } = await withTimeout(supabase.rpc("record_daily_load_operation", {
        p_fleet_id: fleet.id,
        p_plan_id: plan.id,
        p_stop_id: stop.id,
        p_event_key: attempt.key,
        p_operation_kind: stop.operation_kind,
        p_quantity_kg: quantity,
        p_measured_gross_weight_kg: gross,
        p_measured_heaviest_axle_kg: axle,
        p_measured_at: attempt.metadata.measuredAt,
        p_measurement_source: input.source || "weighbridge_ticket",
        p_measurement_reference: input.reference.trim(),
        p_expected_revision: attempt.metadata.expectedRevision
      }),15000,"שמירת נתוני השקילה ארכה יותר מדי. מזהה הפעולה ונתוני המדידה נשמרו כדי לאפשר ניסיון חוזר בטוח.");
      if (actionAuthGeneration !== authGenerationRef.current) return;
      if (error) {
        if (String(error.message || "").includes("Stale load revision")) {
          clearCreateRequestAttempt({ storage: window.sessionStorage, storageKey, key: attempt.key });
        }
        notify("התחנה לא עודכנה. בדוק שהשקילה עדכנית ושהמשקלים עומדים במגבלות: " + error.message, "error");
        return;
      }
      clearCreateRequestAttempt({ storage: window.sessionStorage, storageKey, key: attempt.key });
      let refreshed=false;try{refreshed=await loadData(session.user,actionAuthGeneration);}catch(refreshError){}
      if (actionAuthGeneration === authGenerationRef.current) notify(data?.replayed?"הפעולה כבר נשמרה קודם לכן. תוצאת השקילה המקורית אומתה והוצגה ביומן.":refreshed?"התחנה הושלמה והמשקלים עודכנו ביומן המאובטח.":"התחנה הושלמה והמשקלים נשמרו, אך הרשימה לא התרעננה. רענן את המסך.", refreshed?"success":"error");
    } catch (error) {
      if (actionAuthGeneration === authGenerationRef.current) notify("עדכון התחנה נכשל: " + (error?.message || "שגיאה לא ידועה") + ". אם זו תקלה זמנית, אפשר לנסות שוב עם אותם נתוני שקילה.", "error");
    } finally { if (actionAuthGeneration === authGenerationRef.current) setBusy(false); }
  }

  if (loading) return <main className="fleet-home" dir="rtl"><section className="fleet-content"><div className="fleet-panel">טוען תוכניות עבודה...</div></section></main>;

  return <main className="fleet-home" dir="rtl">
    <header className="fleet-header">
      <div className="auth-brand"><span><Truck size={24}/></span><div><h1>TruckSafe</h1><small>ניהול צי חכם</small></div></div>
      <div className="drivers-header-actions">
        <a className="nav-link" href="/"><ArrowRight size={16}/> לוח הבקרה</a>
        <a className="nav-link" href="/tasks"><ClipboardList size={16}/> משימות ונסיעות</a>
        <a className="nav-link" href="/shipments"><Truck size={15}/> משלוחים ותעודות מסירה</a>
      </div>
    </header>
    <section className="fleet-content">
      <div className="fleet-welcome">
        <div><small>תכנון ותפעול יומי</small><h2>קווי חלוקה, תוכניות עבודה והעמסות</h2><p>{fleet?.name || "הצי שלך"} · {plans.length} תוכניות אחרונות</p></div>
        {canManage && <button className="primary-btn" onClick={() => { setShowForm(v => !v); notify(""); }}><Plus size={16}/> תוכנית עבודה חדשה</button>}
      </div>
      {message && <div className="auth-message" role="status" style={messageKind === "success" ? { background: "#eaf8f1", color: "#18794e" } : messageKind === "error" ? { background: "#fff0f0", color: "#9b1c1c" } : {}}>{message}</div>}

      {preTripPlan && <section className="fleet-panel">
        <div className="auth-message" role="note">יש לאשר כל סעיף לאחר בדיקה בפועל. פתיחת הנסיעה תבדוק בנוסף את תוקף רישיון הנהג, מסמכי הרכב והיעדר אירועי בטיחות פתוחים.</div>
        <div className="fleet-panel-head"><div><h3>בדיקת רכב לפני יציאה לקו</h3><p>{new Date(preTripPlan.work_date + "T00:00:00").toLocaleDateString("he-IL")} · {vehicleNames.get(preTripPlan.vehicle_id) || "רכב"} · {driverNames.get(preTripPlan.driver_id) || "נהג"}</p></div><span className="role-pill">בדיקת בטיחות</span></div>
        <div className="task-list">{preTripItems.map((item, i) => <div className="task-assignees" key={item} style={{ padding: "10px 4px", alignItems: "center", justifyContent: "space-between", gap: 12 }}><span>{item}</span><select aria-label={item} value={preTripChecks[i] === true ? "ok" : preTripChecks[i] === false ? "defect" : ""} onChange={e => setPreTripChecks(old => ({ ...old, [i]: e.target.value === "ok" ? true : e.target.value === "defect" ? false : undefined }))}><option value="">בחר מצב</option><option value="ok">תקין</option><option value="defect">לא תקין</option></select></div>)}</div>
        {preTripItems.some((_, i) => preTripChecks[i] === false) && <label style={{ display: "grid", gap: 6, marginTop: 12 }}>פירוט הליקוי (חובה, לפחות 5 תווים)<textarea rows={3} maxLength={1000} value={preTripDefectDetails} onChange={e => setPreTripDefectDetails(e.target.value)} placeholder="תאר מה נמצא, באיזה רכיב ומה דורש טיפול"/></label>}
        <div className="task-actions"><button className="primary-btn" disabled={busy || !preTripItems.every((_, i) => typeof preTripChecks[i] === "boolean") || (preTripItems.some((_, i) => preTripChecks[i] === false) && preTripDefectDetails.trim().length < 5)} onClick={confirmPlanPreTrip}>{preTripItems.some((_, i) => preTripChecks[i] === false) ? "שמירת בדיקה ודיווח תקלה" : "אישור בדיקה ופתיחת נסיעה"}</button><button className="secondary-btn" disabled={busy} onClick={() => { setPreTripPlan(null); setPreTripDefectDetails(""); }}>ביטול</button></div>
      </section>}

      {showForm && canManage && <form className="fleet-panel daily-plan-form" onSubmit={createPlan}>
        <div className="fleet-panel-head"><div><h3>יצירת קו חלוקה / תוכנית עבודה</h3><p>תחילה מגדירים משאית, נהג ותחנות פיזיות; לאחר השמירה משייכים לכל תחנה משלוחים של לקוחות שונים. כל משלוח ותעודת מסירה נשארים נפרדים.</p></div></div>
        <div className="task-form-grid">
          <label>תאריך עבודה<input type="date" required value={form.work_date} onChange={e => setForm({ ...form, work_date: e.target.value })}/></label>
          <label>נהג<select required value={form.driver_id} onChange={e => setForm({ ...form, driver_id: e.target.value })}><option value="">בחירת נהג</option>{drivers.filter(d => isDriverEligibleForVehicleAssignment(d)).map(d => <option key={d.id} value={d.id}>{d.full_name}</option>)}</select></label>
          <label>רכב<select required value={form.vehicle_id} onChange={e => { const vehicle = vehicles.find(v => v.id === e.target.value); setForm(old => ({ ...old, vehicle_id: e.target.value, tare_weight_kg: vehicle?.empty_weight_kg ?? "", registered_gross_limit_kg: vehicle?.gross_weight_kg ?? "", registered_axle_limit_kg: vehicle?.weight_per_axle_kg ?? "" })); }}><option value="">בחירת רכב</option>{vehicles.filter(v => ["available","assigned"].includes(v.status) && v.registration_verification_status === "verified" && v.empty_weight_kg != null && v.gross_weight_kg != null && v.weight_per_axle_kg != null).map(v => <option key={v.id} value={v.id}>{v.registration_number} · {v.vehicle_type || "משאית"}</option>)}</select></label>
        </div>
        <h4 className="daily-section-title"><Scale size={17}/> נתוני רכב ושקילה התחלתית</h4>
        <div className="task-form-grid">
          <div className="daily-verified-profile task-wide"><b>מגבלות רכב מאומתות</b>{selectedVehicle ? <p>משקל עצמי: {Number(selectedVehicle.empty_weight_kg).toLocaleString("he-IL")} ק״ג · משקל כולל מותר: {Number(selectedVehicle.gross_weight_kg).toLocaleString("he-IL")} ק״ג · עומס סרן מותר: {Number(selectedVehicle.weight_per_axle_kg).toLocaleString("he-IL")} ק״ג</p> : <p>בחר רכב עם מסמכי רישוי ונתוני משקל שאומתו. לא ניתן לתכנן עם רכב לא מאומת.</p>}</div>
          <label>משקל כולל שנמדד עכשיו (ק״ג)<input required type="number" min="1" step="1" value={form.initial_gross_weight_kg} onChange={e => setForm({ ...form, initial_gross_weight_kg: e.target.value })}/></label>
          <label>עומס הסרן הכבד ביותר שנמדד (ק״ג)<input required type="number" min="1" step="1" value={form.initial_heaviest_axle_kg} onChange={e => setForm({ ...form, initial_heaviest_axle_kg: e.target.value })}/></label>
          <label>מקור המדידה<select value={form.measurement_source} onChange={e => setForm({ ...form, measurement_source: e.target.value })}><option value="weighbridge_ticket">תעודת שקילה</option><option value="certified_onboard_scale">משקל מובנה מאושר</option></select></label>
          <label className="task-wide">מספר תעודה / אסמכתת שקילה<input required maxLength="120" value={form.measurement_reference} onChange={e => setForm({ ...form, measurement_reference: e.target.value })} placeholder="מספר תעודת שקילה או מזהה משקל מאושר"/></label>
        </div>
        <h4 className="daily-section-title"><MapPin size={17}/> תחנות לפי סדר הנסיעה</h4>
        {form.stops.map((stop, index) => <div className="daily-stop-editor" key={index}>
          <b>תחנה {index + 1}</b>
          <label>סוג פעולה<select value={stop.operation_kind} onChange={e => updateStop(index, "operation_kind", e.target.value)}><option value="unload">פריקה</option><option value="load">העמסה</option></select></label>
          <label>כתובת / לקוח<input required maxLength="240" value={stop.address} onChange={e => updateStop(index, "address", e.target.value)} placeholder="כתובת התחנה"/></label>
          <label>כמות מתוכננת (ק״ג)<input required type="number" min="1" step="1" value={stop.planned_quantity_kg} onChange={e => updateStop(index, "planned_quantity_kg", e.target.value)}/></label>
          {form.stops.length > 1 && <button type="button" className="secondary-btn" onClick={() => setForm(old => ({ ...old, stops: old.stops.filter((_, i) => i !== index) }))}>הסרת תחנה</button>}
        </div>)}
        <button type="button" className="secondary-btn" disabled={form.stops.length >= 30} onClick={() => setForm(old => ({ ...old, stops: [...old.stops, blankStop()] }))}><Plus size={15}/> הוספת תחנה</button>
        <div className="daily-safety-note"><Scale size={17}/> יש להזין נתוני שקילה אמיתיים ומאומתים. המערכת אינה מחשבת עומס סרן מתוך כמות המטען.</div>
        <div className="driver-form-actions"><button className="primary-btn" disabled={busy}>{busy ? "שומר..." : "שמירת תוכנית עבודה"}</button><button type="button" className="secondary-btn" disabled={busy} onClick={() => setShowForm(false)}>ביטול</button></div>
      </form>}

      {!canRead ? <div className="fleet-panel">אין סביבת עבודה פעילה להצגה.</div> : plans.length === 0 ? <div className="fleet-panel fleet-empty"><ClipboardList size={32}/><p>עדיין אין תוכניות עבודה.</p><span>{canManage ? "צור תוכנית ראשונה כדי לשבץ נהג, רכב ותחנות." : "תוכניות שיוקצו לך יופיעו כאן."}</span></div> :
        <div className="daily-plan-list">{plans.map(plan => {
          const stops = stopsByPlan[plan.id] || [];
          const planTrips = tripsByPlan[plan.id] || [];
          const activeTrip = planTrips.find(trip => trip.status === "active");
          const assignedDriver = drivers.find(driver => driver.id === plan.driver_id);
          const canStartPlanTrip = canManage || assignedDriver?.user_id === session?.user?.id;
          const completed = stops.filter(stop => stop.status === "completed").length;
          const skipped = stops.filter(stop => stop.status === "skipped").length;
          const resolved = completed + skipped;
          const canSkipStop = canManage || assignedDriver?.user_id === session?.user?.id;
          const progress = stops.length ? Math.round(resolved / stops.length * 100) : 0;
          return <article className="fleet-panel daily-plan-card" key={plan.id}>
            <div className="fleet-panel-head">
              <div><h3>{new Date(plan.work_date + "T00:00:00").toLocaleDateString("he-IL")} · {vehicleNames.get(plan.vehicle_id) || "רכב"}</h3><p><UserRound size={13}/> {driverNames.get(plan.driver_id) || "נהג"} · גרסה {plan.load_revision}</p></div>
              <span className={"task-status " + (plan.status === "active" ? "task-in_progress" : plan.status === "completed" ? "task-completed" : "task-pending")}>{plan.status === "active" ? "פעילה" : plan.status === "completed" ? "הושלמה" : plan.status === "cancelled" ? "בוטלה" : "ממתינה להפעלה"}</span>
            </div>
            <div className="daily-weight-grid">
              <div><small>משקל כולל נוכחי</small><b>{Number(plan.current_gross_weight_kg).toLocaleString("he-IL")} ק״ג</b></div>
              <div><small>עומס סרן כבד ביותר</small><b>{Number(plan.current_heaviest_axle_kg).toLocaleString("he-IL")} ק״ג</b></div>
              <div><small>מגבלת משקל כולל</small><b>{Number(plan.registered_gross_limit_kg).toLocaleString("he-IL")} ק״ג</b></div>
              <div><small>מקור שקילה אחרונה</small><b>{sourceLabels[plan.measurement_source] || "לא ידוע"}</b></div>
            </div>
            <div className="daily-progress"><span>התקדמות תחנות: {resolved}/{stops.length} · {completed} הושלמו · {skipped} דולגו</span><div><i style={{ width: progress + "%" }}/></div></div>
            {(() => {
              const attached = routeTasks.filter(item => item.plan_id === plan.id);
              const attachedIds = new Set(attached.map(item => item.task_id));
              const planStopIds = new Set(stops.map(item => item.id));
              const candidates = tasks.filter(task => {
                if (!["cargo_delivery","multi_stop_delivery"].includes(task.task_type) || task.status !== "assigned" ||
                    task.assigned_driver_id !== plan.driver_id || task.assigned_vehicle_id !== plan.vehicle_id ||
                    attachedIds.has(task.id) || routeTasks.some(item => item.task_id === task.id && item.plan_id !== plan.id &&
                      plans.some(other => other.id === item.plan_id && ["planned","active"].includes(other.status)))) return false;
                const taskShipments = shipments.filter(shipment => shipment.task_id === task.id);
                if (!taskShipments.length || taskShipments.some(shipment => !["planned","assigned"].includes(shipment.status))) return false;
                const ids = new Set(taskShipments.map(shipment => shipment.id));
                const requiredStops = shipmentStops.filter(stop => ids.has(stop.shipment_id));
                return requiredStops.length > 0 && requiredStops.every(stop =>
                  runStopAssignments.some(link => link.shipment_stop_id === stop.id && planStopIds.has(stops.find(dailyStop => dailyStop.id === link.daily_work_stop_id)?.id))
                );
              });
              return <section className="daily-run-link-form">
                <b>משימות בקו ({attached.length})</b>
                {attached.length > 0 && <div className="daily-stop-linked-shipments">{attached.map(item => {
                  const task = tasks.find(candidate => candidate.id === item.task_id);
                  return <div className="daily-linked-shipment" key={item.id}>
                    <span>{task?.reference_code || task?.title || "משימת חלוקה"} · {task?.task_type === "multi_stop_delivery" ? "חלוקה למספר לקוחות" : "הובלת סחורה"}</span>
                  </div>;
                })}</div>}
                {canManage && plan.status === "planned" && <div>
                  <label>הוספת משימה לקו
                    <select value={selectedTaskByPlan[plan.id] || ""} onChange={e => setSelectedTaskByPlan(old => ({ ...old, [plan.id]: e.target.value }))}>
                      <option value="">בחירת משימה מוכנה</option>
                      {candidates.map(task => <option key={task.id} value={task.id}>{task.reference_code || task.title} · {task.task_type === "multi_stop_delivery" ? "חלוקה מרובת לקוחות" : "הובלת סחורה"}</option>)}
                    </select>
                  </label>
                  <button type="button" className="secondary-btn" disabled={busy || !selectedTaskByPlan[plan.id] || !candidates.some(task => task.id === selectedTaskByPlan[plan.id])} onClick={() => attachTaskToPlan(plan)}>הוספה לקו</button>
                  <small>אפשר לצרף רק משימות חלוקה של אותו נהג ורכב, לאחר שכל תחנות המשלוח שלהן שויכו לתחנות פיזיות בקו.</small>
                  {candidates.length === 0 && <small>אין כרגע משימות מתאימות ומוכנות לצירוף. יש לבדוק שיוך נהג ורכב, משלוחים ותחנות לקוח בקו.</small>}
                </div>}
              </section>;
            })()}
            {plan.status === "completed" && resolved < stops.length && <div className="daily-trip-warning">הנסיעה הסתיימה, אך נותרו תחנות שלא הושלמו. יש לבדוק משלוחים שלא נמסרו ולשחרר אותם לתכנון מחדש.</div>}
            {canManage && plan.status === "planned" && <button className="primary-btn" disabled={busy || !stops.length} onClick={() => activatePlan(plan)}><Play size={15}/> הפעלת תוכנית</button>}
            {plan.status === "active" && activeTrip && <div className="daily-trip-state"><b>נסיעת החלוקה פעילה</b><span>התחילה: {activeTrip.started_at ? new Date(activeTrip.started_at).toLocaleString("he-IL") : "לא צוין"}</span><a className="nav-link" href="/tasks">מעקב GPS וסיום נסיעה</a></div>}
            {plan.status === "active" && !activeTrip && canStartPlanTrip && <button className="primary-btn" disabled={busy} onClick={() => openPlanPreTrip(plan)}><Play size={15}/> פתיחת נסיעה ובדיקת בטיחות</button>}
            {plan.status === "completed" && planTrips.some(trip => trip.status === "completed") && <div className="daily-trip-state"><b>נסיעת החלוקה הסתיימה</b><a className="nav-link" href="/tasks">צפייה בהיסטוריית הנסיעה</a></div>}
            <div className="daily-stop-list">{stops.map(stop => {
              const linkedAssignments = runStopAssignments.filter(link => link.daily_work_stop_id === stop.id);
              const candidates = availableShipmentStops(plan, stop);
              const hasProgressedShipmentDelivery = linkedAssignments.some(link => ["in_progress","completed","partially_completed"].includes(shipmentStops.find(item => item.id === link.shipment_stop_id)?.status));
              const input = measurements[stop.id] || {};
              const expected = Number(plan.current_gross_weight_kg) + (stop.operation_kind === "load" ? 1 : -1) * Number(input.quantity_kg ?? stop.planned_quantity_kg);
              return <section className="daily-stop" id={"daily-stop-" + stop.id} key={stop.id}>
                <div className="daily-stop-heading"><b>{stop.sequence_no}. {stop.operation_kind === "load" ? "העמסה" : "פריקה"} · {stop.address}</b><span className={stop.status === "completed" ? "task-status task-completed" : "task-status task-pending"}>{stop.status === "completed" ? "הושלמה" : stop.status === "skipped" ? "דולגה" : "ממתינה"}</span></div>
                <p>כמות מתוכננת: {Number(stop.planned_quantity_kg).toLocaleString("he-IL")} ק״ג {stop.actual_quantity_kg ? "· בוצעו " + Number(stop.actual_quantity_kg).toLocaleString("he-IL") + " ק״ג" : ""}</p>
                {stop.status === "skipped" && <small className="daily-skipped-reason">סיבת דילוג: {stop.skipped_reason || "לא צוין"}</small>}
                {linkedAssignments.length > 0 && <div className="daily-stop-linked-shipments">
                  <b>משלוחי לקוחות בתחנה זו ({linkedAssignments.length})</b>
                  {linkedAssignments.map(link => {
                    const shipment = shipmentsById.get(link.shipment_id);
                    const shipmentStop = shipmentStops.find(item => item.id === link.shipment_stop_id);
                    return <div className="daily-linked-shipment" key={link.id}>
                      <span>{shipment?.customer_name || "לקוח"}{shipment?.delivery_reference ? " · " + shipment.delivery_reference : ""} · תחנה {shipmentStop?.sequence_no || "—"}</span>
                      {shipment && <a className="nav-link" href={"/shipments#shipment-" + shipment.id}>פתיחת המשלוח ותעודת המסירה</a>}
                      {canManage && ["planned","cancelled","completed"].includes(plan.status) && ["pending","skipped","delivery_exception"].includes(shipmentStop?.status) && <button type="button" className="secondary-btn" disabled={busy} onClick={() => detachShipmentStop(plan, link)}>הסרה מהקו</button>}
                    </div>;
                  })}
                  <small>כל לקוח נשאר במשלוח נפרד ומקבל תעודת מסירה נפרדת.</small>
                </div>}
                {canManage && plan.status === "planned" && stop.operation_kind === "unload" && <div className="daily-run-link-form">
                  <div className="daily-shipment-multi-select">
                    <b>בחירת לקוחות ומשלוחים לתחנה זו</b>
                    <small>מוצגים רק משלוחים פתוחים של הנהג והרכב המשויכים לקו, בתאריך המתאים ובכתובת זהה לתחנה.</small>
                    {candidates.map(candidate => {
                      const shipment = shipmentsById.get(candidate.shipment_id);
                      const selectedIds = selectedShipmentStopIdsByDailyStop[stop.id] || [];
                      return <label key={candidate.id} className="daily-shipment-choice" style={{ display: "flex", alignItems: "flex-start", gap: 10, padding: "9px 4px", borderBottom: "1px solid var(--border, #e5e7eb)" }}>
                        <input
                          type="checkbox"
                          checked={selectedIds.includes(candidate.id)}
                          disabled={busy}
                          onChange={event => setSelectedShipmentStopIdsByDailyStop(old => {
                            const current = old[stop.id] || [];
                            const next = event.target.checked
                              ? [...new Set([...current, candidate.id])]
                              : current.filter(id => id !== candidate.id);
                            return { ...old, [stop.id]: next };
                          })}
                        />
                        <span>{shipment?.customer_name || "לקוח"}{shipment?.delivery_reference ? " · " + shipment.delivery_reference : ""} · תחנת משלוח {candidate.sequence_no}</span>
                      </label>;
                    })}
                    <button type="button" className="secondary-btn" disabled={busy || !(selectedShipmentStopIdsByDailyStop[stop.id] || []).some(id => candidates.some(candidate => candidate.id === id))} onClick={() => attachSelectedShipmentStops(plan, stop)}>
                      שיוך הבחירות ({(selectedShipmentStopIdsByDailyStop[stop.id] || []).filter(id => candidates.some(candidate => candidate.id === id)).length})
                    </button>
                  </div>
                  {candidates.length > 1 && <button type="button" className="secondary-btn" disabled={busy} onClick={() => attachAllMatchingShipmentStops(plan, stop)}>שיוך כל {candidates.length} תחנות המשלוח בכתובת זו</button>}
                  {candidates.length === 0 && <small>אין כרגע תחנות משלוח פתוחות לנהג ולרכב של הקו בכתובת זו. יש לוודא שהמשלוח משויך לאותו נהג ורכב, שתאריך האספקה תואם לתאריך הקו ושהכתובת תואמת.</small>}
                </div>}
                {plan.status === "active" && stop.status === "pending" && <div className="daily-measurement-form">
                  <label>כמות בפועל (ק״ג)<input type="number" min="1" max={stop.planned_quantity_kg} step="1" value={input.quantity_kg ?? stop.planned_quantity_kg} onChange={e => setMeasurements(old => ({ ...old, [stop.id]: { ...old[stop.id], quantity_kg: e.target.value } }))}/></label>
                  <label>משקל כולל שנמדד (ק״ג)<input type="number" min="1" step="1" value={input.measured_gross_weight_kg || ""} onChange={e => setMeasurements(old => ({ ...old, [stop.id]: { ...old[stop.id], measured_gross_weight_kg: e.target.value } }))}/></label>
                  <label>עומס סרן כבד ביותר (ק״ג)<input type="number" min="1" step="1" value={input.measured_heaviest_axle_kg || ""} onChange={e => setMeasurements(old => ({ ...old, [stop.id]: { ...old[stop.id], measured_heaviest_axle_kg: e.target.value } }))}/></label>
                  <label>מקור מדידה<select value={input.source || "weighbridge_ticket"} onChange={e => setMeasurements(old => ({ ...old, [stop.id]: { ...old[stop.id], source: e.target.value } }))}><option value="weighbridge_ticket">תעודת שקילה</option><option value="certified_onboard_scale">משקל מובנה מאושר</option></select></label>
                  <label className="daily-wide">מספר תעודה / אסמכתה<input maxLength="120" value={input.reference || ""} onChange={e => setMeasurements(old => ({ ...old, [stop.id]: { ...old[stop.id], reference: e.target.value } }))}/></label>
                  <div className="daily-measurement-hint">שינוי משקל צפוי לפי הכמות: {expected.toLocaleString("he-IL")} ק״ג. האישור יתקבל רק לפי השקילה בפועל ובדיקת השרת.</div>
                  <div className="task-actions">
                    <button className="primary-btn" disabled={busy} onClick={() => completeStop(plan, stop)}><CheckCircle2 size={15}/> אישור שקילה והשלמת תחנה</button>
                    {canSkipStop && !hasProgressedShipmentDelivery && <button type="button" className="secondary-btn" disabled={busy} onClick={() => skipDailyWorkStop(plan, stop)}>דילוג על תחנה עם סיבה</button>}
                  </div>
                </div>}
              </section>;
            })}</div>
          </article>;
        })}</div>}
      <p className="fleet-foot">TruckSafe Fleet V1 · יומן העמסות בלתי־מחיק · עדכון משקל רק לפי מדידה מאומתת</p>
    </section>
  </main>;
}
