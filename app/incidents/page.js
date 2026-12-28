"use client";

import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { validateFileSignature } from "../../lib/file-signature-validation.mjs";
import { uploadFileToQuarantine, waitForFileScan, createCleanFileSignedUrl } from "../../lib/file-scan-upload.mjs";
const FILE_SCAN_ENABLED = process.env.NEXT_PUBLIC_FILE_SCAN_ENABLED === "true";
import { Truck, ArrowRight, Plus, AlertTriangle, MapPin, LogOut, CheckCircle2 } from "lucide-react";

const emptyForm = { incident_type: "תקלה ברכב", severity: "medium", description: "", location_text: "", driver_id: "", vehicle_id: "" };
const severityLabels = { low: "נמוכה", medium: "בינונית", high: "גבוהה", critical: "קריטית" };
const statusLabels = { open: "פתוח", reported: "דווח", investigating: "בטיפול", resolved: "טופל" };

function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}
async function fingerprintIncidentPhoto(file){
  if(!file)return null;
  try{
    const buffer=await file.arrayBuffer();
    const digest=await globalThis.crypto.subtle.digest("SHA-256",buffer);
    return Array.from(new Uint8Array(digest),byte=>byte.toString(16).padStart(2,"0")).join("");
  }catch{
    return [file.name,file.size,file.type,file.lastModified].join(":");
  }
}

