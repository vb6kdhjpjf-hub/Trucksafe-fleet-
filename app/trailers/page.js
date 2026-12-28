"use client";

import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { Truck, ArrowRight, Plus, Pencil, RefreshCw } from "lucide-react";

const blank={registration_number:"",make:"",model:"",year:"",trailer_type:"general",assigned_vehicle_id:"",gross_weight_kg:"",tare_weight_kg:"",length_cm:"",width_cm:"",height_cm:"",axle_count:"",test_due_at:"",insurance_due_at:"",registration_due_at:"",status:"available",notes:""};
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

const fields=[
 ["registration_number","מספר רישוי"],["make","יצרן"],["model","דגם"],["year","שנת ייצור"],
 ["gross_weight_kg","משקל כולל מותר (ק״ג)"],["tare_weight_kg","משקל עצמי (ק״ג)"],["length_cm","אורך (ס״מ)"],["width_cm","רוחב (ס״מ)"],["height_cm","גובה (ס״מ)"],["axle_count","מספר סרנים"],
 ["test_due_at","תוקף טסט"],["insurance_due_at","תוקף ביטוח"],["registration_due_at","תוקף רישיון נגרר"]
];

export default function TrailersPage(){
 const router=useRouter();
 const [loading,setLoading]=useState(true),[busy,setBusy]=useState(false);
 const [fleet,setFleet]=useState(null),[trailers,setTrailers]=useState([]),[vehicles,setVehicles]=useState([]);
 const [form,setForm]=useState(blank),[editing,setEditing]=useState(null),[showForm,setShowForm]=useState(false),[message,setMessage]=useState("");
 const authGenerationRef=useRef(0),authUserIdRef=useRef(null),loadGenerationRef=useRef(0),saveInFlightRef=useRef(null),createRequestRef=useRef(null);
 const canManage=["owner","fleet_manager"].includes(fleet?.role);
 async function load(id,authGeneration=authGenerationRef.current){
  const requestGeneration=++loadGenerationRef.current;
  const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadGenerationRef.current;
  const [t,v]=await withTimeout(Promise.all([
   loadAllRows(()=>supabase.from("trailers").select("id,registration_number,make,model,year,trailer_type,assigned_vehicle_id,gross_weight_kg,tare_weight_kg,length_cm,width_cm,height_cm,axle_count,test_due_at,insurance_due_at,registration_due_at,status,notes,created_at,updated_at").eq("fleet_id",id).order("registration_number").order("id"),"טעינת הנגררים נכשלה."),
   loadAllRows(()=>supabase.from("vehicles").select("id,registration_number,make,model").eq("fleet_id",id).order("registration_number").order("id"),"טעינת כלי הרכב לשיוך נגררים נכשלה.")
  ]),60000,"טעינת הנגררים ארכה יותר מדי (נתוני הנגררים וכלי הרכב). בדוק את החיבור ונסה לרענן.");
  if(!isCurrent())return;
  if(t.error||v.error)throw new Error(t.error?.message||v.error?.message);
  setTrailers(t.data||[]);setVehicles(v.data||[]);
 }
 useEffect(()=>{
  if(!isSupabaseConfigured){setMessage("החיבור למסד הנתונים אינו מוגדר.");setLoading(false);return;}
  let alive=true;
  const clearPrivateState=()=>{
   authGenerationRef.current+=1;loadGenerationRef.current+=1;saveInFlightRef.current=null;createRequestRef.current=null;
   setFleet(null);setTrailers([]);setVehicles([]);setForm(blank);setEditing(null);setShowForm(false);setBusy(false);setMessage("");
  };
  const initialAuthGeneration=authGenerationRef.current;
  const {data:{subscription}}=supabase.auth.onAuthStateChange((_event,nextSession)=>{
   const nextUserId=nextSession?.user?.id||null;
   if(nextUserId&&authUserIdRef.current&&nextUserId!==authUserIdRef.current){
    clearPrivateState();authUserIdRef.current=nextUserId;
    if(typeof window!=="undefined")window.location.reload();
    return;
   }
   if(!nextSession){authUserIdRef.current=null;clearPrivateState();router.replace("/");}
   else authUserIdRef.current=nextUserId;
  });
  (async()=>{try{
   const {data,error}=await withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.");if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
   if(error||!data.session){router.replace("/");return;}
   authUserIdRef.current=data.session.user.id;
   const {data:workspace,error:workspaceError}=await withTimeout(resolveFleetWorkspace(supabase,data.session.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
   if(workspaceError||!workspace?.fleet){router.replace("/");return;}
   setFleet(workspace.fleet);await load(workspace.fleet.id,initialAuthGeneration);
  }catch(error){if(alive&&initialAuthGeneration===authGenerationRef.current)setMessage("טעינת הנגררים נכשלה: "+(error?.message||"שגיאה"));}
  finally{if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);}})();
  return()=>{alive=false;authGenerationRef.current+=1;loadGenerationRef.current+=1;subscription.unsubscribe();};
 },[router]);
 function startAdd(){createRequestRef.current=null;setEditing(null);setForm(blank);setShowForm(true);setMessage("");}
 function startEdit(item){setEditing(item);setForm(Object.fromEntries(Object.keys(blank).map(k=>[k,item[k]==null?"":String(item[k])] )));setShowForm(true);setMessage("");}
 async function save(e){
  e.preventDefault();if(!fleet||!canManage||busy||saveInFlightRef.current)return;
  const authGeneration=authGenerationRef.current,requestingUserId=authUserIdRef.current;
  const isCurrent=()=>authGeneration===authGenerationRef.current&&requestingUserId===authUserIdRef.current;
  if(!form.registration_number.trim()){setMessage("יש להזין מספר רישוי לנגרר.");return;}
  const numeric=["year","gross_weight_kg","tare_weight_kg","length_cm","width_cm","height_cm","axle_count"];
  for(const key of numeric){if(form[key]!==""&&(!Number.isFinite(Number(form[key]))||Number(form[key])<0)){setMessage("יש להזין ערכים מספריים תקינים ולא שליליים.");return;}}
  if(form.year!==""&&(!Number.isInteger(Number(form.year))||Number(form.year)<1950||Number(form.year)>2100)){setMessage("שנת הייצור חייבת להיות מספר שלם בין 1950 ל־2100.");return;}
  if(form.axle_count!==""&&(!Number.isInteger(Number(form.axle_count))||Number(form.axle_count)<1||Number(form.axle_count)>20)){setMessage("מספר הסרנים חייב להיות מספר שלם בין 1 ל־20.");return;}
  for(const key of ["length_cm","width_cm","height_cm"]){if(form[key]!==""&&Number(form[key])<=0){setMessage("מידות הנגרר חייבות להיות גדולות מאפס.");return;}}
  if(form.gross_weight_kg!==""&&Number(form.gross_weight_kg)<=0){setMessage("המשקל הכולל המותר חייב להיות גדול מאפס.");return;}
  if(form.tare_weight_kg!==""&&form.gross_weight_kg!==""&&Number(form.tare_weight_kg)>Number(form.gross_weight_kg)){setMessage("המשקל העצמי אינו יכול לעלות על המשקל הכולל המותר.");return;}
  const payload={
   registration_number:form.registration_number.trim(),make:form.make.trim()||null,model:form.model.trim()||null,
   year:form.year===""?null:Number(form.year),trailer_type:form.trailer_type,
   assigned_vehicle_id:form.assigned_vehicle_id||null,
   gross_weight_kg:form.gross_weight_kg===""?null:Number(form.gross_weight_kg),
   tare_weight_kg:form.tare_weight_kg===""?null:Number(form.tare_weight_kg),
   length_cm:form.length_cm===""?null:Number(form.length_cm),width_cm:form.width_cm===""?null:Number(form.width_cm),
   height_cm:form.height_cm===""?null:Number(form.height_cm),axle_count:form.axle_count===""?null:Number(form.axle_count),
   test_due_at:form.test_due_at||null,insurance_due_at:form.insurance_due_at||null,registration_due_at:form.registration_due_at||null,
   status:form.status,notes:form.notes.trim()||null
  };
  const requestPayload=JSON.stringify(payload);
  if(!editing&&(!createRequestRef.current||createRequestRef.current.payload!==requestPayload)){
   createRequestRef.current={payload:requestPayload,id:globalThis.crypto.randomUUID()};
  }
  const trailerId=editing?.id||createRequestRef.current.id;
  const saveLockToken={};saveInFlightRef.current=saveLockToken;setBusy(true);setMessage("");
  try{
   const result=await withTimeout(
    supabase.rpc("save_trailer",{p_fleet_id:fleet.id,p_trailer_id:trailerId,p_payload:payload}),
    15000,editing?"שמירת פרטי הנגרר ארכה יותר מדי.":"שמירת הנגרר ארכה יותר מדי. ניתן לנסות שוב; מזהה הבקשה נשמר כדי למנוע כפילות."
   );
   const savedId=result.data;
   if(result.error||savedId!==trailerId){
    // A lost response may follow a committed write. Verify the same UUID and
    // exact update timestamp before telling the user to retry.
    const {data:existing,error:lookupError}=await withTimeout(supabase.from("trailers")
      .select("id,updated_at,registration_number,assigned_vehicle_id,notes").eq("id",trailerId).eq("fleet_id",fleet.id).maybeSingle(),10000,"אימות שמירת הנגרר ארך יותר מדי.");
    const committed=!!existing&&existing.registration_number===payload.registration_number&&
      existing.assigned_vehicle_id===payload.assigned_vehicle_id&&existing.notes===payload.notes&&
      (!editing||Date.parse(existing.updated_at)>Date.parse(editing.updated_at));
    if(lookupError||!committed){
     if(lookupError&&isCurrent())setMessage("לא ניתן לוודא אם הנגרר נשמר. רענן את הרשימה ובדוק לפני ניסיון נוסף.");
     else throw result.error||new Error("לא התקבל אישור שמירת הנגרר.");
     return;
    }
   }
   if(!isCurrent())return;
   if(!editing)createRequestRef.current=null;
   setShowForm(false);setEditing(null);setForm(blank);
   try{
    await load(fleet.id,authGeneration);
    if(isCurrent())setMessage(editing?"פרטי הנגרר עודכנו.":"הנגרר נוסף לצי.");
   }catch(refreshError){
    if(isCurrent())setMessage("הנגרר נשמר בהצלחה, אך הרשימה לא התרעננה. לחץ על רענון כדי לוודא את הופעתו.");
   }
  }catch(error){if(isCurrent())setMessage("שמירת הנגרר נכשלה: "+(error?.message||"שגיאה"));}
  finally{if(saveInFlightRef.current===saveLockToken)saveInFlightRef.current=null;if(isCurrent())setBusy(false);}
 }
 const vehicleName=id=>{const v=vehicles.find(x=>x.id===id);return v?[v.registration_number,v.make,v.model].filter(Boolean).join(" · "):"לא משויך";};
 const date=value=>value?new Intl.DateTimeFormat("he-IL",{timeZone:"Asia/Jerusalem"}).format(new Date(value+"T12:00:00.000Z")):"לא הוזן";
 if(loading)return <main className="auth-wrap"><section className="auth-card">טוען נגררים...</section></main>;
 return <main className="fleet-home maintenance-page" dir="rtl">
  <header className="fleet-header"><div className="auth-brand"><span><Truck size={24}/></span><div><h1>TruckSafe</h1><small>ניהול נגררים וציוד</small></div></div><div className="drivers-header-actions"><a className="nav-link" href="/"><ArrowRight size={16}/> חזרה ללוח הבקרה</a><button className="secondary-btn" onClick={()=>load(fleet.id)} disabled={busy}><RefreshCw size={15}/> רענון</button></div></header>
  <section className="fleet-content">
   <div className="section-heading"><div><h2>ניהול נגררים</h2><p>רישוי, מידות, משקלים, שיוך לרכב ומסמכי תוקף</p></div>{canManage&&<button className="primary-button" onClick={startAdd}><Plus size={16}/> הוספת נגרר</button>}</div>
   {message&&<div className="auth-message" role="status">{message}</div>}
   {showForm&&canManage&&<section className="fleet-panel" style={{marginBottom:18}}>
    <h3>{editing?"עריכת נגרר":"הוספת נגרר לצי"}</h3>
    <form className="driver-form" onSubmit={save}>
     <div className="driver-form-grid">
      {fields.map(([key,label])=><label key={key}>{label}<input type={key.endsWith("_at")?"date":"text"} inputMode={["year","axle_count"].includes(key)?"numeric":["gross_weight_kg","tare_weight_kg","length_cm","width_cm","height_cm"].includes(key)?"decimal":"text"} value={form[key]} maxLength={key==="registration_number"?32:undefined} onChange={e=>setForm(p=>({...p,[key]:e.target.value}))}/></label>)}
      <label>סוג נגרר<select value={form.trailer_type} onChange={e=>setForm(p=>({...p,trailer_type:e.target.value}))}><option value="general">כללי</option><option value="flatbed">משטח</option><option value="refrigerated">קירור</option><option value="low_loader">מוביל נמוך</option><option value="tanker">מכלית</option><option value="container">מכולה</option><option value="other">אחר</option></select></label>
      <label>רכב גורר משויך<select value={form.assigned_vehicle_id} onChange={e=>setForm(p=>({...p,assigned_vehicle_id:e.target.value}))}><option value="">ללא שיוך קבוע</option>{vehicles.map(v=><option key={v.id} value={v.id}>{[v.registration_number,v.make,v.model].filter(Boolean).join(" · ")}</option>)}</select></label>
      <label>סטטוס<select value={form.status} onChange={e=>setForm(p=>({...p,status:e.target.value}))}><option value="available">זמין</option><option value="assigned">משויך</option>{form.status==="in_use"&&<option value="in_use" disabled>בשימוש — מנוהל אוטומטית</option>}<option value="maintenance">בתחזוקה</option><option value="inactive">לא פעיל</option></select></label>
      <label style={{gridColumn:"1 / -1"}}>הערות<textarea rows={2} value={form.notes} onChange={e=>setForm(p=>({...p,notes:e.target.value}))}/></label>
     </div>
     <div className="driver-form-actions"><button className="primary-btn" disabled={busy}>{busy?"שומר...":"שמירת נגרר"}</button><button type="button" className="secondary-btn" onClick={()=>{setShowForm(false);setEditing(null);setForm(blank);}}>ביטול</button></div>
    </form>
   </section>}
   <section className="fleet-panel"><div className="fleet-panel-head"><div><h3>רשימת נגררים</h3><p>{trailers.length} נגררים רשומים</p></div></div>
    {trailers.length===0?<div className="fleet-empty">עדיין לא נרשמו נגררים בצי.</div>:trailers.map(item=><article className="data-row" key={item.id}>
     <div style={{flex:"1 1 250px"}}><b>{item.registration_number} · {[item.make,item.model].filter(Boolean).join(" ")}</b><p>{item.trailer_type} · {vehicleName(item.assigned_vehicle_id)}</p><p>משקל כולל: {item.gross_weight_kg??"—"} ק״ג · מידות: {item.length_cm??"—"}×{item.width_cm??"—"}×{item.height_cm??"—"} ס״מ · סרנים: {item.axle_count??"—"}</p><p>טסט: {date(item.test_due_at)} · ביטוח: {date(item.insurance_due_at)} · רישיון: {date(item.registration_due_at)}</p></div>
     <span className={item.status==="available"?"status-done":item.status==="inactive"?"status-late":"status-pending"}>{({available:"זמין",assigned:"משויך",in_use:"בשימוש",maintenance:"בתחזוקה",inactive:"לא פעיל"})[item.status]||item.status}</span>
     {canManage&&<button className="secondary-button" onClick={()=>startEdit(item)}><Pencil size={14}/> עריכה</button>}
    </article>)}
   </section>
  </section>
 </main>;
}
