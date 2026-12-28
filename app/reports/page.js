"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { getIsraelCalendarDate, addIsraelCalendarDays } from "../../lib/israel-date.mjs";
import { toIsraelDateKey } from "../../lib/report-date-filter.mjs";
import { serializeEnterpriseCsv } from "../../lib/enterprise-import-export.mjs";
import { buildMaintenanceCostReportRows } from "../../lib/maintenance-report-finance.mjs";
import { ArrowRight, BarChart3, Download, RefreshCw, Route, Truck, Users } from "lucide-react";

function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}
async function loadAllReportRows(buildQuery,{pageSize=500,maxRows=10000,message="טעינת הנתונים נכשלה."}={}){
  const rows=[];
  for(let offset=0;offset<maxRows;offset+=pageSize){
    const {data,error}=await withTimeout(buildQuery().range(offset,Math.min(offset+pageSize,maxRows)-1),15000,message+" הבקשה ארכה יותר מדי.");
    if(error)throw error;
    const page=data||[];
    rows.push(...page);
    if(page.length<pageSize)return rows;
  }
  const {data,error}=await withTimeout(buildQuery().range(maxRows,maxRows),15000,message+" בדיקת שלמות הנתונים ארכה יותר מדי.");
  if(error)throw error;
  if((data||[]).length)throw new Error(message+" מספר הרשומות חרג ממגבלת הטעינה הבטוחה; לא הוצג דוח חלקי.");
  return rows;
}
const durationFor = trip => trip.started_at && trip.ended_at ? Math.max(0, (new Date(trip.ended_at) - new Date(trip.started_at)) / 60000) : null;
const fmt = n => n == null ? "—" : n < 10 ? n.toFixed(1) : Math.round(n).toLocaleString("he-IL");