export default function IncidentsPage() {
  const router = useRouter();
  const [session,setSession] = useState(null);
  const [fleet,setFleet] = useState(null);
  const [incidents,setIncidents] = useState([]);
  const [drivers,setDrivers] = useState([]);
  const [vehicles,setVehicles] = useState([]);
  const [form,setForm] = useState(emptyForm);
  const [showForm,setShowForm] = useState(false);
  const [loading,setLoading] = useState(true);
  const [busy,setBusy] = useState(false);
  const [message,setMessage] = useState("");
  const [gps,setGps] = useState({latitude:null,longitude:null});
  const [gpsBusy,setGpsBusy] = useState(false);
  const [photoFile,setPhotoFile] = useState(null);
  const [resolutionNotes,setResolutionNotes] = useState({});
  const authGenerationRef = useRef(0);
  const authUserIdRef = useRef(null);
  const incidentLoadGenerationRef = useRef(0);
  const gpsRequestGenerationRef = useRef(0);
  const incidentCreateRequestRef=useRef(null);
  const incidentSubmitInFlightRef=useRef(null);

  useEffect(() => {
    if (!isSupabaseConfigured) { setMessage("החיבור למסד הנתונים אינו מוגדר."); setLoading(false); return; }
    let alive = true;
    const clearPrivateState = () => {
      authGenerationRef.current += 1;
      incidentLoadGenerationRef.current += 1;
      gpsRequestGenerationRef.current += 1;
      incidentCreateRequestRef.current=null;incidentSubmitInFlightRef.current=null;
      setSession(null); setFleet(null); setIncidents([]); setDrivers([]); setVehicles([]);
      setForm(emptyForm); setShowForm(false); setBusy(false); setMessage("");
      setGps({latitude:null,longitude:null}); setGpsBusy(false); setPhotoFile(null); setResolutionNotes({});
    };
    const initialAuthGeneration = authGenerationRef.current;
    const {data:{subscription}} = supabase.auth.onAuthStateChange((_event,nextSession) => {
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
    withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.").then(async ({data,error}) => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (error || !data.session) { router.replace("/"); return; }
      authUserIdRef.current = data.session.user.id;
      setSession(data.session);
      await loadWorkspace(data.session.user, initialAuthGeneration);
      if (alive && initialAuthGeneration === authGenerationRef.current) setLoading(false);
    }).catch(error => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      setMessage("לא הצלחנו לטעון את אירועי הבטיחות: " + (error?.message || "שגיאה לא ידועה"));
      setLoading(false);
    });
    return () => { alive = false; authGenerationRef.current += 1; incidentLoadGenerationRef.current += 1; gpsRequestGenerationRef.current += 1; subscription.unsubscribe(); };
  },[router]);

  async function loadWorkspace(user, authGeneration = authGenerationRef.current) {
    const { data, error } = await withTimeout(resolveFleetWorkspace(supabase, user.id),12000,"טעינת סביבת הצי ארכה יותר מדי.");
    if (authGeneration !== authGenerationRef.current) return;
    if (error) {
      if (error.code === "AUTH_REQUIRED" || error.code === "NO_FLEET") router.replace("/");
      else setMessage("לא הצלחנו לאמת את הצי: " + error.message);
      return;
    }
    const current = data.fleet;
    setFleet(current);
    await loadIncidents(current.id, authGeneration);
    if (authGeneration !== authGenerationRef.current) return;
    const [d,v] = await withTimeout(Promise.all([
      supabase.from("drivers").select("id,full_name").eq("fleet_id",current.id),
      supabase.from("vehicles").select("id,registration_number").eq("fleet_id",current.id)
    ]),12000,"טעינת רשימות הנהגים והרכבים ארכה יותר מדי.");
    if (authGeneration !== authGenerationRef.current) return;
    if (!d.error) setDrivers(d.data||[]);
    if (!v.error) setVehicles(v.data||[]);
  }

  async function loadIncidents(fleetId, authGeneration = authGenerationRef.current) {
    const requestGeneration = ++incidentLoadGenerationRef.current;
    const isCurrent = () => authGeneration === authGenerationRef.current && requestGeneration === incidentLoadGenerationRef.current;
    const {data,error} = await withTimeout(supabase.from("incidents")
      .select("id,incident_type,severity,description,location_text,latitude,longitude,status,reported_at,resolved_at,driver_id,vehicle_id,photo_path")
      .eq("fleet_id",fleetId).order("reported_at",{ascending:false}),12000,"טעינת אירועי הבטיחות ארכה יותר מדי.");
    if (!isCurrent()) return false;
    if (error) { setMessage("שגיאה בטעינת אירועי הבטיחות: "+error.message); return false; }
    const rows = await Promise.all((data||[]).map(async item => {
      if (!item.photo_path) return item;
      try {
        const signedUrl=FILE_SCAN_ENABLED
          ? await createCleanFileSignedUrl(supabase,"incident-photos",item.photo_path)
          : (await withTimeout(supabase.storage.from("incident-photos").createSignedUrl(item.photo_path,60),10000,"טעינת תמונת האירוע ארכה יותר מדי.")).data?.signedUrl;
        return {...item,photo_url:signedUrl||null};
      } catch { return {...item,photo_url:null}; }
    }));
    if (!isCurrent()) return false;
    setIncidents(rows);
    return true;
  }

  function captureIncidentLocation() {
    if (!navigator.geolocation) { setMessage("המכשיר אינו תומך בקבלת מיקום GPS."); return; }
    const requestGeneration = ++gpsRequestGenerationRef.current;
    const authGeneration = authGenerationRef.current;
    const isCurrent = () => authGeneration === authGenerationRef.current && requestGeneration === gpsRequestGenerationRef.current;
    setGpsBusy(true); setMessage("מקבל מיקום GPS...");
    navigator.geolocation.getCurrentPosition(position => {
      if (!isCurrent()) return;
      const latitude=position.coords.latitude, longitude=position.coords.longitude;
      setGps({latitude,longitude});
      setForm(old=>({...old,location_text:old.location_text||"מיקום GPS"}));
      setGpsBusy(false); setMessage("מיקום האירוע נקלט בהצלחה.");
    }, error => {
      if (!isCurrent()) return;
      setGpsBusy(false);
      setMessage(error.code===1?"לא אושרה הרשאת מיקום. אפשר להזין מיקום ידנית.":"לא ניתן לקבל מיקום כרגע. אפשר להזין מיקום ידנית.");
    }, {enableHighAccuracy:true,timeout:20000,maximumAge:10000});
  }

  async function submitIncident(e) {
    e.preventDefault();
    if (!fleet || !session) return;
    if(incidentSubmitInFlightRef.current)return;
    if (!form.description.trim()) { setMessage("יש לתאר את האירוע לפני השליחה."); return; }
    if (form.driver_id && !drivers.some(driver=>driver.id===form.driver_id)) { setMessage("הנהג שנבחר אינו שייך לצי הפעיל. רענן את הרשימה ובחר נהג תקין."); return; }
    if (form.vehicle_id && !vehicles.some(vehicle=>vehicle.id===form.vehicle_id)) { setMessage("הרכב שנבחר אינו שייך לצי הפעיל. רענן את הרשימה ובחר רכב תקין."); return; }
    if ((gps.latitude == null) !== (gps.longitude == null)) { setMessage("נתוני המיקום אינם מלאים. נסה לקלוט GPS מחדש או נקה את המיקום."); return; }
    const actionAuthGeneration=authGenerationRef.current;
    const requestingUserId=session.user.id;
    const fleetId=fleet.id;
    const isCurrent=()=>actionAuthGeneration===authGenerationRef.current&&requestingUserId===authUserIdRef.current&&requestingUserId===session?.user?.id&&fleetId===fleet?.id;
    const incidentLockToken={};incidentSubmitInFlightRef.current=incidentLockToken;
    setBusy(true);setMessage("");
    let requestStarted=false,preserveLock=false;
    try{
      if(photoFile&&(!["image/jpeg","image/png","image/webp"].includes(photoFile.type)||!Number.isFinite(photoFile.size)||photoFile.size<=0)){
        setMessage("אפשר להעלות תמונה תקינה מסוג JPG, PNG או WEBP בלבד.");return;
      }
      if(photoFile&&photoFile.size>5*1024*1024){setMessage("גודל התמונה המרבי הוא 5MB.");return;}
      if(photoFile&&!(await validateFileSignature(photoFile))){setMessage("תוכן התמונה אינו תואם לסוג הקובץ שהוצהר. בחר JPG, PNG או WEBP תקינים.");return;}
      const photoHash=await fingerprintIncidentPhoto(photoFile);
      if(!isCurrent())return;
      const requestFingerprint=JSON.stringify({
        incident_type:form.incident_type,severity:form.severity,description:form.description.trim(),
        location_text:form.location_text.trim()||null,driver_id:form.driver_id||null,vehicle_id:form.vehicle_id||null,
        latitude:gps.latitude,longitude:gps.longitude,photoHash
      });
      const storageKey="trucksafe:incident-create:"+fleetId+":"+requestingUserId;
      let pending=incidentCreateRequestRef.current;
      if(!pending||pending.storageKey!==storageKey||pending.fingerprint!==requestFingerprint){
        let storedAttempt=null;
        try{
          if(typeof window!=="undefined"){
            const parsed=JSON.parse(window.sessionStorage.getItem(storageKey)||"null");
            if(parsed&&typeof parsed.id==="string"&&typeof parsed.fingerprint==="string")storedAttempt=parsed;
          }
        }catch{}
        const previousAttempt=pending?.storageKey===storageKey?pending:storedAttempt;
        if(previousAttempt&&previousAttempt.fingerprint!==requestFingerprint){
          const ageMs=Date.now()-Number(previousAttempt.createdAt||0);
          if(ageMs<30000){setMessage("דיווח קודם עדיין עשוי להישמר. המתן מעט ורענן לפני שינוי פרטי הדיווח.");return;}
          const {data:previousIncident,error:previousLookupError}=await withTimeout(
            supabase.from("incidents").select("id,created_by").eq("fleet_id",fleetId).eq("id",previousAttempt.id).maybeSingle(),
            10000,
            "בדיקת הדיווח הקודם ארכה יותר מדי."
          );
          if(!isCurrent())return;
          if(previousLookupError)throw previousLookupError;
          if(previousIncident&&previousIncident.created_by===requestingUserId){
            incidentCreateRequestRef.current=null;
            try{if(typeof window!=="undefined")window.sessionStorage.removeItem(storageKey);}catch{}
            setMessage("הדיווח הקודם כבר נשמר. רענן את הרשימה לפני יצירת דיווח חדש.");
            return;
          }
        }
        const stored=storedAttempt?.fingerprint===requestFingerprint?storedAttempt:null;
        const requestId=stored?.id||globalThis.crypto.randomUUID();
        const extension=photoFile?(photoFile.type==="image/png"?"png":photoFile.type==="image/webp"?"webp":"jpg"):null;
        pending={
          fingerprint:requestFingerprint,id:requestId,reportedAt:stored?.reportedAt||new Date().toISOString(),createdAt:stored?.createdAt||Date.now(),
          photoPath:photoFile?(stored?.photoPath||fleetId+"/incidents/"+requestId+"."+extension):null,
          storageKey
        };
        incidentCreateRequestRef.current=pending;
        try{if(typeof window!=="undefined")window.sessionStorage.setItem(storageKey,JSON.stringify(pending));}catch{}
      }
      const requestId=pending.id;
      const photoPath=pending.photoPath;
      requestStarted=true;
      if(photoFile&&photoPath){
        if(FILE_SCAN_ENABLED){
          const scan=await uploadFileToQuarantine(supabase,photoFile,{targetType:"incident_photo",targetId:requestId,requestId});
          const clean=await waitForFileScan(supabase,scan.jobId);
          if(clean.targetPath!==photoPath)throw new Error("נתיב תמונת האירוע אינו תואם לבקשה.");
        }else{
          const {error:uploadError}=await withTimeout(
            supabase.storage.from("incident-photos").upload(photoPath,photoFile,{contentType:photoFile.type,upsert:false}),
            30000,
            "העלאת תמונת האירוע ארכה יותר מדי. ניתן לנסות שוב עם אותם פרטים."
          );
          const duplicateUpload=uploadError&&(uploadError.statusCode==="409"||uploadError.error==="Duplicate"||/already exists|duplicate/i.test(uploadError.message||""));
          if(uploadError&&!duplicateUpload)throw uploadError;
        }
        if(!isCurrent())return;
      }
      const payload={
        id:requestId,fleet_id:fleetId,incident_type:form.incident_type,severity:form.severity,
        description:form.description.trim(),location_text:form.location_text.trim()||null,
        driver_id:form.driver_id||null,vehicle_id:form.vehicle_id||null,
        latitude:gps.latitude,longitude:gps.longitude,photo_path:photoPath,
        status:"open",reported_at:pending.reportedAt,created_by:requestingUserId
      };
      const {error:insertError}=await withTimeout(
        supabase.from("incidents").insert(payload),
        15000,
        "שמירת האירוע ארכה יותר מדי. ניתן לנסות שוב עם אותם פרטים."
      );
      if(!isCurrent())return;
      if(insertError){
        const {data:existing,error:lookupError}=await withTimeout(
          supabase.from("incidents").select("id,fleet_id,created_by,photo_path").eq("fleet_id",fleetId).eq("id",requestId).maybeSingle(),
          10000,
          "אימות שמירת האירוע ארך יותר מדי. מפתח הבקשה נשמר לניסיון חוזר."
        );
        if(!isCurrent())return;
        if(lookupError)throw new Error("לא ניתן לאמת אם האירוע נשמר: "+lookupError.message);
        if(!existing||existing.created_by!==requestingUserId||existing.photo_path!==photoPath)throw insertError;
      }
      if(!isCurrent())return;
      incidentCreateRequestRef.current=null;
      try{if(typeof window!=="undefined")window.sessionStorage.removeItem(storageKey);}catch{}
      setForm(emptyForm);setGps({latitude:null,longitude:null});setPhotoFile(null);setShowForm(false);
      const refreshed=await loadIncidents(fleetId,actionAuthGeneration);
      if(isCurrent())setMessage(refreshed?"האירוע דווח ונשמר במערכת.":"האירוע נשמר, אך הרשימה לא התרעננה. רענן לפני ניסיון נוסף.");
    }catch(error){
      if(isCurrent()){preserveLock=requestStarted;setMessage("דיווח האירוע לא קיבל אישור: "+(error?.message||"שגיאה לא ידועה")+". מפתח הבקשה נשמר כדי למנוע כפילות; רענן את המסך לפני ניסיון חוזר עם אותם פרטים.");}
    }finally{
      if(!preserveLock&&incidentSubmitInFlightRef.current===incidentLockToken)incidentSubmitInFlightRef.current=null;
      if(isCurrent())setBusy(false);
    }
  }

  async function resolveIncident(incident) {
    if (!fleet || !["owner","fleet_manager","safety_manager"].includes(fleet.role)) {
      setMessage("אין לחשבון שלך הרשאה לסמן אירוע כטופל."); return;
    }
    const resolutionNote=(resolutionNotes[incident.id]||"").trim();
    if(resolutionNote.length<5){setMessage("יש לתעד את אופן הטיפול באירוע (לפחות 5 תווים).");return;}
    if(resolutionNote.length>1000){setMessage("תיעוד הטיפול מוגבל ל-1,000 תווים.");return;}
    const actionAuthGeneration=authGenerationRef.current,requestingUserId=authUserIdRef.current;
    const isCurrent=()=>actionAuthGeneration===authGenerationRef.current&&requestingUserId===authUserIdRef.current;
    setBusy(true); setMessage("");
    try {
      const {error} = await withTimeout(supabase.from("incidents").update({status:"resolved",resolution_notes:resolutionNote}).eq("id",incident.id).eq("fleet_id",fleet.id),12000,"עדכון האירוע ארך יותר מדי.");
      if(!isCurrent())return;
      if(error)throw error;
      const refreshed=await loadIncidents(fleet.id,actionAuthGeneration);
      if(isCurrent()){
        setResolutionNotes(current=>({...current,[incident.id]:""}));
        setMessage(refreshed?"האירוע סומן כטופל ותיעוד הטיפול נשמר.":"האירוע סומן כטופל, אך הרשימה לא התרעננה. רענן לפני ניסיון נוסף.");
      }
    } catch(error) {
      if(isCurrent())setMessage("עדכון האירוע לא קיבל אישור: "+(error?.message||"שגיאה לא ידועה"));
    } finally { if(isCurrent())setBusy(false); }
  }

  async function signOut() { await supabase.auth.signOut(); router.replace("/"); }

  if (loading) return <main className="auth-wrap"><section className="auth-card">טוען אירועי בטיחות...</section></main>;

  return <main className="fleet-home" dir="rtl">
    <header className="fleet-header">
      <div className="auth-brand"><span><Truck size={24}/></span><div><h1>TruckSafe</h1><small>ניהול צי חכם</small></div></div>
      <div className="drivers-header-actions"><a className="nav-link" href="/"><ArrowRight size={16}/> לוח הבקרה</a><a className="nav-link" href="/tasks">משימות ונסיעות</a><button className="logout-btn" onClick={signOut}><LogOut size={16}/> יציאה</button></div>
    </header>
    <section className="fleet-content">
      <div className="fleet-welcome"><div><small>בטיחות ותחקור</small><h2>אירועי בטיחות</h2><p>{fleet?.name||"הצי שלך"} · {incidents.filter(i=>i.status!=="resolved").length} אירועים פתוחים</p></div><span className="role-pill"><AlertTriangle size={14}/> דיווח ומעקב</span></div>
      {message && <div className="auth-message">{message}</div>}
      <section className="fleet-panel">
        <div className="fleet-panel-head"><div><h3>דיווח אירוע חדש</h3><p>תעד תאונה, תקלה או מפגע בטיחותי</p></div><button className="primary-btn" onClick={()=>{setShowForm(!showForm);setMessage("");}}><Plus size={16}/> דיווח אירוע</button></div>
        {showForm && <form className="driver-form" onSubmit={submitIncident}>
          <div className="driver-form-title">פרטי האירוע</div>
          <div className="driver-form-grid">
            <label>סוג האירוע<select value={form.incident_type} onChange={e=>setForm({...form,incident_type:e.target.value})}><option>תקלה ברכב</option><option>תאונת דרכים</option><option>כמעט תאונה</option><option>מפגע בדרך</option><option>פגיעה במטען</option><option>אחר</option></select></label>
            <label>חומרה<select value={form.severity} onChange={e=>setForm({...form,severity:e.target.value})}><option value="low">נמוכה</option><option value="medium">בינונית</option><option value="high">גבוהה</option><option value="critical">קריטית</option></select></label>
            <label>נהג מעורב<select value={form.driver_id} onChange={e=>setForm({...form,driver_id:e.target.value})}><option value="">לא נבחר נהג</option>{drivers.map(d=><option key={d.id} value={d.id}>{d.full_name}</option>)}</select></label>
            <label>רכב מעורב<select value={form.vehicle_id} onChange={e=>setForm({...form,vehicle_id:e.target.value})}><option value="">לא נבחר רכב</option>{vehicles.map(v=><option key={v.id} value={v.id}>{v.registration_number}</option>)}</select></label>
            <label className="task-wide">מיקום האירוע<input value={form.location_text} onChange={e=>setForm({...form,location_text:e.target.value})} placeholder="כתובת, כביש או נקודת ציון"/></label>
            <div className="task-wide"><button type="button" className="secondary-btn" disabled={gpsBusy} onClick={captureIncidentLocation}><MapPin size={14}/>{gpsBusy?"מקבל מיקום...":"צרף מיקום GPS נוכחי"}</button>{gps.latitude!==null&&<small>נקלט: {gps.latitude.toFixed(6)}, {gps.longitude.toFixed(6)}</small>}</div>
            <label className="task-wide">תמונה מהאירוע (לא חובה)<input type="file" accept="image/jpeg,image/png,image/webp" onChange={e=>{const file=e.target.files?.[0]||null;if(file&&(!Number.isFinite(file.size)||file.size<=0||file.size>5*1024*1024||!["image/jpeg","image/png","image/webp"].includes(file.type))){setPhotoFile(null);e.target.value="";setMessage("אפשר לצרף JPG, PNG או WEBP עד 5MB.");}else setPhotoFile(file);}}/><small>קובץ תמונה בלבד, עד 5MB. התמונה נשמרת באופן פרטי.</small></label>
            <label className="task-wide">תיאור האירוע *<textarea required rows="4" value={form.description} onChange={e=>setForm({...form,description:e.target.value})} placeholder="מה קרה? האם יש נפגעים או נזק?"/></label>
          </div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={busy}>{busy?"שומר...":"שליחת דיווח"}</button><button type="button" className="secondary-btn" onClick={()=>setShowForm(false)}>ביטול</button></div>
        </form>}
      </section>
      <section className="fleet-panel">
        <div className="fleet-panel-head"><div><h3>יומן אירועים</h3><p>דיווחים אחרונים וסטטוס הטיפול</p></div><span className="role-pill">{incidents.length} דיווחים</span></div>
        {incidents.length===0 ? <div className="fleet-empty"><AlertTriangle size={28}/><p>אין עדיין אירועי בטיחות בצי.</p><span>אפשר לדווח על אירוע חדש באמצעות הכפתור למעלה.</span></div> :
          <div className="task-list">{incidents.map(item=><article className="task-card" key={item.id}>
            <div className="task-card-top"><div><b>{item.incident_type}</b><small>{item.reported_at?new Date(item.reported_at).toLocaleString("he-IL"):"מועד לא צוין"}</small></div><span className={"task-status "+(item.status==="resolved"?"task-completed":"task-in_progress")}>{statusLabels[item.status]||item.status}</span></div>
            <div className="task-assignees"><span>חומרה: {severityLabels[item.severity]||item.severity}</span>{item.location_text&&<span><MapPin size={13}/>{item.location_text}</span>}</div>
            {item.latitude!=null&&item.longitude!=null&&<div className="task-assignees"><a className="nav-link" target="_blank" rel="noreferrer" href={"https://www.google.com/maps?q="+item.latitude+","+item.longitude}>פתיחת מיקום האירוע במפה</a></div>}
            <p className="task-description">{item.description}</p>
            {item.photo_url&&<div className="task-assignees"><a className="nav-link" href={item.photo_url} target="_blank" rel="noreferrer">צפייה בתמונת האירוע</a></div>}
            {item.driver_id&&<div className="task-assignees"><span>נהג: {drivers.find(d=>d.id===item.driver_id)?.full_name||"לא ידוע"}</span></div>}
            {item.vehicle_id&&<div className="task-assignees"><span>רכב: {vehicles.find(v=>v.id===item.vehicle_id)?.registration_number||"לא ידוע"}</span></div>}
            {canResolveIncidents&&item.status!=="resolved"&&<div className="task-actions" style={{display:"grid",gap:8}}>
              <label>תיעוד הטיפול (חובה, 5–1,000 תווים)<textarea rows={2} maxLength={1000} value={resolutionNotes[item.id]||""} onChange={e=>setResolutionNotes(current=>({...current,[item.id]:e.target.value}))} placeholder="מה נעשה כדי לטפל באירוע?"/></label>
              <button className="primary-btn" disabled={busy} onClick={()=>resolveIncident(item)}><CheckCircle2 size={14}/> שמירת תיעוד וסימון כטופל</button>
            </div>}
          </article>)}</div>}
      </section>
      <p className="fleet-foot">TruckSafe Fleet V1 · דיווחי הבטיחות נשמרים במסד הנתונים של הצי</p>
    </section>
  </main>;
}
