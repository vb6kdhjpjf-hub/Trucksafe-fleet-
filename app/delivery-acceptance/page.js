"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { ArrowRight, CheckCircle2, RefreshCw, Truck } from "lucide-react";

const quantityFields = [
  ["delivered_quantity", "נמסר בפועל"],
  ["accepted_quantity", "אושר על ידי הלקוח"],
  ["damaged_quantity", "פגום"],
  ["rejected_quantity", "נדחה"],
  ["returned_quantity", "הוחזר"]
];

function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}

const blankResult = () => ({
  delivered_quantity: "",
  accepted_quantity: "",
  damaged_quantity: "0",
  rejected_quantity: "0",
  returned_quantity: "0"
});

export default function DeliveryAcceptancePage() {
  const router = useRouter();
  const [session, setSession] = useState(null);
  const [fleet, setFleet] = useState(null);
  const [role, setRole] = useState("");
  const [stops, setStops] = useState([]);
  const [results, setResults] = useState({});
  const [reasons, setReasons] = useState({});
  const [busyStop, setBusyStop] = useState("");
  const [loading, setLoading] = useState(true);
  const [message, setMessage] = useState("");
  const [messageKind, setMessageKind] = useState("info");
  const authGenerationRef=useRef(0),loadGenerationRef=useRef(0),authUserIdRef=useRef(null),submitKeysRef=useRef(new Map());

  const notify = (value, kind = "info") => {
    setMessage(value);
    setMessageKind(kind);
  };

  const loadData = useCallback(async (authGeneration=authGenerationRef.current) => {
    const requestGeneration=++loadGenerationRef.current;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadGenerationRef.current;
    setLoading(true);
    try {
      if (!isSupabaseConfigured) {
        notify("המערכת עדיין לא הוגדרה לחיבור למסד הנתונים.", "error");
        return;
      }
      const { data: authData, error: authError } = await withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.");
      if(!isCurrent())return;
      if (authError) throw authError;
      const currentSession = authData?.session;
      if (!currentSession?.user?.id) {
        router.replace("/login");
        return;
      }
      authUserIdRef.current=currentSession.user.id;
      setSession(currentSession);
      const { data: workspace, error: workspaceError } = await withTimeout(resolveFleetWorkspace(supabase, currentSession.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
      if(!isCurrent())return;
      if (workspaceError) throw workspaceError;
      const currentFleet = workspace?.fleet;
      if (!currentFleet?.id) {
        router.replace("/");
        return;
      }
      setFleet(currentFleet);
      setRole(currentFleet.role || "");

      const manager = ["owner", "fleet_manager", "dispatcher"].includes(currentFleet.role);
      let driverId = null;
      if (!manager) {
        const { data: driver, error: driverError } = await withTimeout(supabase
          .from("drivers")
          .select("id")
          .eq("fleet_id", currentFleet.id)
          .eq("user_id", currentSession.user.id)
          .eq("status", "active")
          .maybeSingle(),12000,"בדיקת שיוך הנהג ארכה יותר מדי.");
        if(!isCurrent())return;
        if (driverError) throw driverError;
        driverId = driver?.id || null;
        if (!driverId) {
          setStops([]);setResults({});setReasons({});
          notify("אין נהג פעיל המשויך לחשבון הזה בצי.", "error");
          return;
        }
      }

      let shipmentQuery = supabase
        .from("shipments")
        .select("id,fleet_id,customer_name,customer_reference,delivery_reference,status,assigned_driver_id")
        .eq("fleet_id", currentFleet.id)
        .in("status", ["planned", "assigned", "in_transit", "partially_delivered", "delivery_exception"]);
      if (driverId) shipmentQuery = shipmentQuery.eq("assigned_driver_id", driverId);
      const { data: shipmentRows, error: shipmentError } = await withTimeout(shipmentQuery,15000,"טעינת המשלוחים ארכה יותר מדי.");
      if(!isCurrent())return;
      if (shipmentError) throw shipmentError;
      const shipmentIds = (shipmentRows || []).map(row => row.id);
      if (!shipmentIds.length) {
        setStops([]);
        setResults({});setReasons({});
        return;
      }

      const [{ data: stopRows, error: stopError }, { data: cargoRows, error: cargoError }] = await withTimeout(Promise.all([
        supabase.from("shipment_stops")
          .select("id,fleet_id,shipment_id,sequence_no,address,status,exception_reason")
          .eq("fleet_id", currentFleet.id)
          .in("shipment_id", shipmentIds)
          .in("status", ["pending", "in_progress"])
          .order("sequence_no"),
        supabase.from("shipment_lines")
          .select("id,shipment_id,line_no,item_code,description,unit,planned_quantity")
          .eq("fleet_id", currentFleet.id)
          .in("shipment_id", shipmentIds)
          .order("line_no")
      ]),15000,"טעינת פרטי התחנות והמטען ארכה יותר מדי.");
      if(!isCurrent())return;
      if (stopError) throw stopError;
      if (cargoError) throw cargoError;

      const stopIds = (stopRows || []).map(row => row.id);
      let stopLineRows = [];
      if (stopIds.length) {
        const { data, error } = await withTimeout(supabase.from("shipment_stop_lines")
          .select("id,fleet_id,shipment_id,stop_id,shipment_line_id,planned_quantity,delivered_quantity,accepted_quantity,damaged_quantity,rejected_quantity,returned_quantity")
          .eq("fleet_id", currentFleet.id)
          .in("stop_id", stopIds),12000,"טעינת כמויות התחנות ארכה יותר מדי.");
        if(!isCurrent())return;
        if (error) throw error;
        stopLineRows = data || [];
      }

      const shipmentMap = new Map((shipmentRows || []).map(row => [row.id, row]));
      const cargoMap = new Map((cargoRows || []).map(row => [row.id, row]));
      const lineMap = new Map();
      for (const line of stopLineRows) {
        const cargo = cargoMap.get(line.shipment_line_id);
        if (!cargo) continue;
        (lineMap.get(line.stop_id) || lineMap.set(line.stop_id, []).get(line.stop_id)).push({ ...line, cargo });
      }
      const built = (stopRows || []).map(stop => ({
        ...stop,
        shipment: shipmentMap.get(stop.shipment_id),
        lines: lineMap.get(stop.id) || []
      })).filter(stop => stop.shipment && stop.lines.length);
      if(!isCurrent())return;
      setStops(built);
      const validLineIds=new Set(built.flatMap(stop=>stop.lines.map(line=>line.id)));
      const validStopIds=new Set(built.map(stop=>stop.id));
      setReasons(old=>Object.fromEntries(Object.entries(old).filter(([id])=>validStopIds.has(id))));
      setResults(old => {
        const next = Object.fromEntries(Object.entries(old).filter(([id])=>validLineIds.has(id)));
        for (const stop of built) {
          for (const line of stop.lines) {
            if (!next[line.id]) next[line.id] = blankResult();
          }
        }
        return next;
      });
    } catch (error) {
      if(isCurrent())notify("לא ניתן לטעון את תחנות האספקה: " + (error?.message || "שגיאה לא ידועה"), "error");
    } finally {
      if(isCurrent())setLoading(false);
    }
  }, [router]);

  useEffect(() => {
    const clearPrivateState=()=>{
      authGenerationRef.current+=1;loadGenerationRef.current+=1;submitKeysRef.current.clear();
      setSession(null);setFleet(null);setRole("");setStops([]);setResults({});setReasons({});setBusyStop("");setMessage("");setMessageKind("info");setLoading(true);
    };
    const initialAuthGeneration=authGenerationRef.current;
    const {data:{subscription}}=supabase.auth.onAuthStateChange((_event,nextSession)=>{
      const nextUserId=nextSession?.user?.id||null;
      if(nextUserId&&authUserIdRef.current&&nextUserId!==authUserIdRef.current){clearPrivateState();authUserIdRef.current=nextUserId;if(typeof window!=="undefined")window.location.reload();return;}
      if(!nextSession){authUserIdRef.current=null;clearPrivateState();router.replace("/login");}
      else authUserIdRef.current=nextUserId;
    });
    loadData(initialAuthGeneration);
    return()=>{authGenerationRef.current+=1;loadGenerationRef.current+=1;subscription.unsubscribe();};
  }, [loadData,router]);

  function updateQuantity(lineId, field, value) {
    setResults(old => ({
      ...old,
      [lineId]: { ...(old[lineId] || blankResult()), [field]: value }
    }));
  }

  async function submitStop(stop) {
    if (!session?.user?.id || !fleet?.id || busyStop) return;
    const actionGeneration=authGenerationRef.current,actionUserId=authUserIdRef.current;
    const isCurrent=()=>actionGeneration===authGenerationRef.current&&actionUserId===authUserIdRef.current;
    const payload = [];
    let needsReason = false;
    for (const line of stop.lines) {
      const form = results[line.id] || blankResult();
      const values = Object.fromEntries(quantityFields.map(([key]) => [key, Number(form[key])]));
      if (quantityFields.some(([key]) => form[key] === "" || !Number.isFinite(values[key]) || values[key] < 0)) {
        notify("יש להזין כמות תקינה בכל השדות לכל פריט.", "error");
        return;
      }
      if (quantityFields.some(([key]) => Math.round(values[key] * 1000) !== values[key] * 1000)) {
        notify("הכמויות יכולות לכלול עד שלוש ספרות אחרי הנקודה.", "error");
        return;
      }
      if (values.accepted_quantity + values.returned_quantity > values.delivered_quantity) {
        notify("הכמות שאושרה יחד עם הכמות שהוחזרה לא יכולה לעלות על הכמות שנמסרה.", "error");
        return;
      }
      if (values.delivered_quantity + values.damaged_quantity + values.rejected_quantity > Number(line.planned_quantity)) {
        notify("סך הכמויות חורג מהכמות שתוכננה לפריט.", "error");
        return;
      }
      if (
        values.delivered_quantity + values.damaged_quantity + values.rejected_quantity < Number(line.planned_quantity) ||
        values.accepted_quantity + values.returned_quantity < values.delivered_quantity ||
        values.damaged_quantity > 0 || values.rejected_quantity > 0
      ) needsReason = true;
      payload.push({ stop_line_id: line.id, ...values });
    }
    const reason = String(reasons[stop.id] || "").trim();
    if (needsReason && reason.length < 3) {
      notify("נדרשת סיבה מתועדת לאספקה חלקית, פגומה, שנדחתה או שלא אושרה במלואה.", "error");
      return;
    }

    const requestFingerprint=JSON.stringify({stopId:stop.id,reason,payload});
    let pendingRequest=submitKeysRef.current.get(stop.id);
    if(!pendingRequest||pendingRequest.fingerprint!==requestFingerprint){pendingRequest={fingerprint:requestFingerprint,key:globalThis.crypto.randomUUID()};submitKeysRef.current.set(stop.id,pendingRequest);}
    setBusyStop(stop.id);
    notify("");
    try {
      const { error } = await supabase.rpc("record_shipment_stop_result", {
        p_fleet_id: fleet.id,
        p_shipment_id: stop.shipment_id,
        p_stop_id: stop.id,
        p_event_key: pendingRequest.key,
        p_results: payload,
        p_exception_reason: reason || null
      });
      if (error) throw error;
      if(!isCurrent())return;
      submitKeysRef.current.delete(stop.id);
      notify("כמויות המסירה והאישור נשמרו בהצלחה. אפשר להמשיך לתעודת המסירה.", "success");
      await loadData(actionGeneration);
    } catch (error) {
      if(isCurrent())notify("לא ניתן לשמור את תוצאות המסירה: " + (error?.message || "שגיאה לא ידועה"), "error");
    } finally {
      if(isCurrent())setBusyStop("");
    }
  }

  return (
    <main className="fleet-home" dir="rtl">
      <header className="fleet-header">
        <a href="/" className="auth-brand">
          <span><Truck size={23} /></span>
          <div><h1>TruckSafe</h1><small>ניהול צי חכם</small></div>
        </a>
        <div className="drivers-header-actions">
          <a className="nav-link" href="/shipments"><ArrowRight size={15} /> משלוחים ותעודות מסירה</a>
          <a className="nav-link" href="/"><ArrowRight size={15} /> לוח הבקרה</a>
        </div>
      </header>
      <section className="fleet-content">
        <div className="fleet-welcome">
          <div>
            <small>מסירת סחורה ואישור לקוח</small>
            <h2>כמויות מסירה ואישור</h2>
            <p>{fleet?.name || "סביבת הצי"} · {stops.length} תחנות פתוחות</p>
          </div>
          <button className="secondary-btn" type="button" onClick={loadData} disabled={loading || !!busyStop}>
            <RefreshCw size={16} /> רענון
          </button>
        </div>

        {message && <div className="auth-message" role="status" style={messageKind === "success" ? { background: "#eaf8f1", color: "#18794e" } : messageKind === "error" ? { background: "#fff0f0", color: "#9b1c1c" } : {}}>{message}</div>}
        {loading ? <div className="fleet-panel">טוען תחנות אספקה…</div> : stops.length === 0 ? (
          <div className="fleet-panel fleet-empty">אין כרגע תחנות אספקה פתוחות לדיווח.</div>
        ) : stops.map(stop => (
          <article className="fleet-panel" key={stop.id} style={{ marginBottom: 18 }}>
            <div className="shipments-section-head">
              <div>
                <h3>{stop.shipment.customer_name || "לקוח"} · תחנה {stop.sequence_no}</h3>
                <p>{stop.address} · {stop.shipment.delivery_reference || stop.shipment.customer_reference || stop.shipment.id.slice(0, 8)}</p>
              </div>
              <span className="status-pill">{stop.status === "in_progress" ? "בתהליך" : "ממתין לדיווח"}</span>
            </div>
            <div style={{ display: "grid", gap: 14 }}>
              {stop.lines.map(line => (
                <div key={line.id} style={{ borderTop: "1px solid #e5e7eb", paddingTop: 12 }}>
                  <strong>{line.cargo.description}</strong>
                  <small style={{ display: "block", color: "#64748b" }}>
                    {line.cargo.item_code ? line.cargo.item_code + " · " : ""}כמות מתוכננת: {line.planned_quantity} {line.cargo.unit}
                  </small>
                  <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit,minmax(150px,1fr))", gap: 10, marginTop: 10 }}>
                    {quantityFields.map(([key, label]) => (
                      <label key={key} style={{ display: "grid", gap: 5, fontSize: 13 }}>
                        {label} ({line.cargo.unit})
                        <input
                          type="number" min="0" step="0.001" inputMode="decimal" required
                          value={results[line.id]?.[key] ?? ""}
                          onChange={event => updateQuantity(line.id, key, event.target.value)}
                          disabled={!!busyStop}
                        />
                      </label>
                    ))}
                  </div>
                </div>
              ))}
            </div>
            <label style={{ display: "grid", gap: 6, marginTop: 14 }}>
              סיבה להפרש / פגם / דחייה / החזרה
              <textarea rows={2} maxLength={500} value={reasons[stop.id] || ""} onChange={event => setReasons(old => ({ ...old, [stop.id]: event.target.value }))} disabled={!!busyStop} />
            </label>
            <div style={{ display: "flex", justifyContent: "flex-start", marginTop: 14 }}>
              <button className="primary-btn" type="button" onClick={() => submitStop(stop)} disabled={!!busyStop || !["owner", "fleet_manager", "dispatcher", "driver"].includes(role)}>
                {busyStop === stop.id ? "שומר…" : <><CheckCircle2 size={16} /> שמירת כמויות המסירה</>}
              </button>
            </div>
          </article>
        ))}
      </section>
    </main>
  );
}
