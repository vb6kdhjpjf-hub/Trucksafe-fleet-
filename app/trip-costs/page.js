"use client";

import { useCallback,useEffect,useMemo,useRef,useState } from "react";
import { useRouter } from "next/navigation";
import { supabase,isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { ArrowRight,RefreshCw,Plus,Route,Wallet,Calculator,CheckCircle2,AlertCircle } from "lucide-react";

const categories=[["fuel","דלק"],["toll","אגרות כביש"],["parking","חניה"],["maintenance","תחזוקה"],["driver","הוצאות נהג"],["other","אחר"]];
const blank=()=>({trip_id:"",category:"fuel",amount:"",description:"",direct_shipment_id:"",direct_reason:""});
const money=value=>new Intl.NumberFormat("he-IL",{style:"currency",currency:"ILS",maximumFractionDigits:2}).format(Number(value)||0);
const km=value=>new Intl.NumberFormat("he-IL",{maximumFractionDigits:3}).format(Number(value)||0);
function allocationErrorMessage(message){
 const value=String(message||"");
 if(value.includes("GPS segment crosses a customer-stop boundary"))return "נקודת GPS חצתה את זמן סיום אחת מתחנות הלקוח. כדי לא לשייך קילומטרים ללקוח הלא נכון, החלוקה האוטומטית נעצרה. ההוצאה נשארה ממתינה לבדיקה ידנית.";
 if(value.includes("GPS coverage is incomplete"))return "כיסוי ה־GPS אינו רציף מספיק. ההוצאה נשארה ממתינה לחלוקה ידנית.";
 if(value.includes("blocked for partial deliveries"))return "נרשמה מסירה חלקית. יש לאמת את יתרת המטען לפני חלוקת העלות.";
 if(value.includes("Cargo weight is missing"))return "חסר משקל מתוכנן לאחד מפריטי המטען. יש להשלים משקלים לפני החלוקה.";
 if(value.includes("Every linked customer delivery must contain"))return "לאחד מיעדי הלקוח אין פריטי מטען משויכים. יש להשלים את פרטי המשלוח לפני החלוקה.";
 return value||"שגיאה לא ידועה";
}

const managers=["owner","fleet_manager"];
function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}
async function loadAllRows(buildQuery,message){
 const rows=[];
 try{
  for(let offset=0;offset<10000;offset+=500){
   const {data,error}=await withTimeout(buildQuery().range(offset,Math.min(offset+500,10000)-1),15000,message+" הבקשה ארכה יותר מדי.");
   if(error)return {data:null,error};
   const page=data||[];rows.push(...page);
   if(page.length<500)return {data:rows,error:null};
  }
  const {data,error}=await withTimeout(buildQuery().range(10000,10000),15000,message+" בדיקת שלמות הנתונים ארכה יותר מדי.");
  if(error)return {data:null,error};
  if((data||[]).length)return {data:null,error:{message:message+" מספר הרשומות חרג ממגבלת הטעינה הבטוחה; לא הוצגו נתונים חלקיים."}};
  return {data:rows,error:null};
 }catch(error){return {data:null,error:{message:error?.message||message}};}
}