export default function ReportsPage() {
  const router = useRouter();
  const [loading, setLoading] = useState(true);
  const [fleetId, setFleetId] = useState(null);
  const [fleetRole, setFleetRole] = useState("");
  const [trips, setTrips] = useState([]);
  const [maintenance, setMaintenance] = useState([]);
  const [incidents, setIncidents] = useState([]);
  const [drivers, setDrivers] = useState([]);
  const [vehicles, setVehicles] = useState([]);
  const [driverFilter, setDriverFilter] = useState("all");
  const [vehicleFilter, setVehicleFilter] = useState("all");
  const [period, setPeriod] = useState("30");
  const [error, setError] = useState("");
  const authGenerationRef = useRef(0);
  const authUserIdRef = useRef(null);
  const reportRequestGenerationRef = useRef(0);

  async function loadReport(id, authGeneration = authGenerationRef.current) {
    if (!id) return false;
    const requestGeneration = ++reportRequestGenerationRef.current;
    const isCurrent = () => authGeneration === authGenerationRef.current && requestGeneration === reportRequestGenerationRef.current;
    try{
    const since = new Date();
    since.setDate(since.getDate() - 365);
    const data = await loadAllReportRows(()=>supabase.from("trips")
      .select("id,status,started_at,ended_at,driver_id,vehicle_id,origin_address,destination_address")
      .eq("fleet_id",id).gte("started_at",since.toISOString()).order("started_at",{ascending:false}).order("id",{ascending:true}),{message:"טעינת הנסיעות לדוחות נכשלה."});
    if (!isCurrent()) return false;
    const maintenanceFinancialRows = await loadAllReportRows(()=>supabase.from("vehicle_maintenance_financials")
      .select("id,maintenance_record_id,vehicle_id,cost_kind,amount,currency_code,status,created_at,maintenance_records!inner(id,vehicle_id,maintenance_type,completed_at,scheduled_at,status)")
      .eq("fleet_id",id).eq("status","active").in("cost_kind",["actual_service","direct_repair"])
      .eq("maintenance_records.status","completed").gte("maintenance_records.completed_at",since.toISOString().slice(0,10))
      .order("created_at",{ascending:false}).order("id",{ascending:true}),{message:"טעינת הוצאות התחזוקה נכשלה."});
    if (!isCurrent()) return false;
    const maintenanceRows = buildMaintenanceCostReportRows(maintenanceFinancialRows,{sinceDate:since.toISOString().slice(0,10)});
    setMaintenance(maintenanceRows);
    const incidentRows = await loadAllReportRows(()=>supabase.from("incidents")
      .select("id,vehicle_id,severity,incident_type,description,status,reported_at")
      .eq("fleet_id",id).gte("reported_at",since.toISOString()).order("reported_at",{ascending:false}).order("id",{ascending:true}),{message:"טעינת אירועי הבטיחות נכשלה."});
    if (!isCurrent()) return false;
    setIncidents(incidentRows);
    const ids = [...new Set((data || []).map(t => t.driver_id).filter(Boolean))];
    const vehicleIds = [...new Set((data || []).map(t => t.vehicle_id).filter(Boolean))];
    const [driverRows, vehicleRows] = await withTimeout(Promise.all([
      ids.length ? supabase.from("drivers").select("id,full_name").eq("fleet_id",id).in("id", ids) : Promise.resolve({ data: [],error:null }),
      vehicleIds.length ? supabase.from("vehicles").select("id,registration_number").eq("fleet_id",id).in("id", vehicleIds) : Promise.resolve({ data: [],error:null })
    ]),15000,"טעינת פרטי הנהגים והרכבים ארכה יותר מדי.");
    if (!isCurrent()) return;
    const {data:distanceRows,error:distanceError}=await withTimeout(
      supabase.rpc("get_trip_distance_summaries",{p_fleet_id:id,p_trip_ids:(data||[]).map(trip=>trip.id)}),
      15000,
      "חישוב מרחקי ה-GPS לדוחות ארך יותר מדי."
    );
    if(!isCurrent())return;
    if(distanceError){setError("לא ניתן לחשב מרחקי GPS לדוחות: "+distanceError.message);return false;}
    const distanceByTrip=new Map((distanceRows||[]).map(row=>[row.trip_id,row]));
    const rows=(data||[]).map(trip=>{
      const summary=distanceByTrip.get(trip.id);
      return {...trip,pointCount:Number(summary?.point_count||0),km:summary?.distance_km==null?null:Number(summary.distance_km),minutes:durationFor(trip)};
    });
    if (!isCurrent()) return;
    setDrivers(driverRows.data || []);
    setVehicles(vehicleRows.data || []);
    if (!isCurrent()) return;
    setTrips(rows);
    setError("");
    return true;
    }catch(error){
      if(isCurrent())setError("טעינת הדוחות נכשלה: "+(error?.message||"שגיאה"));
      return false;
    }
  }

  useEffect(() => {
    if (!isSupabaseConfigured) { setError("החיבור למסד הנתונים אינו מוגדר."); setLoading(false); return; }
    let alive = true;
    const clearPrivateState = () => {
      authGenerationRef.current += 1;
      reportRequestGenerationRef.current += 1;
      setFleetId(null); setFleetRole(""); setTrips([]); setMaintenance([]); setIncidents([]); setDrivers([]); setVehicles([]);
      setDriverFilter("all"); setVehicleFilter("all"); setError("");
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
    withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.").then(async ({ data, error: sessionError }) => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (sessionError || !data.session) { router.replace("/"); return; }
      authUserIdRef.current = data.session.user.id;
      const { data: workspace, error: workspaceError } = await withTimeout(resolveFleetWorkspace(supabase, data.session.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (workspaceError) {
        if (workspaceError.code === "AUTH_REQUIRED" || workspaceError.code === "NO_FLEET") router.replace("/");
        else setError("לא הצלחנו לאמת את הצי: " + workspaceError.message);
        setLoading(false); return;
      }
      const role = workspace.membership?.role || "unknown";
      if (!["owner", "fleet_manager"].includes(role)) {
        setFleetRole(role);
        setError("דוחות הכוללים נתוני נסיעות, עלויות תחזוקה ופרטי אירועים זמינים לבעל הצי ולמנהל הצי בלבד.");
        setLoading(false);
        return;
      }
      setFleetRole(role);
      setFleetId(workspace.fleet.id);
      await loadReport(workspace.fleet.id, initialAuthGeneration);
      if (alive && initialAuthGeneration === authGenerationRef.current) setLoading(false);
    }).catch(() => {
      if (alive && initialAuthGeneration === authGenerationRef.current) { setError("טעינת הדוחות נכשלה: "+(error?.message||"לא ניתן לאמת את ההתחברות.")); setLoading(false); }
    });
    return () => { alive = false; authGenerationRef.current += 1; reportRequestGenerationRef.current += 1; subscription.unsubscribe(); };
  }, [router]);

  const cutoffDate = addIsraelCalendarDays(getIsraelCalendarDate(), -Number(period));
  const filtered = useMemo(() => {
    return trips.filter(t => (!t.started_at || (toIsraelDateKey(t.started_at) || "") >= cutoffDate) &&
      (driverFilter === "all" || t.driver_id === driverFilter) &&
      (vehicleFilter === "all" || t.vehicle_id === vehicleFilter));
  }, [trips, period, driverFilter, vehicleFilter, cutoffDate]);
  const filteredMaintenance = maintenance.filter(r => (!r.completed_at || r.completed_at >= cutoffDate) && (vehicleFilter === "all" || r.vehicle_id === vehicleFilter));
  const filteredIncidents = incidents.filter(r => (!r.reported_at || (toIsraelDateKey(r.reported_at) || "") >= cutoffDate) && (vehicleFilter === "all" || r.vehicle_id === vehicleFilter));
  const openIncidents = filteredIncidents.filter(r => !["resolved","closed"].includes(String(r.status||"").toLowerCase()));
  const highIncidents = filteredIncidents.filter(r => ["high","critical","חמור","גבוה","קריטי"].includes(String(r.severity||"").toLowerCase()));
  const maintenanceSpend = filteredMaintenance.reduce((sum,r)=>sum+Number(r.cost||0),0);
  const maintenanceByVehicle = vehicles.map(v=>({ ...v, spend: filteredMaintenance.filter(r=>r.vehicle_id===v.id).reduce((sum,r)=>sum+Number(r.cost||0),0), jobs: filteredMaintenance.filter(r=>r.vehicle_id===v.id).length })).filter(v=>v.jobs).sort((a,b)=>b.spend-a.spend);
  const monthlySnapshot = Array.from({length:6},(_,i)=>{
    const israelToday = getIsraelCalendarDate().split("-").map(Number);
    const d = new Date(Date.UTC(israelToday[0], israelToday[1] - 1, 15, 12));
    d.setUTCMonth(d.getUTCMonth() - (5 - i));
    const key = d.getUTCFullYear() + "-" + String(d.getUTCMonth() + 1).padStart(2, "0");
    const monthTrips=trips.filter(t=>t.started_at && (toIsraelDateKey(t.started_at)||"").slice(0,7)===key && (driverFilter==="all"||t.driver_id===driverFilter) && (vehicleFilter==="all"||t.vehicle_id===vehicleFilter));
    const monthMaintenance=maintenance.filter(r=>(r.completed_at||r.scheduled_at||"").slice(0,7)===key && (vehicleFilter==="all"||r.vehicle_id===vehicleFilter));
    const monthIncidents=incidents.filter(r=>r.reported_at && (toIsraelDateKey(r.reported_at)||"").slice(0,7)===key && (vehicleFilter==="all"||r.vehicle_id===vehicleFilter));
    return {key,label:new Intl.DateTimeFormat("he-IL",{month:"short",year:"2-digit",timeZone:"Asia/Jerusalem"}).format(d),trips:monthTrips.length,km:monthTrips.reduce((sum,t)=>sum+(t.km||0),0),spend:monthMaintenance.reduce((sum,r)=>sum+Number(r.cost||0),0),incidents:monthIncidents.length};
  });
  const currentMonth = monthlySnapshot[5];
  const previousMonth = monthlySnapshot[4];
  const monthlyAlerts = [];
  if (previousMonth && currentMonth && previousMonth.spend > 0 && currentMonth.spend >= previousMonth.spend * 1.3) monthlyAlerts.push("הוצאות התחזוקה עלו בלפחות 30% לעומת החודש הקודם.");
  if (previousMonth && currentMonth && previousMonth.incidents > 0 && currentMonth.incidents >= previousMonth.incidents + 2) monthlyAlerts.push("נרשמו לפחות שני אירועים נוספים לעומת החודש הקודם.");
  const totalKm = filtered.reduce((s, t) => s + (t.km || 0), 0);
  const totalMinutes = filtered.reduce((s, t) => s + (t.minutes || 0), 0);
  const withDistance = filtered.filter(t => t.km != null).length;
  const byDriver = drivers.map(d => ({ ...d, count: filtered.filter(t => t.driver_id === d.id).length, km: filtered.filter(t => t.driver_id === d.id).reduce((s,t)=>s+(t.km||0),0) })).filter(d => d.count).sort((a,b)=>b.km-a.km);
  const byVehicle = vehicles.map(v => ({ ...v, count: filtered.filter(t => t.vehicle_id === v.id).length, km: filtered.filter(t => t.vehicle_id === v.id).reduce((s,t)=>s+(t.km||0),0) })).filter(v => v.count).sort((a,b)=>b.km-a.km);
  const date = v => v ? new Date(v).toLocaleDateString("he-IL", { timeZone: "Asia/Jerusalem" }) : "—";
  function exportCsv() {
    const headers = ["סוג רשומה", "תאריך", "תאריך סיום", "נהג", "מספר רכב", "סטטוס", "חומרה", "סוג טיפול או אירוע", "תיאור", "עלות בש״ח", "מרחק משוער בק״מ", "משך בדקות", "נקודות GPS", "מוצא", "יעד"];
    const tripRows = filtered.map(t => [
      "נסיעה", t.started_at || "", t.ended_at || "",
      drivers.find(d => d.id === t.driver_id)?.full_name || "לא צוין",
      vehicles.find(v => v.id === t.vehicle_id)?.registration_number || "לא צוין",
      t.status || "", "", "", "", "", t.km == null ? "" : t.km.toFixed(2),
      t.minutes == null ? "" : Math.round(t.minutes), t.pointCount,
      t.origin_address || "", t.destination_address || ""
    ]);
    const maintenanceRows = filteredMaintenance.map(r => [
      "תחזוקה", r.completed_at || r.scheduled_at || "", "",
      "", vehicles.find(v => v.id === r.vehicle_id)?.registration_number || "לא צוין",
      r.status || "", "", r.maintenance_type || "", r.description || "",
      r.cost == null ? "" : Number(r.cost), "", "", "", "", ""
    ]);
    const incidentRows = filteredIncidents.map(r => [
      "אירוע", r.reported_at || "", "",
      "", vehicles.find(v => v.id === r.vehicle_id)?.registration_number || "לא צוין",
      r.status || "", r.severity || "", r.incident_type || "",
      r.description || "", "", "", "", "", "", ""
    ]);
    const rows = [...tripRows, ...maintenanceRows, ...incidentRows];
    const csv = serializeEnterpriseCsv([headers, ...rows]);
    const blob = new Blob([csv], { type: "text/csv;charset=utf-8;" });
    const url = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = url;
    link.download = "trucksafe-fleet-report-" + getIsraelCalendarDate() + ".csv";
    document.body.appendChild(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  if (!loading && fleetRole && !["owner", "fleet_manager"].includes(fleetRole)) {
    return <main dir="rtl" style={{ minHeight: "100vh", padding: 24, background: "#f5f7fb", color: "#172338" }}>
      <h1>אין הרשאה לצפייה בדוחות</h1>
      <p>{error}</p>
      <button onClick={() => router.push("/")}>חזרה ללוח הבקרה</button>
    </main>;
  }

  return <main className="fleet-reports-page" dir="rtl" style={{ minHeight: "100vh", padding: 24, background: "#f5f7fb", color: "#172338" }}>
    <header style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 12, flexWrap: "wrap", marginBottom: 20 }}>
      <div><h1 style={{ margin: 0 }}>דוחות נסיעות</h1><p style={{ color: "#718096" }}>סיכום מרחקים וזמני נסיעה לפי נהג וכלי רכב</p></div>
      <div style={{ display: "flex", gap: 8 }}><button onClick={exportCsv} style={btn}><Download size={16}/> ייצוא לאקסל</button><button onClick={() => loadReport(fleetId)} style={btn}><RefreshCw size={16}/> רענון</button><button onClick={() => router.push("/")} style={btn}><ArrowRight size={16}/> לוח הבקרה</button></div>
    </header>
    {error && <p style={{ background: "#fff0f0", padding: 12, borderRadius: 10 }}>{error}</p>}
    {loading ? <p>טוען דוחות...</p> : <>
      <section style={{ ...panel, display: "flex", gap: 12, flexWrap: "wrap", alignItems: "center" }}>
        <label>תקופה <select value={period} onChange={e=>setPeriod(e.target.value)} style={field}><option value="7">7 ימים</option><option value="30">30 ימים</option><option value="90">90 ימים</option><option value="365">שנה</option></select></label>
        <label>נהג <select value={driverFilter} onChange={e=>setDriverFilter(e.target.value)} style={field}><option value="all">כל הנהגים</option>{drivers.map(d=><option key={d.id} value={d.id}>{d.full_name}</option>)}</select></label>
        <label>רכב <select value={vehicleFilter} onChange={e=>setVehicleFilter(e.target.value)} style={field}><option value="all">כל כלי הרכב</option>{vehicles.map(v=><option key={v.id} value={v.id}>{v.registration_number}</option>)}</select></label>
      </section>
      <section style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit,minmax(160px,1fr))", gap: 12, marginBottom: 14 }}>
        <Stat icon={<Route/>} title="נסיעות בתקופה" value={filtered.length}/>
        <Stat icon={<BarChart3/>} title="מרחק GPS מצטבר משוער" value={fmt(totalKm) + " ק״מ"}/>
        <Stat icon={<Truck/>} title="זמן נסיעה מצטבר" value={Math.floor(totalMinutes/60) + " ש׳ " + Math.round(totalMinutes%60) + " ד׳"}/>
        <Stat icon={<Users/>} title="נסיעות עם GPS מספיק" value={withDistance}/>
        <Stat icon={<BarChart3/>} title="הוצאות תחזוקה בפועל בתקופה" value={maintenanceSpend.toLocaleString("he-IL")+" ₪"}/>
        <Stat icon={<Truck/>} title="אירועים פתוחים" value={openIncidents.length}/>
        <Stat icon={<Users/>} title="אירועים בחומרה גבוהה" value={highIncidents.length}/>
      </section>
      <section style={panel}>
        <h3 style={{marginTop:0}}>תמונת מצב חודשית – 6 חודשים אחרונים</h3>
        <p style={{fontSize:13,color:"#718096"}}>נסיעות מתחשבות בסינון הנהג והרכב; תחזוקה ואירועים מתחשבים בסינון הרכב.</p>
        <p style={{fontSize:12,color:"#718096"}}>הוצאות התחזוקה מבוססות על רשומות כספיות פעילות של טיפול שבוצע או תיקון ישיר בלבד. עתודות מתוכננות, היסטוריה לא מסווגת ורישומים שבוטלו אינם נכללים. זהו נתון תפעולי, לא רווח חשבונאי מלא.</p>
        <div style={{overflowX:"auto"}}>
          <table style={{width:"100%",borderCollapse:"collapse",textAlign:"right",fontSize:14}}>
            <thead><tr>{["חודש","נסיעות","מרחק משוער","הוצאות תחזוקה","אירועים"].map(h=><th key={h} style={{padding:"10px 6px",borderBottom:"1px solid #edf0f5"}}>{h}</th>)}</tr></thead>
            <tbody>{monthlySnapshot.map(m=><tr key={m.key}>{[m.label,m.trips,fmt(m.km)+" ק״מ",m.spend.toLocaleString("he-IL")+" ₪",m.incidents].map((v,i)=><td key={i} style={{padding:"11px 6px",borderBottom:"1px solid #edf0f5"}}>{v}</td>)}</tr>)}</tbody>
          </table>
        </div>
      </section>
      <section style={panel}>
        <h3 style={{marginTop:0}}>התראות מגמה חודשית</h3>
        {monthlyAlerts.length ? monthlyAlerts.map((message,i)=><div key={i} style={{padding:12,marginTop:8,borderRadius:10,background:"#fff7e6",color:"#8a5700"}}>{message}</div>) : <p style={{marginBottom:0,color:"#718096"}}>לא זוהתה עלייה לפי ספי ההתראה הנוכחיים. ההשוואה היא לחודש הקודם ואינה מחליפה בדיקה של הנתונים.</p>}
      </section>
      <section style={panel}>
        <h3 style={{marginTop:0}}>ביצועים לפי נהג</h3>
        {byDriver.length ? byDriver.map(d=><div key={d.id} style={line}><b>{d.full_name}</b><span>{d.count} נסיעות · {fmt(d.km)} ק״מ</span></div>) : <p>אין נתונים לתקופה שנבחרה.</p>}
      </section>
      <section style={panel}>
        <h3 style={{marginTop:0}}>ביצועים לפי רכב</h3>
        {byVehicle.length ? byVehicle.map(v=><div key={v.id} style={line}><b>{v.registration_number}</b><span>{v.count} נסיעות · {fmt(v.km)} ק״מ</span></div>) : <p>אין נתונים לתקופה שנבחרה.</p>}
      </section>
      <section style={panel}>
        <h3 style={{marginTop:0}}>הוצאות תחזוקה לפי רכב</h3>
        {maintenanceByVehicle.length ? maintenanceByVehicle.map(v=><div key={v.id} style={line}><b>{v.registration_number}</b><span>{v.jobs} טיפולים · {v.spend.toLocaleString("he-IL")} ₪</span></div>) : <p>אין הוצאות תחזוקה שהושלמו בתקופה ובסינון שנבחרו.</p>}
      </section>
      <section style={panel}>
        <h3 style={{marginTop:0}}>אירועים ודיווחים</h3>
        {filteredIncidents.length ? filteredIncidents.map(r=><div key={r.id} style={line}><div><b>{r.incident_type || "אירוע"} · {vehicles.find(v=>v.id===r.vehicle_id)?.registration_number || "רכב לא ידוע"}</b><div style={{fontSize:13,color:"#718096"}}>{date(r.reported_at)} · {r.severity || "חומרה לא צוינה"} · {r.status || "סטטוס לא צוין"}</div>{r.description ? <div style={{fontSize:13,marginTop:4}}>{r.description}</div> : null}</div><span>{["resolved","closed"].includes(String(r.status||"").toLowerCase()) ? "טופל" : "דורש מעקב"}</span></div>) : <p>אין אירועים בתקופה ובסינון שנבחרו.</p>}
      </section>
      <section style={panel}>
        <h3 style={{marginTop:0}}>פירוט נסיעות</h3>
        {filtered.length ? filtered.map(t=><div key={t.id} style={line}><div><b>{drivers.find(d=>d.id===t.driver_id)?.full_name || "נהג לא ידוע"} · {vehicles.find(v=>v.id===t.vehicle_id)?.registration_number || "רכב לא ידוע"}</b><div style={{fontSize:13,color:"#718096"}}>{date(t.started_at)} · {t.status==="completed"?"הושלמה":t.status==="active"?"פעילה":t.status}</div></div><span>{t.km==null?"אין מספיק נקודות GPS":fmt(t.km)+" ק״מ"} · {t.minutes==null?"—":Math.round(t.minutes)+" דקות"}</span></div>) : <p>אין נסיעות מתאימות לסינון.</p>}
      </section>
      <p style={{fontSize:12,color:"#718096"}}>המרחק מחושב לפי נקודות GPS באמצעות קו אווירי בין נקודות, ולא לפי כבישים או מד-אוץ. זהו אומדן בלבד ועלול להיות מושפע מפערי מעקב או מקפיצות GPS; אין להשתמש בו כמרחק חשבונאי או משפטי. הנתונים מוגבלים ל־500 נסיעות אחרונות בשנה האחרונה.</p>
    </>}
  </main>;
}
function Stat({icon,title,value}) { return <article style={{...panel,margin:0}}><div style={{color:"#3867e8"}}>{icon}</div><div style={{fontSize:13,color:"#718096",marginTop:8}}>{title}</div><strong style={{fontSize:22}}>{value}</strong></article>; }
const panel={background:"white",borderRadius:14,padding:18,marginBottom:14,boxShadow:"0 4px 20px #17233810"};
const btn={display:"inline-flex",alignItems:"center",gap:7,border:"1px solid #e1e7f0",background:"white",padding:"9px 12px",borderRadius:10,cursor:"pointer",color:"#172338"};
const field={display:"block",marginTop:5,padding:9,border:"1px solid #dce3ee",borderRadius:8,background:"white",minWidth:130};
const line={display:"flex",justifyContent:"space-between",gap:12,flexWrap:"wrap",padding:"12px 0",borderTop:"1px solid #edf0f5"};
