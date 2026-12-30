"use client";

import {useCallback,useEffect,useRef,useState} from "react";
import {useRouter} from "next/navigation";
import {supabase,isSupabaseConfigured} from "../../lib/supabase";
import {resolveFleetWorkspace} from "../../lib/fleet-workspace.mjs";
import {createRequestStorageKey,fingerprintCreateRequest,getOrCreateCreateRequestAttempt,clearCreateRequestAttempt} from "../../lib/create-request-idempotency.mjs";
import {ArrowRight,Plus,RefreshCw,Gauge,Fuel,Wrench,BriefcaseBusiness,UserRound,ShieldCheck} from "lucide-react";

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
  if((data||[]).length)return {data:null,error:{message:message+" מספר הרשומות חרג ממגבלת הטעינה הבטוחה; לא הוצגה רשימה חלקית."}};
  return {data:rows,error:null};
 }catch(error){return {data:null,error:{message:error?.message||message}};}
}

const activities=[
 ["workshop","מוסך / טיפול"],
 ["refuelling","נסיעה לתדלוק"],
 ["personal","שימוש פרטי"],
 ["operational","נסיעה תפעולית אחרת"],
 ["other","אחר"]
];
const blank=()=>({vehicle_id:"",activity_type:"workshop",started_at:"",ended_at:"",odometer_start_km:"",odometer_end_km:"",description:""});
const localDateTime=()=>{const d=new Date();d.setMinutes(d.getMinutes()-d.getTimezoneOffset());return d.toISOString().slice(0,16);};
const money=value=>new Intl.NumberFormat("he-IL",{style:"currency",currency:"ILS",maximumFractionDigits:2}).format(Number(value)||0);
const km=value=>new Intl.NumberFormat("he-IL",{maximumFractionDigits:3}).format(Number(value)||0);
const activityLabel=value=>activities.find(x=>x[0]===value)?.[1]||"אחר";

