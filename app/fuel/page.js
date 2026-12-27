"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { Truck, ArrowRight, Fuel, Plus, RefreshCw, Gauge } from "lucide-react";

const localDateTime=()=>{const d=new Date();d.setMinutes(d.getMinutes()-d.getTimezoneOffset());return d.toISOString().slice(0,16);};
const blank=()=>({vehicle_id:"",driver_id:"",occurred_at:localDateTime(),odometer_km:"",liters:"",price_per_liter:"",fuel_type:"diesel",tank_fill_status:"",station_name:"",notes:""});
const managers=["owner","fleet_manager"];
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
const money=n=>Number(n||0).toLocaleString("he-IL",{style:"currency",currency:"ILS"});
export default function FuelPage(){
 const router=useRouter(); const [fleet,setFleet]=useState(null),[vehicles,setVehicles]=useState([]),[drivers,setDrivers]=useState([]),[rows,setRows]=useState([]),[fuelEfficiency,setFuelEfficiency]=useState([]),[form,setForm]=useState(blank),[loading,setLoading]=useState(true),[saving,setSaving]=useState(false),[show,setShow]=useState(false),[message,setMessage]=useState(""),[hasMoreFuel,setHasMoreFuel]=useState(false),[loadingMoreFuel,setLoadingMoreFuel]=useState(false);
 const authUserIdRef=useRef(null),authGenerationRef=useRef(0),loadGenerationRef=useRef(0),savingRef=useRef(null),requestKeyRef=useRef(null),fuelOffsetRef=useRef(0),fuelSnapshotAtRef=useRef(null),loadMoreInFlightRef=useRef(null);
 const canManage=managers.includes(fleet?.role);
 const load=useCallback(async(id,authGeneration=authGenerationRef.current)=>{
  const requestGeneration=++loadGenerationRef.current,snapshotAt=new Date().toISOString();
  const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadGenerationRef.current;
  const [v,d,f,efficiency]=await withTimeout(Promise.all([
   loadAllRows(()=>supabase.from("vehicles").select("id,registration_number,make,model").eq("fleet_id",id).order("registration_number").order("id"),{message:"טעינת כלי הרכב נכשלה."}),
   loadAllRows(()=>supabase.from("drivers").select("id,full_name").eq("fleet_id",id).order("full_name").order("id"),{message:"טעינת הנהגים נכשלה."}),
   supabase.from("fuel_entries").select("id,vehicle_id,driver_id,occurred_at,odometer_km,liters,price_per_liter,total_amount,fuel_type,tank_fill_status,station_name,notes,created_at").eq("fleet_id",id).lte("created_at",snapshotAt).order("occurred_at",{ascending:false}).order("id").range(0,249),
   loadAllRows(()=>supabase.from("vehicle_fuel_efficiency").select("closing_full_fill_id,vehicle_id,fuel_type,period_start_at,period_end_at,distance_km,fill_count,consumed_liters,fuel_cost_ils,liters_per_100km,fuel_cost_per_km_ils,unclassified_fill_count,out_of_range_odometer_count,data_quality").eq("fleet_id",id).order("period_end_at",{ascending:false}).order("closing_full_fill_id"),{message:"טעינת חישובי צריכת הדלק נכשלה."})
  ]),60000,"טעינת ספר הדלק ארכה יותר מדי. בדוק את החיבור ונסה לרענן.");
  if(!isCurrent())return;
  loadMoreInFlightRef.current=null;setLoadingMoreFuel(false);
  if(v.error||d.error||f.error||efficiency.error)throw new Error(v.error?.message||d.error?.message||f.error?.message||efficiency.error?.message);
  setVehicles(v.data||[]);setDrivers(d.data||[]);setRows(f.data||[]);setFuelEfficiency(efficiency.data||[]);fuelOffsetRef.current=(f.data||[]).length;setHasMoreFuel((f.data||[]).length===250);fuelSnapshotAtRef.current=snapshotAt;
 },[]);
 useEffect(()=>{let alive=true;const clearPrivateState=()=>{authGenerationRef.current+=1;loadGenerationRef.current+=1;setFleet(null);setVehicles([]);setDrivers([]);setRows([]);setFuelEfficiency([]);setForm(blank());setShow(false);setSaving(false);setHasMoreFuel(false);setLoadingMoreFuel(false);fuelOffsetRef.current=0;fuelSnapshotAtRef.current=null;loadMoreInFlightRef.current=null;savingRef.current=null;requestKeyRef.current=null;setMessage("");setLoading(true);};const initialAuthGeneration=authGenerationRef.current;(async()=>{try{if(!isSupabaseConfigured)throw new Error("חיבור Supabase לא מוגדר");const {data:{session},error}=await withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.");if(!alive||initialAuthGeneration!==authGenerationRef.current)return;if(error||!session){router.replace("/");return;}authUserIdRef.current=session.user.id;const {data,error:workspaceError}=await withTimeout(resolveFleetWorkspace(supabase,session.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");if(!alive||initialAuthGeneration!==authGenerationRef.current)return;if(workspaceError)throw new Error(workspaceError.message||workspaceError.code);setFleet(data.fleet);if(!managers.includes(data.fleet.role)){setMessage("המסך מוגבל לבעלים ולמנהל צי. אין גישה לרישומי הדלק.");setLoading(false);return;}await load(data.fleet.id,initialAuthGeneration);if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);}catch(e){if(alive&&initialAuthGeneration===authGenerationRef.current){setMessage("טעינת רישומי הדלק נכשלה: "+(e?.message||"שגיאה"));setLoading(false);}}})();const {data:{subscription}}=supabase.auth.onAuthStateChange((_event,session)=>{if(!session){authUserIdRef.current=null;clearPrivateState();router.replace("/");return;}if(authUserIdRef.current&&session.user.id!==authUserIdRef.current){clearPrivateState();authUserIdRef.current=session.user.id;if(typeof window!=="undefined")window.location.replace("/");}else if(session.user.id)authUserIdRef.current=session.user.id;});return()=>{alive=false;authGenerationRef.current+=1;loadGenerationRef.current+=1;subscription.unsubscribe();};},[router,load]);
 async function save(e){
  e.preventDefault();
  const authGeneration=authGenerationRef.current,requestingUserId=authUserIdRef.current,fleetId=fleet?.id;
  const isCurrent=()=>authGeneration===authGenerationRef.current&&requestingUserId===authUserIdRef.current&&fleetId===fleet?.id;
  if(!fleet||!canManage||!isCurrent()||saving||savingRef.current)return;
  const selected=vehicles.find(v=>v.id===form.vehicle_id);
  if(!selected){setMessage("בחר רכב מתוך הצי הפעיל.");return;}
  if(form.driver_id&&!drivers.some(d=>d.id===form.driver_id)){setMessage("הנהג אינו שייך לצי הפעיל.");return;}
  const liters=Number(form.liters),price=Number(form.price_per_liter),odo=Number(form.odometer_km);
  if(["diesel","gasoline"].includes(form.fuel_type)&&!["full","partial"].includes(form.tank_fill_status)){setMessage("יש לסמן אם מכל הדלק מולא במלואו או באופן חלקי.");return;}
  if(!Number.isFinite(liters)||liters<=0||liters>2000||!Number.isFinite(price)||price<0||price>100||!Number.isFinite(odo)||odo<0){setMessage("בדוק ליטרים (0–2000), מחיר לליטר (0–100) וקילומטראז׳ שאינם שליליים.");return;}
  if(!form.occurred_at||new Date(form.occurred_at).toString()==="Invalid Date"){setMessage("תאריך תדלוק לא תקין.");return;}
  const payload={fleet_id:fleetId,vehicle_id:selected.id,driver_id:form.driver_id||null,occurred_at:new Date(form.occurred_at).toISOString(),odometer_km:odo,liters,price_per_liter:price,fuel_type:form.fuel_type,tank_fill_status:["diesel","gasoline"].includes(form.fuel_type)?form.tank_fill_status:null,station_name:form.station_name.trim()||null,notes:form.notes.trim()||null};
  const requestPayload=JSON.stringify(payload),storageKey="trucksafe:fuel-entry:"+fleetId+":"+requestingUserId;
  const lockToken={};savingRef.current=lockToken;setSaving(true);setMessage("");
  try{
   let storedAttempt=requestKeyRef.current;
   if(!storedAttempt){
    try{
     const parsed=JSON.parse(window.sessionStorage.getItem(storageKey)||"null");
     if(parsed&&typeof parsed.id==="string"&&typeof parsed.payload==="string")storedAttempt=parsed;
    }catch{}
   }
   if(storedAttempt&&storedAttempt.payload!==requestPayload){
    const ageMs=Date.now()-Number(storedAttempt.createdAt||0);
    const {data:previous,error:lookupError}=await withTimeout(
     supabase.from("fuel_entries").select("id").eq("id",storedAttempt.id).eq("fleet_id",fleetId).maybeSingle(),
     10000,"בדיקת תדלוק קודם ארכה יותר מדי."
    );
    if(!isCurrent())return;
    if(lookupError){
     setMessage("לא ניתן לוודא אם התדלוק הקודם נשמר. בדוק שוב לפני שינוי פרטים או ניסיון נוסף.");return;
    }
    if(previous){
     requestKeyRef.current=null;try{window.sessionStorage.removeItem(storageKey);}catch{}
     setMessage("התדלוק מהניסיון הקודם כבר נשמר. בדוק את הרשימה ולחץ שוב כדי לשמור את הפרטים החדשים.");return;
    }
    if(ageMs<120000){
     setMessage("תדלוק קודם עדיין עשוי להישמר. המתן מעט ובדוק לפני שינוי פרטים או ניסיון נוסף.");return;
    }
    requestKeyRef.current=null;storedAttempt=null;try{window.sessionStorage.removeItem(storageKey);}catch{}
   }
   const matchingAttempt=storedAttempt?.payload===requestPayload?storedAttempt:null;
   const attempt=matchingAttempt||{id:globalThis.crypto.randomUUID(),payload:requestPayload,createdAt:Date.now()};
   requestKeyRef.current=attempt;
   try{window.sessionStorage.setItem(storageKey,JSON.stringify(attempt));}catch{}
   const {error}=await withTimeout(
    supabase.from("fuel_entries").insert({...payload,id:attempt.id}),
    15000,
    "שמירת רישום הדלק ארכה יותר מדי. ניתן לנסות שוב בבטחה; מזהה הבקשה נשמר כדי למנוע כפילות."
   );
   if(!isCurrent())return;
   if(error){
    if(error.code==="23505"){
     const {data:existing,error:lookupError}=await withTimeout(
      supabase.from("fuel_entries").select("fleet_id,vehicle_id,driver_id,occurred_at,odometer_km,liters,price_per_liter,fuel_type,tank_fill_status,station_name,notes").eq("fleet_id",fleetId).eq("id",attempt.id).maybeSingle(),
      10000,"אימות שמירת התדלוק ארך יותר מדי."
     );
     if(!isCurrent())return;
     const matches=existing&&existing.fleet_id===payload.fleet_id&&existing.vehicle_id===payload.vehicle_id&&existing.driver_id===payload.driver_id&&Date.parse(existing.occurred_at)===Date.parse(payload.occurred_at)&&Number(existing.odometer_km)===payload.odometer_km&&Number(existing.liters)===payload.liters&&Number(existing.price_per_liter)===payload.price_per_liter&&existing.fuel_type===payload.fuel_type&&existing.tank_fill_status===payload.tank_fill_status&&existing.station_name===payload.station_name&&existing.notes===payload.notes;
     if(lookupError||!matches){
      if(!lookupError){requestKeyRef.current=null;try{window.sessionStorage.removeItem(storageKey);}catch{}}
      setMessage("לא ניתן לאמת את תוצאת שמירת התדלוק. מזהה הבקשה נשמר; נסה שוב עם אותם פרטים או רענן ובדוק.");return;
     }
    }else{
     const definitive=typeof error.code==="string"&&/^(22|23|42|42501)/.test(error.code);
     if(definitive){requestKeyRef.current=null;try{window.sessionStorage.removeItem(storageKey);}catch{}}
     throw error;
    }
   }
   if(!isCurrent())return;
   requestKeyRef.current=null;try{window.sessionStorage.removeItem(storageKey);}catch{}
   setForm({...blank(),vehicle_id:selected.id});setShow(false);
   try{await load(fleetId,authGeneration);if(isCurrent())setMessage("הרישום נשמר והרשימה עודכנה.");}
   catch(e){if(isCurrent())setMessage("הרישום נשמר, אך רענון הרשימה נכשל. לחץ על רענון.");}
  }catch(e){
   if(isCurrent())setMessage("שמירה נכשלה: "+(e?.message||"שגיאה"));
  }finally{
   if(savingRef.current===lockToken)savingRef.current=null;
   if(isCurrent())setSaving(false);
  }
 }
 async function refresh(){if(!fleet?.id)return;const generation=authGenerationRef.current,userId=authUserIdRef.current;const isCurrent=()=>generation===authGenerationRef.current&&userId===authUserIdRef.current;try{await load(fleet.id,generation);if(isCurrent())setMessage("הרשימה עודכנה.");}catch(e){if(isCurrent())setMessage("רענון נכשל: "+(e?.message||"שגיאה"));}}
 async function loadMoreFuel(){
  const generation=authGenerationRef.current,userId=authUserIdRef.current,fleetId=fleet?.id,pageGeneration=loadGenerationRef.current;
  const isCurrent=()=>generation===authGenerationRef.current&&pageGeneration===loadGenerationRef.current&&userId===authUserIdRef.current&&fleetId===fleet?.id;
  if(!fleetId||!canManage||!hasMoreFuel||loadingMoreFuel||loadMoreInFlightRef.current)return;
  const token={};loadMoreInFlightRef.current=token;setLoadingMoreFuel(true);
  try{
   const offset=fuelOffsetRef.current;
   const {data,error}=await withTimeout(
    supabase.from("fuel_entries").select("id,vehicle_id,driver_id,occurred_at,odometer_km,liters,price_per_liter,total_amount,fuel_type,tank_fill_status,station_name,notes,created_at")
     .eq("fleet_id",fleetId).lte("created_at",fuelSnapshotAtRef.current).order("occurred_at",{ascending:false}).order("id").range(offset,offset+249),
    20000,"טעינת תדלוקים נוספים ארכה יותר מדי."
   );
   if(!isCurrent())return;
   if(error)throw error;
   const nextRows=data||[];
   setRows(current=>[...current,...nextRows]);
   fuelOffsetRef.current=offset+nextRows.length;
   setHasMoreFuel(nextRows.length===250);
  }catch(error){if(isCurrent())setMessage("טעינת תדלוקים נוספים נכשלה: "+(error?.message||"שגיאה"));}
  finally{if(loadMoreInFlightRef.current===token)loadMoreInFlightRef.current=null;if(isCurrent())setLoadingMoreFuel(false);}
 }
 const totalLiters=rows.reduce((s,r)=>s+Number(r.liters||0),0),totalCost=rows.reduce((s,r)=>s+Number(r.total_amount||0),0);
 if(loading)return <main className="auth-wrap"><section className="auth-card">טוען ספר דלק…</section></main>;
 return <main className="fleet-home maintenance-page" dir="rtl"><header className="fleet-header"><div className="auth-brand"><span><Fuel size={24}/></span><div><h1>TruckSafe</h1><small>ניהול דלק ואנרגיה</small></div></div><a className="nav-link" href="/"><ArrowRight size={16}/> חזרה ללוח הבקרה</a></header><section className="fleet-content"><div className="fleet-welcome"><div><small>צי: {fleet?.name||"הצי הפעיל"}</small><h2>ספר דלק ואנרגיה</h2><p>רישומים פיננסיים מוגבלים לבעלים ולמנהל צי.</p></div>{canManage&&<button className="primary-btn" onClick={()=>{setForm({...blank(),vehicle_id:vehicles[0]?.id||""});setShow(x=>!x);}} disabled={!vehicles.length}><Plus size={16}/> רישום תדלוק</button>}</div>{message&&<div className="notice" role="status">{message}</div>}{!canManage&&<div className="notice">הגישה נדחתה לפי תפקיד. רישומי הדלק אינם מוצגים.</div>}{canManage&&<><div className="fleet-stats"><article><Fuel/><strong>{rows.length}</strong><span>רישומים שנטענו</span></article><article><Truck/><strong>{totalLiters.toLocaleString("he-IL",{maximumFractionDigits:2})}</strong><span>ליטרים / יחידות שנרשמו</span></article><article><Fuel/><strong>{money(totalCost)}</strong><span>עלות כוללת של הרשומות המוצגות</span></article><article><RefreshCw/><strong>{vehicles.length}</strong><span>כלי רכב בצי</span></article></div><section className="fleet-panel" style={{marginTop:18}}><div className="fleet-panel-head"><div><h3>צריכת דלק בפועל – שיטת מלא למלא</h3><p>החישוב מתבצע בין שני תדלוקים שסומנו כמילוי מלא, וכולל את כל התדלוקים שביניהם ואת התדלוק המלא שסוגר את התקופה.</p></div><Gauge size={22}/></div>{fuelEfficiency.length===0?<div className="fleet-empty">עדיין אין שתי נקודות מילוי מלא מסווגות לאותו רכב וסוג דלק. לאחר רישום שני מילויים מלאים יוצגו כאן צריכה ל־100 ק״מ ועלות דלק לק״מ.</div>:<div className="vehicle-list">{fuelEfficiency.slice(0,500).map(period=>{const vehicle=vehicles.find(v=>v.id===period.vehicle_id);const verified=period.data_quality==="verified";return <div className="vehicle-row" key={period.closing_full_fill_id}><Gauge size={19}/><div><b>{vehicle?.registration_number||"רכב"} · {period.fuel_type==="diesel"?"סולר":"בנזין"}</b><small>{new Date(period.period_start_at).toLocaleDateString("he-IL")} – {new Date(period.period_end_at).toLocaleDateString("he-IL")} · {Number(period.distance_km||0).toLocaleString("he-IL")} ק״מ · {period.fill_count} תדלוקים</small><small>{Number(period.consumed_liters||0).toLocaleString("he-IL")} ליטר · {money(period.fuel_cost_ils)} · {verified?"נתונים מסווגים":period.data_quality==="needs_review"?"נדרשת בדיקת תדלוקים היסטוריים":period.data_quality==="empty_interval"?"אין תדלוקים בטווח המדידה":"נתוני זמן או מד אוץ דורשים בדיקה"}</small>{verified&&<small><b>{Number(period.liters_per_100km).toLocaleString("he-IL")} ל׳ / 100 ק״מ · {money(period.fuel_cost_per_km_ils)} לק״מ</b></small>}</div></div>})}</div>}<p className="fleet-foot">רישומים היסטוריים שלא סומנו כמילוי מלא או חלקי לא משמשים לחישוב מאומת. לא מנחשים בדיעבד אם המכל היה מלא.</p></section>{show&&<form className="form-card" onSubmit={save}><h3>רישום חדש</h3><div className="driver-form-grid"><label>רכב<select required value={form.vehicle_id} onChange={e=>setForm({...form,vehicle_id:e.target.value})}><option value="">בחר רכב</option>{vehicles.map(v=><option key={v.id} value={v.id}>{v.registration_number} · {[v.make,v.model].filter(Boolean).join(" ")}</option>)}</select></label><label>נהג (רשות)<select value={form.driver_id} onChange={e=>setForm({...form,driver_id:e.target.value})}><option value="">לא משויך</option>{drivers.map(d=><option key={d.id} value={d.id}>{d.full_name}</option>)}</select></label><label>תאריך ושעה<input required type="datetime-local" value={form.occurred_at} onChange={e=>setForm({...form,occurred_at:e.target.value})}/></label><label>סוג אנרגיה<select value={form.fuel_type} onChange={e=>setForm({...form,fuel_type:e.target.value,tank_fill_status:""})}><option value="diesel">סולר</option><option value="gasoline">בנזין</option><option value="adblue">AdBlue</option><option value="electric">חשמל</option><option value="other">אחר</option></select></label>{["diesel","gasoline"].includes(form.fuel_type)&&<label>מצב המכל<select required value={form.tank_fill_status} onChange={e=>setForm({...form,tank_fill_status:e.target.value})}><option value="">בחר מצב תדלוק</option><option value="full">מילוי מלא – המכל מלא</option><option value="partial">תדלוק חלקי</option></select></label>}<label>קילומטראז׳<input required type="number" min="0" step="0.1" value={form.odometer_km} onChange={e=>setForm({...form,odometer_km:e.target.value})}/></label><label>כמות (ליטר / יחידות)<input required type="number" min="0.001" max="2000" step="0.001" value={form.liters} onChange={e=>setForm({...form,liters:e.target.value})}/></label><label>מחיר ליחידה (₪)<input required type="number" min="0" max="100" step="0.001" value={form.price_per_liter} onChange={e=>setForm({...form,price_per_liter:e.target.value})}/></label><label>תחנה / ספק<input maxLength="160" value={form.station_name} onChange={e=>setForm({...form,station_name:e.target.value})}/></label></div><label style={{display:"grid",gap:7,marginTop:12}}>הערות<textarea maxLength="1000" rows="3" value={form.notes} onChange={e=>setForm({...form,notes:e.target.value})}/></label><p>סה״כ מחושב אוטומטית במסד הנתונים: {form.liters&&form.price_per_liter?money(Number(form.liters)*Number(form.price_per_liter)):"—"}</p><div className="driver-form-actions"><button className="primary-btn" disabled={saving}>{saving?"שומר…":"שמירת רישום"}</button><button type="button" className="secondary-btn" onClick={()=>setShow(false)} disabled={saving}>ביטול</button></div></form>}<section className="fleet-panel" style={{marginTop:18}}><div className="fleet-panel-head"><div><h3>רישומים אחרונים</h3><p>מוצגים מהחדשים לישנים. ניתן לטעון את כל ההיסטוריה במנות של 250.</p></div><button className="nav-link" onClick={refresh}>רענון</button></div>{rows.length===0?<div className="fleet-empty">אין עדיין רישומי דלק.</div>:<div className="vehicle-list">{rows.map(r=>{const v=vehicles.find(x=>x.id===r.vehicle_id),d=drivers.find(x=>x.id===r.driver_id);return <div className="vehicle-row" key={r.id}><Fuel size={19}/><div><b>{v?.registration_number||"רכב"} · {r.fuel_type==="diesel"?"סולר":r.fuel_type==="gasoline"?"בנזין":r.fuel_type==="adblue"?"AdBlue":r.fuel_type==="electric"?"חשמל":"אחר"}</b><small>{new Date(r.occurred_at).toLocaleString("he-IL",{timeZone:"Asia/Jerusalem"})} · {d?.full_name||"נהג לא משויך"} · {Number(r.odometer_km).toLocaleString("he-IL")} ק״מ · {r.station_name||"ספק לא צוין"}</small><small>{Number(r.liters).toLocaleString("he-IL")} יח׳ × {money(r.price_per_liter)} · {r.tank_fill_status==="full"?"מילוי מלא":r.tank_fill_status==="partial"?"תדלוק חלקי":"סיווג מכל לא ידוע"} · {r.notes||""}</small></div><strong>{money(r.total_amount)}</strong></div>})}</div>}{hasMoreFuel&&<div className="driver-form-actions"><button type="button" className="secondary-btn" onClick={loadMoreFuel} disabled={loadingMoreFuel}>{loadingMoreFuel?"טוען תדלוקים נוספים…":"טען 250 תדלוקים נוספים"}</button></div>}</section><p className="fleet-foot">העלאת קבלות, עריכה ומחיקה לא הופעלו בשלב זה; לא נשמרים קבצים או פרטי תשלום. דוחות הצריכה מציגים עד 500 תקופות אחרונות.</p></>}</section></main>;
}