export default function TripCostsPage(){
 const router=useRouter();
 const [fleet,setFleet]=useState(null),[trips,setTrips]=useState([]),[entries,setEntries]=useState([]),[allocations,setAllocations]=useState([]),[customers,setCustomers]=useState([]);
 const [form,setForm]=useState(blank),[showForm,setShowForm]=useState(false),[loading,setLoading]=useState(true),[saving,setSaving]=useState(false),[allocating,setAllocating]=useState(""),[message,setMessage]=useState(""),[error,setError]=useState("");
 const authUserIdRef=useRef(null),requestKeyRef=useRef(null),authGenerationRef=useRef(0),loadGenerationRef=useRef(0);
 const canManage=managers.includes(fleet?.role);
 const tripById=useMemo(()=>new Map(trips.map(t=>[t.id,t])),[trips]);
 const customerById=useMemo(()=>new Map(customers.map(c=>[c.id,c.display_name])),[customers]);
 const selectedTripShipments=useMemo(()=>tripById.get(form.trip_id)?.shipments||[],[tripById,form.trip_id]);
 const shipmentById=useMemo(()=>new Map(trips.flatMap(t=>(t.shipments||[]).map(shipment=>[shipment.id,shipment]))),[trips]);
 const load=useCallback(async (fleetId,authGeneration=authGenerationRef.current)=>{
  const requestGeneration=++loadGenerationRef.current;
  const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadGenerationRef.current;
  const [tripResult,costResult,allocationResult,customerResult,vehicleResult,driverResult,stopResult,assignmentResult,shipmentResult]=await withTimeout(Promise.all([
   loadAllRows(()=>supabase.from("trips").select("id,status,started_at,ended_at,origin_address,destination_address,daily_work_plan_id,vehicle_id,driver_id").eq("fleet_id",fleetId).in("status",["active","completed"]).order("started_at",{ascending:false}).order("id"),"טעינת הנסיעות להקצאת עלויות נכשלה."),
   loadAllRows(()=>supabase.from("trip_cost_entries").select("id,trip_id,vehicle_id,category,amount,currency,description,allocation_status,direct_shipment_id,allocated_at,created_at").eq("fleet_id",fleetId).order("created_at",{ascending:false}).order("id"),"טעינת הוצאות הנסיעה נכשלה."),
   loadAllRows(()=>supabase.from("trip_cost_allocations").select("id,cost_entry_id,customer_id,shipment_id,amount,allocated_distance_km,allocation_method,created_at").eq("fleet_id",fleetId).order("created_at",{ascending:false}).order("id"),"טעינת חלוקות העלויות נכשלה."),
   loadAllRows(()=>supabase.from("customers").select("id,display_name").eq("fleet_id",fleetId).order("display_name").order("id"),"טעינת הלקוחות נכשלה."),
   loadAllRows(()=>supabase.from("vehicles").select("id,registration_number").eq("fleet_id",fleetId).order("registration_number").order("id"),"טעינת כלי הרכב נכשלה."),
   loadAllRows(()=>supabase.from("drivers").select("id,full_name").eq("fleet_id",fleetId).order("full_name").order("id"),"טעינת הנהגים נכשלה."),
   loadAllRows(()=>supabase.from("daily_work_stops").select("id,plan_id").eq("fleet_id",fleetId).order("id"),"טעינת תחנות קווי החלוקה נכשלה."),
   loadAllRows(()=>supabase.from("daily_work_stop_shipment_stops").select("daily_work_stop_id,shipment_id").eq("fleet_id",fleetId).order("daily_work_stop_id").order("shipment_id"),"טעינת שיוכי המשלוחים נכשלה."),
   loadAllRows(()=>supabase.from("shipments").select("id,customer_id,customer_name,delivery_reference,customer_reference").eq("fleet_id",fleetId).order("id"),"טעינת המשלוחים נכשלה.")
  ]),60000,"טעינת נתוני הרווחיות והקצאת העלויות ארכה יותר מדי. בדוק את החיבור ונסה לרענן.");
  if(!isCurrent())return;
  for(const r of [tripResult,costResult,allocationResult,customerResult,vehicleResult,driverResult,stopResult,assignmentResult,shipmentResult])if(r.error)throw new Error(r.error.message);
  const vehicleById=new Map((vehicleResult.data||[]).map(v=>[v.id,v]));
  const driverById=new Map((driverResult.data||[]).map(d=>[d.id,d]));
  const stopPlanById=new Map((stopResult.data||[]).map(stop=>[stop.id,stop.plan_id]));
  const shipmentById=new Map((shipmentResult.data||[]).map(shipment=>[shipment.id,shipment]));
  const shipmentsByPlan=new Map();
  for(const assignment of assignmentResult.data||[]){
   const planId=stopPlanById.get(assignment.daily_work_stop_id);const shipment=shipmentById.get(assignment.shipment_id);
   if(!planId||!shipment?.customer_id)continue;
   const list=shipmentsByPlan.get(planId)||[];if(!list.some(item=>item.id===shipment.id))list.push(shipment);shipmentsByPlan.set(planId,list);
  }
  setTrips((tripResult.data||[]).map(t=>({...t,vehicles:vehicleById.get(t.vehicle_id)||null,drivers:driverById.get(t.driver_id)||null,shipments:shipmentsByPlan.get(t.daily_work_plan_id)||[]})));
  setEntries(costResult.data||[]);setAllocations(allocationResult.data||[]);setCustomers(customerResult.data||[]);
 },[]);
 useEffect(()=>{
  let alive=true;
  const clearPrivateState=()=>{
   authGenerationRef.current+=1;loadGenerationRef.current+=1;
   setFleet(null);setTrips([]);setEntries([]);setAllocations([]);setCustomers([]);
   setForm(blank());setShowForm(false);requestKeyRef.current=null;setSaving(false);setAllocating("");setMessage("");setError("");setLoading(true);
  };
  const initialAuthGeneration=authGenerationRef.current;
  (async()=>{
   try{
    if(!isSupabaseConfigured)throw new Error("חיבור מסד הנתונים אינו מוגדר");
    const {data:{session},error:authError}=await supabase.auth.getSession();
    if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
    if(authError||!session){router.replace("/");return;}
    authUserIdRef.current=session.user.id;
    const {data,error:workspaceError}=await resolveFleetWorkspace(supabase,session.user.id);
    if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
    if(workspaceError)throw new Error(workspaceError.message||workspaceError.code);
    setFleet(data.fleet);
    if(!managers.includes(data.fleet.role)){setError("המסך זמין לבעלים ולמנהלי צי בלבד.");setLoading(false);return;}
    await load(data.fleet.id,initialAuthGeneration);if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);
   }catch(e){if(alive&&initialAuthGeneration===authGenerationRef.current){setError("טעינת הוצאות הנסיעה נכשלה: "+(e?.message||"שגיאה"));setLoading(false);}}
  })();
  const {data:{subscription}}=supabase.auth.onAuthStateChange((_event,session)=>{
   if(!session){authUserIdRef.current=null;clearPrivateState();router.replace("/");return;}
   if(authUserIdRef.current&&session.user.id!==authUserIdRef.current){
    clearPrivateState();authUserIdRef.current=session.user.id;
    if(typeof window!=="undefined")window.location.replace("/");
   }else if(session.user.id)authUserIdRef.current=session.user.id;
  });
  return()=>{alive=false;authGenerationRef.current+=1;loadGenerationRef.current+=1;subscription.unsubscribe();};
 },[router,load]);
 async function refresh(){if(!fleet?.id)return;const generation=authGenerationRef.current,userId=authUserIdRef.current;const isCurrent=()=>generation===authGenerationRef.current&&userId===authUserIdRef.current;setError("");try{await load(fleet.id,generation);if(isCurrent())setMessage("הנתונים עודכנו.");}catch(e){if(isCurrent())setError("הרענון נכשל: "+e.message);}}
 async function save(e){
  e.preventDefault();if(!canManage||saving)return;
  const actionGeneration=authGenerationRef.current,actionUserId=authUserIdRef.current;
  const isCurrent=()=>actionGeneration===authGenerationRef.current&&actionUserId===authUserIdRef.current;
  const amount=Number(form.amount);
  if(!tripById.has(form.trip_id)||!Number.isFinite(amount)||amount<=0||amount>100000000||!/^\d+(?:\.\d{1,2})?$/.test(String(form.amount).trim())||form.description.trim().length<3||(form.direct_shipment_id&&(!selectedTripShipments.some(shipment=>shipment.id===form.direct_shipment_id)||form.direct_reason.trim().length<8))){setError("יש לבחור נסיעה, להזין סכום תקין ותיאור של לפחות 3 תווים.");return;}
  setSaving(true);setError("");setMessage("");
  try{
   const direct=Boolean(form.direct_shipment_id);
   const requestPayload=JSON.stringify({trip_id:form.trip_id,category:form.category,amount,description:form.description.trim(),direct_shipment_id:form.direct_shipment_id,direct_reason:form.direct_reason.trim()});
   if(typeof window==="undefined"||!window.sessionStorage)throw new Error("אחסון ניסיונות חוזרים אינו זמין. אין לשלוח הוצאה ללא מזהה קבוע.");
   const requestFingerprint=await fingerprintCreateRequest(requestPayload);
   const storageKey=createRequestStorageKey("trip-cost-entry",fleet.id,actionUserId);
   const attempt=getOrCreateCreateRequestAttempt({storage:window.sessionStorage,storageKey,fingerprint:requestFingerprint,metadata:{trip_id:form.trip_id,direct:Boolean(form.direct_shipment_id)}});
   const stored=JSON.parse(window.sessionStorage.getItem(storageKey)||"[]");
   if(!stored.some(item=>item.key===attempt.key&&item.fingerprint===requestFingerprint))throw new Error("לא ניתן לשמור את מזהה ההוצאה בדפדפן. הפעל אחסון מקומי ונסה שוב.");
   requestKeyRef.current={payload:requestPayload,key:attempt.key,storageKey};
   const idempotencyKey=requestKeyRef.current.key;
   const {data,error:rpcError}=await supabase.rpc(direct?"create_direct_trip_cost_entry":"create_trip_cost_entry",direct?{p_fleet_id:fleet.id,p_trip_id:form.trip_id,p_shipment_id:form.direct_shipment_id,p_category:form.category,p_amount:amount,p_description:form.description.trim(),p_reason:form.direct_reason.trim(),p_idempotency_key:idempotencyKey}:{p_fleet_id:fleet.id,p_trip_id:form.trip_id,p_category:form.category,p_amount:amount,p_description:form.description.trim(),p_idempotency_key:idempotencyKey});
   if(rpcError)throw rpcError;
   if(!isCurrent())return;
   clearCreateRequestAttempt({storage:window.sessionStorage,storageKey:requestKeyRef.current.storageKey,key:requestKeyRef.current.key});
   requestKeyRef.current=null;setForm(blank());setShowForm(false);
   try{await load(fleet.id,actionGeneration);if(isCurrent())setMessage(direct?"ההוצאה נשמרה ושויכה ישירות למשלוח שנבחר.":"ההוצאה נשמרה ונרשמה ביומן הביקורת.");}
   catch(refreshError){if(isCurrent())setMessage("ההוצאה נשמרה בהצלחה, אך רענון הנתונים נכשל. אין צורך להזין אותה שוב.");}
  }catch(e){if(isCurrent())setError("שמירת ההוצאה נכשלה: "+(e?.message||"שגיאה"));}
  finally{if(isCurrent())setSaving(false);}
 }
 async function allocate(entry){
  if(!canManage||allocating)return;
  const actionGeneration=authGenerationRef.current,actionUserId=authUserIdRef.current;
  const isCurrent=()=>actionGeneration===authGenerationRef.current&&actionUserId===authUserIdRef.current;
  setAllocating(entry.id);setError("");setMessage("");
  try{
   const {data,error:rpcError}=await supabase.rpc("allocate_trip_cost_by_route_distance",{p_fleet_id:fleet.id,p_cost_entry_id:entry.id});
   if(rpcError)throw rpcError;
   if(!isCurrent())return;
   await load(fleet.id,actionGeneration);
   if(isCurrent())setMessage("ההוצאה חולקה בהצלחה בין "+data.customer_count+" לקוחות, לפי "+km(data.allocated_distance_km)+" ק״מ משוקללים.");
  }catch(e){
   if(!isCurrent())return;
   let latest=null,verificationError=null;
   try{
    const {data,error:statusError}=await supabase.from("trip_cost_entries").select("allocation_status").eq("fleet_id",fleet.id).eq("id",entry.id).maybeSingle();
    if(statusError)throw statusError;
    latest=data;
   }catch(statusError){verificationError=statusError;}
   if(latest?.allocation_status==="allocated"){
    try{
     await load(fleet.id,actionGeneration);
     if(isCurrent())setMessage("החלוקה כבר נשמרה בהצלחה והנתונים רועננו.");
    }catch(refreshError){
     if(isCurrent())setMessage("החלוקה נשמרה בהצלחה, אך רענון הנתונים נכשל. לחץ על רענון; אין לנסות לחלק את ההוצאה שוב.");
    }
    return;
   }
   if(isCurrent()){
    if(verificationError)setError("לא ניתן לאמת אם החלוקה הושלמה. רענן ובדוק את מצב ההוצאה לפני כל ניסיון נוסף.");
    else setError("לא הושלמה חלוקה אוטומטית: "+allocationErrorMessage(e?.message)+". בדוק את מצב ההוצאה לפני ניסיון חוזר.");
   }
  }
  finally{if(isCurrent())setAllocating("");}
 }
 const total=entries.reduce((sum,row)=>sum+Number(row.amount||0),0);
 const unallocated=entries.filter(row=>row.allocation_status==="unallocated").reduce((sum,row)=>sum+Number(row.amount||0),0);
 const allocationsByCost=useMemo(()=>{const grouped={};for(const a of allocations)(grouped[a.cost_entry_id]||=[]).push(a);return grouped;},[allocations]);
 if(loading)return <main className="fleet-page"><div className="fleet-panel">טוען הוצאות נסיעה...</div></main>;
 if(!canManage)return <main className="fleet-page"><div className="fleet-panel"><p>{error||"אין הרשאה לצפות בנתוני הוצאות."}</p><button className="secondary-btn" onClick={()=>router.push("/")}>חזרה</button></div></main>;
 return <main className="fleet-page" dir="rtl">
  <div className="fleet-page-head"><div><a className="fleet-back-link" href="/"><ArrowRight size={16}/> חזרה ללוח הבקרה</a><h1>הוצאות נסיעה וחלוקת עלויות</h1><p>רישום הוצאות בפועל וחלוקתן ללקוחות לפי מרחק GPS ומשקל המטען המתוכנן שנותר ברכב בכל מקטע.</p></div><div className="fleet-page-actions"><button className="secondary-btn" onClick={refresh}><RefreshCw size={16}/> רענון</button><button className="primary-btn" onClick={()=>setShowForm(v=>!v)}><Plus size={16}/> הוספת הוצאה</button></div></div>
  {message&&<div className="fleet-notice success"><CheckCircle2 size={16}/>{message}</div>}
  {error&&<div className="fleet-notice error"><AlertCircle size={16}/>{error}</div>}
  <div className="fleet-stats-grid">
   <section className="fleet-stat-card"><Wallet size={20}/><span>סה״כ הוצאות שנרשמו</span><b>{money(total)}</b></section>
   <section className="fleet-stat-card"><Calculator size={20}/><span>ממתין לחלוקה</span><b>{money(unallocated)}</b></section>
   <section className="fleet-stat-card"><Route size={20}/><span>נסיעות חלוקה זמינות</span><b>{trips.length}</b></section>
  </div>
  {showForm&&<form className="fleet-panel fleet-form" onSubmit={save}>
   <div className="fleet-panel-head"><div><h2>רישום הוצאה לנסיעה</h2><p>רשום רק הוצאה בפועל. ההוצאה תישמר ללא חלוקה עד לסיום הנסיעה ובדיקת נתוני GPS ומשקל.</p></div></div>
   <label>נסיעת חלוקה<select required value={form.trip_id} onChange={e=>setForm(v=>({...v,trip_id:e.target.value}))}><option value="">בחר נסיעה</option>{trips.map(t=><option key={t.id} value={t.id}>{t.vehicles?.registration_number||"רכב"} · {t.started_at?new Date(t.started_at).toLocaleString("he-IL"):"ללא מועד"} · {t.status==="completed"?"הושלמה":"פעילה"}</option>)}</select></label>
   <label>סוג הוצאה<select value={form.category} onChange={e=>setForm(v=>({...v,category:e.target.value}))}>{categories.map(c=><option key={c[0]} value={c[0]}>{c[1]}</option>)}</select></label>
   <label>סכום בש״ח<input required type="number" min="0.01" max="100000000" step="0.01" value={form.amount} onChange={e=>setForm(v=>({...v,amount:e.target.value}))}/></label>
   <label>שיוך עלות (אופציונלי)<select value={form.direct_shipment_id} onChange={e=>setForm(v=>({...v,direct_shipment_id:e.target.value,direct_reason:""}))}><option value="">הוצאה משותפת — חלוקה לפי GPS ומשקל</option>{selectedTripShipments.map(shipment=><option key={shipment.id} value={shipment.id}>{customerById.get(shipment.customer_id)||shipment.customer_name} · {shipment.delivery_reference||shipment.customer_reference||"משלוח"}</option>)}</select></label>
   {form.direct_shipment_id&&<label>סיבה לשיוך הישיר<input required minLength="8" maxLength="500" value={form.direct_reason} onChange={e=>setForm(v=>({...v,direct_reason:e.target.value}))} placeholder="לדוגמה: אגרת כניסה מיוחדת ללקוח"/></label>}
   <label>תיאור / אסמכתה<input required minLength="3" maxLength="500" value={form.description} onChange={e=>setForm(v=>({...v,description:e.target.value}))} placeholder="לדוגמה: תדלוק לנסיעה, כביש 6, חניה"/></label>
   <div className="fleet-form-actions"><button className="primary-btn" disabled={saving}>{saving?"שומר...":"שמירת הוצאה"}</button><button type="button" className="secondary-btn" onClick={()=>setShowForm(false)}>ביטול</button></div>
  </form>}
  <section className="fleet-panel">
   <div className="fleet-panel-head"><div><h2>יומן הוצאות נסיעה</h2><p>חלוקה אוטומטית זמינה רק לנסיעות שהושלמו, עם מסלול GPS רציף ומשקל מתוכנן ידוע לכל קו משלוח. מסירה חלקית מחייבת בדיקה ידנית של יתרת המטען.</p></div><span>{entries.length} הוצאות</span></div>
   {!entries.length?<div className="fleet-empty"><Wallet size={28}/><p>עדיין לא נרשמו הוצאות נסיעה.</p></div>:
    <div className="fleet-table-wrap"><table className="fleet-table"><thead><tr><th>נסיעה</th><th>סוג</th><th>תיאור</th><th>סכום</th><th>מצב חלוקה</th><th>פירוט חלוקה</th><th>פעולה</th></tr></thead><tbody>
    {entries.map(entry=>{const trip=tripById.get(entry.trip_id);const parts=allocationsByCost[entry.id]||[];return <tr key={entry.id}>
     <td>{trip?.vehicles?.registration_number||"רכב"}<small>{trip?.started_at?new Date(trip.started_at).toLocaleDateString("he-IL"):"—"}</small></td>
     <td>{categories.find(c=>c[0]===entry.category)?.[1]||entry.category}</td><td>{entry.description}</td><td>{money(entry.amount)}</td>
     <td>{entry.allocation_status==="allocated"?"חולק":"ממתין לחלוקה"}</td>
     <td>{parts.length?parts.map(part=><div key={part.id}>{customerById.get(part.customer_id)||"לקוח"} · {money(part.amount)} · {part.allocation_method==="direct_to_shipment"?"שיוך ישיר · "+(shipmentById.get(part.shipment_id)?.delivery_reference||"משלוח"):km(part.allocated_distance_km)+" ק״מ"}</div>):"—"}</td>
     <td>{entry.allocation_status==="unallocated"?(trip?.status!=="completed"?<span>לאחר סיום הנסיעה</span>:trip?.shipments?.length>0?<button className="secondary-btn" disabled={Boolean(allocating)} onClick={()=>allocate(entry)}>{allocating===entry.id?"מחשב...":"חלוקה לפי GPS"}</button>:<span>אין משלוחים משויכים לנסיעה — לא ניתן לחלק ללקוחות</span>):<span>הושלם</span>}</td>
    </tr>;})}
    </tbody></table></div>}
  </section>
  <div className="fleet-panel"><b>כללי אמינות</b><ul><li>חלוקה מבוססת על מקטעי GPS בין זמני השלמת התחנות.</li><li>בכל מקטע העלות מתחלקת בין הלקוחות לפי המשקל המתוכנן של המטען שעדיין נמצא ברכב.</li><li>מקטע החזרה מחולק בין כל לקוחות הקו לפי המשקל המתוכנן המקורי. זהו כלל חלוקה חשבונאי, ולא מדידה של המטען שנשאר בפועל ברכב.</li><li>אם חסר משקל, חסרות נקודות GPS, יש פער GPS מעל 10 דקות, מקטע GPS חוצה את זמן סיום התחנה או קיימת מסירה חלקית — החלוקה האוטומטית נחסמת וההוצאה נשארת ממתינה לבדיקה.</li><li>רכישת דלק אינה בהכרח צריכת דלק של נסיעה. יש לרשום כאן רק עלות שהוגדרה לנסיעה; ניהול צריכת דלק לפי מחזורי תדלוק יתווסף בנפרד.</li></ul></div>
 </main>;
}