export default function VehicleUsagePage(){
 const router=useRouter();
 const [fleet,setFleet]=useState(null),[vehicles,setVehicles]=useState([]),[rows,setRows]=useState([]),[costs,setCosts]=useState([]);
 const [form,setForm]=useState(blank),[showForm,setShowForm]=useState(false),[loading,setLoading]=useState(true),[saving,setSaving]=useState(false),[voiding,setVoiding]=useState(""),[voidReasons,setVoidReasons]=useState({}),[message,setMessage]=useState(""),[error,setError]=useState("");
 const authUserIdRef=useRef(null),authGenerationRef=useRef(0),loadGenerationRef=useRef(0),savingRef=useRef(false),requestKeyRef=useRef(null);
 const canManage=managers.includes(fleet?.role);
 const load=useCallback(async (fleetId,authGeneration=authGenerationRef.current)=>{
  const requestGeneration=++loadGenerationRef.current;
  const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadGenerationRef.current;
  const [v,r,c]=await withTimeout(Promise.all([
   loadAllRows(()=>supabase.from("vehicles").select("id,registration_number,make,model").eq("fleet_id",fleetId).order("registration_number").order("id"),"טעינת כלי הרכב נכשלה."),
   loadAllRows(()=>supabase.from("vehicle_non_distribution_usage").select("id,vehicle_id,activity_type,started_at,ended_at,odometer_start_km,odometer_end_km,distance_km,description,status,void_reason,created_at").eq("fleet_id",fleetId).order("started_at",{ascending:false}).order("id"),"טעינת יומן הקילומטרים נכשלה."),
   loadAllRows(()=>supabase.from("vehicle_unassigned_operational_costs").select("usage_id,estimated_fuel_cost_ils,cost_quality,matching_fuel_period_count").eq("fleet_id",fleetId).order("usage_id"),"טעינת עלויות הקילומטרים נכשלה.")
  ]),60000,"טעינת נתוני הקילומטרים ארכה יותר מדי.");
  if(!isCurrent())return;
  for(const result of [v,r,c])if(result.error)throw new Error(result.error.message);
  setVehicles(v.data||[]);setRows(r.data||[]);setCosts(c.data||[]);
 },[]);
 useEffect(()=>{
  let alive=true;
  const clearPrivateState=()=>{
   authGenerationRef.current+=1;loadGenerationRef.current+=1;
   setFleet(null);setVehicles([]);setRows([]);setCosts([]);setForm(blank());setShowForm(false);
   setVoidReasons({});setSaving(false);savingRef.current=false;requestKeyRef.current=null;setVoiding("");setMessage("");setError("");setLoading(true);
  };
  const initialAuthGeneration=authGenerationRef.current;
  (async()=>{
   try{
    if(!isSupabaseConfigured)throw new Error("חיבור מסד הנתונים אינו מוגדר");
    const {data:{session},error:authError}=await withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.");
    if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
    if(authError||!session){router.replace("/");return;}
    authUserIdRef.current=session.user.id;
    const {data,error:workspaceError}=await withTimeout(resolveFleetWorkspace(supabase,session.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
    if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
    if(workspaceError)throw new Error(workspaceError.message||workspaceError.code);
    setFleet(data.fleet);
    if(!managers.includes(data.fleet.role)){setError("המסך מוגבל לבעלים ולמנהל צי בלבד.");setLoading(false);return;}
    await load(data.fleet.id,initialAuthGeneration);if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);
   }catch(e){if(alive&&initialAuthGeneration===authGenerationRef.current){setError("טעינת נתוני הקילומטרים נכשלה: "+(e?.message||"שגיאה"));setLoading(false);}}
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
 async function refresh(){
  if(!fleet?.id)return;const generation=authGenerationRef.current,userId=authUserIdRef.current;const isCurrent=()=>generation===authGenerationRef.current&&userId===authUserIdRef.current;setError("");setMessage("");
  try{await load(fleet.id,generation);if(isCurrent())setMessage("הנתונים עודכנו.");}
  catch(e){if(isCurrent())setError("הרענון נכשל: "+(e?.message||"שגיאה"));}
 }
 async function save(e){
  e.preventDefault();if(!canManage||saving||savingRef.current)return;
  const actionGeneration=authGenerationRef.current,actionUserId=authUserIdRef.current;const isCurrent=()=>actionGeneration===authGenerationRef.current&&actionUserId===authUserIdRef.current;
  const start=Number(form.odometer_start_km),end=Number(form.odometer_end_km);
  if(!vehicles.some(v=>v.id===form.vehicle_id)||!form.started_at||!form.ended_at||new Date(form.ended_at)<=new Date(form.started_at)
   ||!Number.isFinite(start)||!Number.isFinite(end)||start<0||end<=start||end-start>100000
   ||!/^\d+(?:\.\d{1,3})?$/.test(form.odometer_start_km.trim())||!/^\d+(?:\.\d{1,3})?$/.test(form.odometer_end_km.trim())
   ||form.description.trim().length<3){
   setError("בדוק רכב, טווח תאריכים, מד אוץ עולה, מרחק עד 100,000 ק״מ ותיאור של לפחות 3 תווים.");return;
  }
  const requestPayload={p_fleet_id:fleet.id,p_vehicle_id:form.vehicle_id,p_activity_type:form.activity_type,p_started_at:new Date(form.started_at).toISOString(),p_ended_at:new Date(form.ended_at).toISOString(),p_odometer_start_km:start,p_odometer_end_km:end,p_description:form.description.trim()};
  savingRef.current=true;setSaving(true);
  try{
   if(typeof window==="undefined"||!window.sessionStorage)throw new Error("אחסון ניסיונות חוזרים אינו זמין. אין לשלוח בקשה ללא שמירת מזהה קבוע.");
   const fingerprint=await fingerprintCreateRequest(requestPayload);
   const storageKey=createRequestStorageKey("vehicle-non-distribution-usage",fleet.id,actionUserId);
   const attempt=getOrCreateCreateRequestAttempt({storage:window.sessionStorage,storageKey,fingerprint,metadata:{vehicle_id:form.vehicle_id}});
   const stored=JSON.parse(window.sessionStorage.getItem(storageKey)||"[]");
   if(!stored.some(item=>item.key===attempt.key&&item.fingerprint===fingerprint))throw new Error("לא ניתן לשמור את מזהה הבקשה בדפדפן. הפעל אחסון מקומי ונסה שוב.");
   requestKeyRef.current={fingerprint,key:attempt.key,storageKey};
  }catch(storageError){savingRef.current=false;if(isCurrent()){setSaving(false);setError("לא ניתן להבטיח ניסיון חוזר בטוח: "+(storageError?.message||"שגיאת אחסון"));}return;}
  setError("");setMessage("");
  try{
   const {error:rpcError}=await withTimeout(supabase.rpc("create_vehicle_non_distribution_usage",{...requestPayload,p_idempotency_key:requestKeyRef.current.key}),20000,"שמירת רישום הקילומטרים ארכה יותר מדי. ניתן לנסות שוב בבטחה; מזהה הבקשה נשמר כדי למנוע כפילות.");
   if(rpcError)throw rpcError;
   if(!isCurrent())return;
   clearCreateRequestAttempt({storage:window.sessionStorage,storageKey:requestKeyRef.current.storageKey,key:requestKeyRef.current.key});
   requestKeyRef.current=null;setForm(blank());setShowForm(false);
   try{await load(fleet.id,actionGeneration);if(isCurrent())setMessage("הקילומטרים נשמרו ביומן התפעולי ולא שויכו ללקוחות.");}
   catch(e){if(isCurrent())setMessage("הרישום נשמר, אך הרענון נכשל. אין להזין אותו שוב.");}
  }catch(e){if(isCurrent())setError("שמירת הרישום נכשלה: "+(e?.message||"שגיאה"));}
  finally{savingRef.current=false;if(isCurrent())setSaving(false);}
 }
 async function voidRecord(row){
  if(!canManage||voiding)return;
  const actionGeneration=authGenerationRef.current,actionUserId=authUserIdRef.current;const isCurrent=()=>actionGeneration===authGenerationRef.current&&actionUserId===authUserIdRef.current;
  const reason=(voidReasons[row.id]||"").trim();
  if(reason.length<8){setError("נדרשת סיבת ביטול של 8 תווים לפחות.");return;}
  setVoiding(row.id);setError("");setMessage("");
  try{
   const {error:rpcError}=await withTimeout(supabase.rpc("void_vehicle_non_distribution_usage",{p_fleet_id:fleet.id,p_usage_id:row.id,p_reason:reason}),15000,"ביטול רישום הקילומטרים ארך יותר מדי.");
   if(rpcError)throw rpcError;
   if(!isCurrent())return;
   try{await load(fleet.id,actionGeneration);if(isCurrent())setMessage("הרישום בוטל ונשמר ביומן הביקורת.");}catch(refreshError){if(isCurrent())setMessage("הרישום בוטל ונשמר, אך הרשימה לא התרעננה. רענן את המסך.");}
  }catch(e){if(isCurrent())setError("ביטול הרישום נכשל: "+(e?.message||"שגיאה"));}
  finally{if(isCurrent())setVoiding("");}
 }
 const costById=new Map(costs.map(c=>[c.usage_id,c]));
 const activeRows=rows.filter(r=>r.status==="active");
 const totalKm=activeRows.reduce((sum,r)=>sum+Number(r.distance_km||0),0);
 const estimatedRows=activeRows.filter(r=>costById.get(r.id)?.cost_quality==="verified_estimate");
 const estimatedCost=estimatedRows.reduce((sum,r)=>sum+Number(costById.get(r.id)?.estimated_fuel_cost_ils||0),0);
 if(loading)return <main className="fleet-page"><div className="fleet-panel">טוען יומן קילומטרים תפעוליים…</div></main>;
 if(!canManage)return <main className="fleet-page"><div className="fleet-panel"><p>{error||"אין הרשאה לצפות בנתוני הקילומטרים והעלויות."}</p><button className="secondary-btn" onClick={()=>router.push("/")}>חזרה</button></div></main>;
 return <main className="fleet-page" dir="rtl">
  <div className="fleet-page-head"><div><a className="fleet-back-link" href="/"><ArrowRight size={16}/> חזרה ללוח הבקרה</a><h1>קילומטרים תפעוליים לא משויכים</h1><p>נסיעות מוסך, תדלוק, שימוש פרטי ונסיעות תפעוליות שאינן חלוקה ללקוחות.</p></div><div className="fleet-page-actions"><button className="primary-btn" onClick={()=>{setForm({...blank(),vehicle_id:vehicles[0]?.id||"",started_at:localDateTime(),ended_at:localDateTime()});setShowForm(x=>!x);}} disabled={!vehicles.length}><Plus size={16}/> רישום קילומטרים</button><button className="secondary-btn" onClick={refresh}><RefreshCw size={15}/> רענון</button></div></div>
  {message&&<div className="fleet-notice success" role="status">{message}</div>}{error&&<div className="fleet-notice error" role="alert">{error}</div>}
  <div className="fleet-stats-grid">
   <article className="fleet-stat-card"><Gauge/><span>ק״מ לא משויכים פעילים</span><b>{km(totalKm)}</b></article>
   <article className="fleet-stat-card"><Fuel/><span>אומדן עלות דלק שניתן לאמת</span><b>{money(estimatedCost)}</b></article>
   <article className="fleet-stat-card"><ShieldCheck/><span>רישומים עם תקופת דלק מאומתת</span><b>{estimatedRows.length}</b></article>
  </div>
  {showForm&&<form className="fleet-panel fleet-form" onSubmit={save}>
   <div className="fleet-panel-head"><h2>רישום שימוש שאינו נסיעת חלוקה</h2><span>הנתונים נשמרים עם יומן ביקורת</span></div>
   <label>רכב<select required value={form.vehicle_id} onChange={e=>setForm({...form,vehicle_id:e.target.value})}><option value="">בחר רכב</option>{vehicles.map(v=><option key={v.id} value={v.id}>{v.registration_number} · {[v.make,v.model].filter(Boolean).join(" ")}</option>)}</select></label>
   <label>סוג שימוש<select value={form.activity_type} onChange={e=>setForm({...form,activity_type:e.target.value})}>{activities.map(([value,label])=><option key={value} value={value}>{label}</option>)}</select></label>
   <label>תחילת השימוש<input required type="datetime-local" value={form.started_at} onChange={e=>setForm({...form,started_at:e.target.value})}/></label>
   <label>סיום השימוש<input required type="datetime-local" value={form.ended_at} onChange={e=>setForm({...form,ended_at:e.target.value})}/></label>
   <label>מד אוץ בתחילת השימוש (ק״מ)<input required type="number" min="0" step="0.001" value={form.odometer_start_km} onChange={e=>setForm({...form,odometer_start_km:e.target.value})}/></label>
   <label>מד אוץ בסיום השימוש (ק״מ)<input required type="number" min="0" step="0.001" value={form.odometer_end_km} onChange={e=>setForm({...form,odometer_end_km:e.target.value})}/></label>
   <label style={{gridColumn:"1/-1"}}>תיאור / סיבה<input required minLength={3} maxLength={500} value={form.description} onChange={e=>setForm({...form,description:e.target.value})} placeholder="לדוגמה: נסיעה למוסך וחזרה"/></label>
   <p style={{gridColumn:"1/-1",fontSize:11,color:"#748196",margin:0}}>המרחק מחושב ממד האוץ. טווחי קילומטרים חופפים לא יתקבלו. הרישום לא יוקצה ללקוח.</p>
   <div className="fleet-form-actions"><button className="primary-btn" disabled={saving}>{saving?"שומר…":"שמירת רישום"}</button><button type="button" className="secondary-btn" onClick={()=>setShowForm(false)} disabled={saving}>ביטול</button></div>
  </form>}
  <section className="fleet-panel"><div className="fleet-panel-head"><h2>יומן שימושים</h2><span>{rows.length} רישומים</span></div>
   {rows.length===0?<p>אין עדיין רישומים. הוסף שימוש לא חלוקתי כדי להתחיל למדוד קילומטרים תפעוליים.</p>:<div className="fleet-table-wrap"><table className="fleet-table"><thead><tr><th>רכב / סוג שימוש</th><th>תקופה</th><th>מד אוץ</th><th>מרחק</th><th>אומדן דלק</th><th>סטטוס</th><th>פעולה</th></tr></thead><tbody>{rows.map(row=>{
    const vehicle=vehicles.find(v=>v.id===row.vehicle_id),cost=costById.get(row.id),voidingThis=voiding===row.id;
    const quality=cost?.cost_quality==="verified_estimate"?"אומדן מאומת לפי תקופת דלק":cost?.cost_quality==="no_matching_fuel_period"?"אין תקופת דלק תואמת":cost?.cost_quality==="ambiguous_fuel_period"?"יותר מתקופת דלק אחת":cost?.cost_quality==="fuel_period_needs_review"?"תקופת הדלק דורשת בדיקה":"לא זמין";
    return <tr key={row.id}><td><b>{vehicle?.registration_number||"רכב"}</b><small>{activityLabel(row.activity_type)} · {row.description}</small></td><td>{new Date(row.started_at).toLocaleString("he-IL",{timeZone:"Asia/Jerusalem"})}<small>עד {new Date(row.ended_at).toLocaleString("he-IL",{timeZone:"Asia/Jerusalem"})}</small></td><td>{km(row.odometer_start_km)}<small>עד {km(row.odometer_end_km)}</small></td><td><b>{km(row.distance_km)} ק״מ</b></td><td>{cost?.estimated_fuel_cost_ils!=null?money(cost.estimated_fuel_cost_ils):"—"}<small>{quality}</small></td><td>{row.status==="active"?"פעיל":"בוטל"}{row.void_reason&&<small>סיבה: {row.void_reason}</small>}</td><td>{row.status==="active"&&!voidingThis&&<button className="secondary-btn" onClick={()=>setVoiding(row.id)}>ביטול רישום</button>}{voidingThis&&<div style={{minWidth:190,display:"grid",gap:6}}><input aria-label="סיבת ביטול" maxLength={500} value={voidReasons[row.id]||""} onChange={e=>setVoidReasons(old=>({...old,[row.id]:e.target.value}))} placeholder="סיבת ביטול (8 תווים לפחות)"/><button className="secondary-btn" disabled={Boolean(voiding)} onClick={()=>voidRecord(row)}>אישור ביטול</button><button className="nav-link" onClick={()=>setVoiding("")}>חזרה</button></div>}</td></tr>;
   })}</tbody></table></div>}
   <ul><li>הקילומטרים נשארים בהוצאות התפעול הכלליות ואינם מועמסים על לקוחות.</li><li>אומדן עלות דלק מוצג רק כאשר כל טווח מד האוץ נמצא בתוך תקופת מלא־למלא אחת שאומתה.</li><li>כשאין התאמה או כשיש אי־ודאות, העלות נשארת לא ידועה — לא מוצג אפס ולא מתבצע שיוך אוטומטי.</li></ul>
  </section>
  <p className="fleet-foot">הגישה למסך ולעלויות מוגבלת לבעלים ולמנהל צי. נהגים אינם מקבלים גישה לנתוני עלויות.</p>
 </main>;
}
