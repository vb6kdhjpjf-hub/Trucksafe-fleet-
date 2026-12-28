"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { getIsraelCalendarDate, differenceInCalendarDays } from "../../lib/israel-date.mjs";
import { validateFileSignature } from "../../lib/file-signature-validation.mjs";
import { uploadFileToQuarantine, waitForFileScan, createCleanFileSignedUrl } from "../../lib/file-scan-upload.mjs";
const FILE_SCAN_ENABLED = process.env.NEXT_PUBLIC_FILE_SCAN_ENABLED === "true";
import { Truck, ArrowRight, FileText, Upload, ShieldCheck, Archive, ExternalLink, RefreshCw } from "lucide-react";

const BUCKET = "fleet-compliance-documents";
const MAX_FILE_BYTES = 10 * 1024 * 1024;
const MIME_TYPES = ["application/pdf", "image/jpeg", "image/png", "image/webp"];

async function fingerprintComplianceFile(file){
  const buffer=await file.arrayBuffer();
  if(globalThis.crypto?.subtle){
    const digest=await globalThis.crypto.subtle.digest("SHA-256",buffer);
    return Array.from(new Uint8Array(digest),byte=>byte.toString(16).padStart(2,"0")).join("");
  }
  return [file.name,file.size,file.type,file.lastModified||0].join(":");
}

function withTimeout(promise, ms, message) {
  let timer;
  return Promise.race([
    Promise.resolve(promise),
    new Promise((_, reject) => { timer = setTimeout(() => reject(new Error(message)), ms); })
  ]).finally(() => clearTimeout(timer));
}

async function fetchAllRows(queryFactory,pageSize=500,maxRows=10000){
  const rows=[];
  for(let offset=0;offset<maxRows;offset+=pageSize){
    const {data,error}=await queryFactory().range(offset,Math.min(offset+pageSize-1,maxRows-1));
    if(error)throw error;
    const page=data||[];
    rows.push(...page);
    if(page.length<pageSize)return {data:rows,error:null};
  }
  const {data:overflow,error:overflowError}=await queryFactory().range(maxRows,maxRows);
  if(overflowError)throw overflowError;
  if((overflow||[]).length)throw new Error("היקף הרשומות עבר את מגבלת הטעינה הבטוחה. יש להשתמש בסינון לפי צי/תאריך או בייצוא מנהלי.");
  return {data:rows,error:null};
}
const TYPE_OPTIONS = {
  vehicle: [
    ["vehicle_test", "אישור טסט"], ["vehicle_insurance", "ביטוח רכב"],
    ["other", "מסמך אחר"]
  ],
  driver: [
    ["driver_license", "רישיון נהיגה"], ["driver_permit", "היתר נהיגה"], ["driver_medical_certificate", "אישור רפואי"],
    ["other", "מסמך אחר"]
  ],
  trailer: [
    ["trailer_registration", "רישיון נגרר"], ["trailer_test", "אישור טסט לנגרר"], ["trailer_insurance", "ביטוח נגרר"],
    ["other", "מסמך אחר"]
  ],
  maintenance: [
    ["maintenance_invoice", "חשבונית טיפול / תיקון"], ["maintenance_warranty", "אחריות / כתב שירות"], ["other", "מסמך אחר"]
  ],
  equipment: [
    ["equipment_manual", "ספר יצרן / הוראות ציוד"], ["equipment_certificate", "תעודת ציוד"], ["other", "מסמך אחר"]
  ]
};

export default function DocumentsPage() {
  const router = useRouter();
  const [loading,setLoading]=useState(true), [busy,setBusy]=useState(false);
  const [fleet,setFleet]=useState(null), [session,setSession]=useState(null);
  const [vehicles,setVehicles]=useState([]), [drivers,setDrivers]=useState([]), [trailers,setTrailers]=useState([]), [maintenanceRecords,setMaintenanceRecords]=useState([]);
  const [documents,setDocuments]=useState([]), [auditEvents,setAuditEvents]=useState([]), [message,setMessage]=useState("");
  const [entityType,setEntityType]=useState("vehicle"), [entityId,setEntityId]=useState("");
  const [documentType,setDocumentType]=useState("vehicle_test"), [title,setTitle]=useState("");
  const [documentNumber,setDocumentNumber]=useState(""), [issuedAt,setIssuedAt]=useState(""), [expiresAt,setExpiresAt]=useState("");
  const [file,setFile]=useState(null), [reviewId,setReviewId]=useState(""), [reviewNote,setReviewNote]=useState("");
  const [pendingTarget,setPendingTarget]=useState(null);
  const authGenerationRef=useRef(0), authUserIdRef=useRef(null), loadGenerationRef=useRef(0), uploadInFlightRef=useRef(null),documentActionInFlightRef=useRef(null);

  const canManage = ["owner","fleet_manager","safety_manager"].includes(fleet?.role);
  const entityRows = entityType==="vehicle" || entityType==="equipment" ? vehicles : entityType==="driver" ? drivers : entityType==="trailer" ? trailers : maintenanceRecords;
  const entityLabel = item => entityType==="vehicle"
    ? [item.registration_number,item.make,item.model].filter(Boolean).join(" · ")
    : entityType==="driver" ? item.full_name : entityType==="maintenance" ? [item.maintenance_type,vehicles.find(v=>v.id===item.vehicle_id)?.registration_number,item.scheduled_at].filter(Boolean).join(" · ") : [item.registration_number,item.make,item.model].filter(Boolean).join(" · ");

  async function load(fleetId, role, authGeneration=authGenerationRef.current) {
    const requestGeneration=++loadGenerationRef.current;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadGenerationRef.current;
    const auditQuery=["owner","fleet_manager","safety_manager"].includes(role)
      ? supabase.from("fleet_compliance_document_audit").select("id,document_id,event_type,actor_id,details,created_at").eq("fleet_id",fleetId).order("created_at",{ascending:false}).limit(50)
      : Promise.resolve({data:[],error:null});
    const [v,d,t,m,docs,audit] = await withTimeout(Promise.all([
      fetchAllRows(()=>supabase.from("vehicles").select("id,registration_number,make,model,status,test_due_at,insurance_due_at,registration_due_at,registration_verification_status,registration_document_path").eq("fleet_id",fleetId).order("registration_number").order("id")),
      fetchAllRows(()=>supabase.from("drivers").select("id,full_name,license_number,license_class,license_expires_at,status").eq("fleet_id",fleetId).order("full_name").order("id")),
      fetchAllRows(()=>supabase.from("trailers").select("id,registration_number,make,model,test_due_at,insurance_due_at,registration_due_at,status,assigned_vehicle_id,gross_weight_kg,tare_weight_kg,length_cm,width_cm,height_cm,axle_count").eq("fleet_id",fleetId).order("registration_number").order("id")),
      fetchAllRows(()=>supabase.from("maintenance_records").select("id,vehicle_id,maintenance_type,scheduled_at,completed_at").eq("fleet_id",fleetId).order("created_at",{ascending:false}).order("id")),
      fetchAllRows(()=>supabase.from("fleet_compliance_documents").select("id,fleet_id,entity_type,vehicle_id,driver_id,trailer_id,maintenance_record_id,document_type,title,file_path,original_filename,mime_type,file_size_bytes,document_number,issued_at,expires_at,verification_status,verified_at,verified_by,verification_note,rejection_reason,uploaded_at,archived_at").eq("fleet_id",fleetId).is("archived_at",null).order("uploaded_at",{ascending:false}).order("id")),
      auditQuery
    ]),30000,"טעינת נתוני הצי ארכה יותר מדי. בדוק את החיבור ונסה לרענן.");
    if(!isCurrent())return;
    const error=v.error||d.error||t.error||m.error||docs.error||audit.error;
    if(error) throw error;
    setVehicles(v.data||[]);setDrivers(d.data||[]);setTrailers(t.data||[]);setMaintenanceRecords(m.data||[]);setDocuments(docs.data||[]);setAuditEvents(audit.data||[]);
    if(!entityId) {
      const initial=entityType==="vehicle"||entityType==="equipment"?v.data?.[0]?.id:entityType==="driver"?d.data?.[0]?.id:entityType==="trailer"?t.data?.[0]?.id:m.data?.[0]?.id;
      if(initial)setEntityId(initial);
    }
  }

  useEffect(()=>{
    if(!isSupabaseConfigured){setMessage("החיבור למסד הנתונים אינו מוגדר.");setLoading(false);return;}
    let alive=true;
    const clearPrivateState=()=>{
      authGenerationRef.current+=1;loadGenerationRef.current+=1;uploadInFlightRef.current=null;documentActionInFlightRef.current=null;
      setFleet(null);setSession(null);setVehicles([]);setDrivers([]);setTrailers([]);setMaintenanceRecords([]);setDocuments([]);setAuditEvents([]);
      setEntityType("vehicle");setEntityId("");setDocumentType("vehicle_test");setFile(null);setTitle("");setDocumentNumber("");setIssuedAt("");setExpiresAt("");setReviewId("");setReviewNote("");setPendingTarget(null);setBusy(false);setLoading(true);setMessage("");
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
    (async()=>{
      try{
        const {data,error}=await withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.");
        if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
        if(error||!data.session){router.replace("/");return;}
        authUserIdRef.current=data.session.user.id;
        setSession(data.session);
        const {data:workspace,error:workspaceError}=await withTimeout(resolveFleetWorkspace(supabase,data.session.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
        if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
        if(workspaceError||!workspace?.fleet){router.replace("/");return;}
        setFleet(workspace.fleet);
        await load(workspace.fleet.id,workspace.fleet.role,initialAuthGeneration);
      }catch(error){if(alive&&initialAuthGeneration===authGenerationRef.current)setMessage("טעינת מרכז המסמכים נכשלה: "+(error?.message||"שגיאה"));}
      finally{if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);}
    })();
    return()=>{alive=false;authGenerationRef.current+=1;loadGenerationRef.current+=1;subscription.unsubscribe();};
  },[router]);

  useEffect(()=>{
    const options=TYPE_OPTIONS[entityType]||[];
    setDocumentType(options[0]?.[0]||"other");
    const rows=entityType==="vehicle"||entityType==="equipment"?vehicles:entityType==="driver"?drivers:entityType==="trailer"?trailers:maintenanceRecords;
    const target=pendingTarget?.entityType===entityType?pendingTarget:null;
    setEntityId(target?.entityId||rows[0]?.id||"");
    setDocumentType(target?.documentType||options[0]?.[0]||"other");
    if(target)setPendingTarget(null);
    setFile(null);setTitle("");setDocumentNumber("");setIssuedAt("");setExpiresAt("");
  },[entityType]);

  const entityMap=useMemo(()=>({
    vehicle:Object.fromEntries(vehicles.map(x=>[x.id,[x.registration_number,x.make,x.model].filter(Boolean).join(" · ")])),
    equipment:Object.fromEntries(vehicles.map(x=>[x.id,[x.registration_number,x.make,x.model].filter(Boolean).join(" · ")])),
    driver:Object.fromEntries(drivers.map(x=>[x.id,x.full_name])),
    trailer:Object.fromEntries(trailers.map(x=>[x.id,[x.registration_number,x.make,x.model].filter(Boolean).join(" · ")])),
    maintenance:Object.fromEntries(maintenanceRecords.map(x=>[x.id,[x.maintenance_type,vehicles.find(v=>v.id===x.vehicle_id)?.registration_number,x.scheduled_at].filter(Boolean).join(" · ")]))
  }),[vehicles,drivers,trailers,maintenanceRecords]);

  const complianceAlerts=useMemo(()=>{
    const today=getIsraelCalendarDate();
    const alerts=[];
    const findComplianceDocument=(entityType,entityId,documentType,dueDate=null)=>{
      const candidates=documents.filter(doc=>doc.entity_type===entityType&&
        (doc.vehicle_id===entityId||doc.driver_id===entityId||doc.trailer_id===entityId)&&
        doc.document_type===documentType&&!doc.archived_at);
      return candidates.find(doc=>doc.verification_status==="verified"&&(!dueDate||doc.expires_at===dueDate))||candidates[0]||null;
    };
    const add=(entityType,entityId,entityName,documentType,label,dueDate,document,legacy=false)=>{
      let severity="ok",message="בתוקף";
      if(legacy){
        if(!document){severity="missing";message="מסמך רישוי הרכב טרם אומת";}
      }else if(!document||document.verification_status!=="verified"){
        severity="missing";message="חסר מסמך מאומת";
      }
      const expiry=dueDate||document?.expires_at||null;
      if(!dueDate){severity="missing";message="תאריך התוקף חסר בכרטיס הפריט";}
      if(document&&dueDate&&document.expires_at!==dueDate){severity="missing";message="תאריך התוקף אינו תואם למסמך המאומת";}
      if(!expiry){if(severity==="ok"){severity="missing";message="חסר תאריך תוקף";}}
      else{
        const days=differenceInCalendarDays(expiry,today);
        if(days<0){severity="expired";message="פג תוקף";}
        else if(days<=30&&severity==="ok"){severity="soon";message="יפוג בתוך "+days+" ימים";}
      }
      if(severity!=="ok")alerts.push({entityType,entityId,entityName,documentType,label,message,severity,legacy});
    };
    for(const v of vehicles){
      const name=[v.registration_number,v.make,v.model].filter(Boolean).join(" · ");
      const test=findComplianceDocument("vehicle",v.id,"vehicle_test",v.test_due_at);
      const insurance=findComplianceDocument("vehicle",v.id,"vehicle_insurance",v.insurance_due_at);
      add("vehicle",v.id,name,"vehicle_test","טסט",v.test_due_at,test);
      add("vehicle",v.id,name,"vehicle_insurance","ביטוח",v.insurance_due_at,insurance);
      add("vehicle",v.id,name,"vehicle_registration","רישיון רכב",v.registration_due_at,v.registration_verification_status==="verified"&&v.registration_document_path?{verification_status:"verified",expires_at:v.registration_due_at}:null,true);
      if(!["available","assigned"].includes(v.status))alerts.push({entityType:"vehicle",entityId:v.id,entityName:name,documentType:null,label:"סטטוס רכב",message:v.status==="on_trip"?"הרכב כבר בנסיעה פעילה":v.status==="maintenance"?"הרכב בתחזוקה":"הרכב אינו פעיל",severity:"missing",legacy:false});
    }
    for(const d of drivers){
      const document=findComplianceDocument("driver",d.id,"driver_license",d.license_expires_at);
      add("driver",d.id,d.full_name,"driver_license","רישיון נהיגה",d.license_expires_at,document);
      for(const [optionalType,optionalLabel] of [["driver_permit","היתר נהיגה"],["driver_medical_certificate","תעודה רפואית"]]){
        const optionalDocument=findComplianceDocument("driver",d.id,optionalType);
        if(optionalDocument)add("driver",d.id,d.full_name,optionalType,optionalLabel,optionalDocument.expires_at,optionalDocument);
      }
      if(d.status!=="active")alerts.push({entityType:"driver",entityId:d.id,entityName:d.full_name,documentType:"driver_license",label:"סטטוס נהג",message:"הנהג אינו פעיל",severity:"missing",legacy:false});
    }
    for(const t of trailers){
      const name=[t.registration_number,t.make,t.model].filter(Boolean).join(" · ");
      const registration=findComplianceDocument("trailer",t.id,"trailer_registration",t.registration_due_at);
      const test=findComplianceDocument("trailer",t.id,"trailer_test",t.test_due_at);
      const insurance=findComplianceDocument("trailer",t.id,"trailer_insurance",t.insurance_due_at);
      add("trailer",t.id,name,"trailer_registration","רישיון נגרר",t.registration_due_at,registration);
      add("trailer",t.id,name,"trailer_test","טסט נגרר",t.test_due_at,test);
      add("trailer",t.id,name,"trailer_insurance","ביטוח נגרר",t.insurance_due_at,insurance);
      if(t.status==="in_use"||t.status==="inactive"||t.status==="maintenance"||(t.status==="assigned"&&!t.assigned_vehicle_id))alerts.push({entityType:"trailer",entityId:t.id,entityName:name,documentType:"trailer_registration",label:"סטטוס נגרר",message:t.status==="in_use"?"הנגרר בשימוש ואינו זמין לנסיעה חדשה":t.status==="maintenance"?"הנגרר בתחזוקה":t.status==="assigned"?"הנגרר מסומן כמשויך אך לא הוגדר לו רכב גורר":"הנגרר אינו פעיל",severity:"missing",legacy:false});
      if(!t.gross_weight_kg||t.tare_weight_kg==null||!t.length_cm||!t.width_cm||!t.height_cm||!t.axle_count)alerts.push({entityType:"trailer",entityId:t.id,entityName:name,documentType:null,label:"נתוני נגרר",message:"חסרים משקל או מידות הנדרשים לבדיקת שילוב גרירה",severity:"missing",legacy:false});
    }
    const order={expired:0,missing:1,soon:2};
    return alerts.sort((a,b)=>order[a.severity]-order[b.severity]);
  },[vehicles,drivers,trailers,documents]);

  function selectAlert(alert){
    if(alert.legacy){setMessage("לרישיון רכב יש תהליך אימות ייעודי בכרטיס הרכב. פתח את ניהול הרכבים בלוח הבקרה והשלם את ההעלאה והאישור.");return;}
    if(!alert.documentType){setMessage("יש להשלים את פרטי הנגרר במסך ניהול נגררים.");return;}
    const target={entityType:alert.entityType,entityId:alert.entityId,documentType:alert.documentType};
    if(alert.entityType===entityType){setEntityId(alert.entityId);setDocumentType(alert.documentType);}
    else{setPendingTarget(target);setEntityType(alert.entityType);}
    setMessage("הטופס מוכן להשלמת המסמך. בחר קובץ והעלה אותו; לאחר מכן מנהל מורשה יוכל לבדוק ולאשר אותו.");
    // The form is below the alert list; bring it into view so the action is visible on mobile.
    document.getElementById("document-upload-panel")?.scrollIntoView({ behavior: "smooth", block: "start" });
  }

  function documentEntityName(doc){
    const id=doc.vehicle_id||doc.driver_id||doc.trailer_id||doc.maintenance_record_id;
    return entityMap[doc.entity_type]?.[id]||"פריט לא מזוהה";
  }
  function formatDate(value){return value?new Intl.DateTimeFormat("he-IL",{timeZone:"Asia/Jerusalem"}).format(new Date(value+"T12:00:00.000Z")):"לא הוזן";}
  function expiryLabel(doc){
    if(!doc.expires_at)return "ללא תאריך תפוגה";
    const days=differenceInCalendarDays(doc.expires_at,getIsraelCalendarDate());
    if(days<0)return "פג תוקף";
    if(days<=30)return "יפוג בתוך "+days+" ימים";
    return "בתוקף עד "+formatDate(doc.expires_at);
  }

  async function uploadDocument(e){
    e.preventDefault();
    if(!fleet||!session?.user?.id||!canManage||busy||uploadInFlightRef.current)return;
    const authGeneration=authGenerationRef.current,requestingUserId=session.user.id,fleetId=fleet.id;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestingUserId===authUserIdRef.current;
    if(!entityId){setMessage("יש לבחור רכב, נהג או נגרר.");return;}
    if(!file){setMessage("יש לבחור קובץ להעלאה.");return;}
    if(file.name.length>255){setMessage("שם הקובץ ארוך מדי. יש לבחור שם עד 255 תווים.");return;}
    if(title.trim().length>160){setMessage("שם המסמך יכול להכיל עד 160 תווים.");return;}
    if(documentNumber.trim().length>128){setMessage("מספר המסמך יכול להכיל עד 128 תווים.");return;}
    if(file.size<1||file.size>MAX_FILE_BYTES){setMessage("גודל הקובץ חייב להיות עד 10MB.");return;}
    if(!MIME_TYPES.includes(file.type)){setMessage("ניתן להעלות PDF, JPG, PNG או WEBP בלבד.");return;}
    if(!(await validateFileSignature(file))){setMessage("תוכן הקובץ אינו תואם לסוג הקובץ שהוצהר. בחר PDF או תמונה תקינים.");return;}
    if(issuedAt&&issuedAt>getIsraelCalendarDate()){setMessage("תאריך ההנפקה אינו יכול להיות בעתיד.");return;}
    const requiresExpiry=["vehicle_test","vehicle_insurance","driver_license","driver_permit","driver_medical_certificate","trailer_registration","trailer_test","trailer_insurance"].includes(documentType);
    if(requiresExpiry&&!expiresAt){setMessage("למסמך זה חובה להזין תאריך תוקף.");return;}
    if(issuedAt&&expiresAt&&expiresAt<issuedAt){setMessage("תאריך התפוגה אינו יכול להיות לפני תאריך ההנפקה.");return;}
    const uploadLockToken={};uploadInFlightRef.current=uploadLockToken;setBusy(true);setMessage("");
    let storageUploadAttempted=false,databaseInsertAttempted=false,preserveUploadLock=false;
    let storageKey=null,path=null;
    try{
      const fileHash=await fingerprintComplianceFile(file);
      if(!isCurrent())return;
      const requestFingerprint=JSON.stringify({
        fleetId,requestingUserId,entityType,entityId,documentType,title:title.trim(),
        documentNumber:documentNumber.trim()||null,issuedAt:issuedAt||null,expiresAt:expiresAt||null,fileHash
      });
      storageKey="trucksafe:compliance-document-upload:"+fleetId+":"+requestingUserId;
      let storedAttempt=null;
      try{
        if(typeof window!=="undefined"){
          const parsed=JSON.parse(window.sessionStorage.getItem(storageKey)||"null");
          if(parsed&&typeof parsed.id==="string"&&typeof parsed.path==="string"&&typeof parsed.fingerprint==="string")storedAttempt=parsed;
        }
      }catch{}
      if(storedAttempt&&storedAttempt.fingerprint!==requestFingerprint){
        const ageMs=Date.now()-Number(storedAttempt.createdAt||0);
        if(ageMs<120000){
          preserveUploadLock=true;
          if(isCurrent())setMessage("העלאה קודמת עדיין עשויה להישמר. רענן ובדוק אם המסמך מופיע לפני שינוי פרטים או ניסיון נוסף.");
          return;
        }
        const {data:previous,error:previousLookupError}=await withTimeout(
          supabase.from("fleet_compliance_documents").select("id,file_path").eq("id",storedAttempt.id).eq("fleet_id",fleetId).maybeSingle(),
          10000,
          "בדיקת העלאת המסמך הקודמת ארכה יותר מדי."
        );
        if(!isCurrent())return;
        if(previousLookupError){
          preserveUploadLock=true;
          setMessage("לא ניתן לבדוק אם ההעלאה הקודמת נשמרה. רענן ובדוק לפני ניסיון נוסף.");
          return;
        }
        if(previous?.file_path===storedAttempt.path){
          try{window.sessionStorage.removeItem(storageKey);}catch{}
          await load(fleetId,fleet.role,authGeneration);
          if(isCurrent())setMessage("המסמך מהניסיון הקודם כבר נשמר. אפשר להתחיל העלאה חדשה.");
          return;
        }
        try{window.sessionStorage.removeItem(storageKey);}catch{}
        storedAttempt=null;
      }
      const matchingAttempt=storedAttempt?.fingerprint===requestFingerprint?storedAttempt:null;
      const documentId=matchingAttempt?.id||globalThis.crypto.randomUUID();
      const safeFileName=file.name.normalize("NFKD").replace(/[^a-zA-Z0-9._-]/g,"_").slice(-100)||"evidence";
      const legacyFileName=file.name.replace(/[^a-zA-Z0-9._-]/g,"_");
      path=FILE_SCAN_ENABLED
        ?[fleetId,entityType,entityId,documentId,safeFileName].join("/")
        :(matchingAttempt?.path||[fleetId,entityType,entityId,documentId,legacyFileName].join("/"));
      const attempt={id:documentId,path,fingerprint:requestFingerprint,createdAt:matchingAttempt?.createdAt||Date.now()};
      try{if(typeof window!=="undefined")window.sessionStorage.setItem(storageKey,JSON.stringify(attempt));}catch{}
      storageUploadAttempted=true;
      if(FILE_SCAN_ENABLED){
        const scan=await uploadFileToQuarantine(supabase,file,{targetType:"compliance_document",targetId:entityId,entityType,requestId:documentId});
        const clean=await waitForFileScan(supabase,scan.jobId);
        path=clean.targetPath;
        attempt.path=path;
        try{if(typeof window!=="undefined")window.sessionStorage.setItem(storageKey,JSON.stringify(attempt));}catch{}
      }else{
       const {error:uploadError}=await withTimeout(
        supabase.storage.from(BUCKET).upload(path,file,{contentType:file.type,upsert:false}),
        30000,
        "העלאת הקובץ ארכה יותר מדי. רענן ובדוק לפני ניסיון נוסף."
       );
       if(uploadError){
        const duplicateUpload=Number(uploadError.statusCode)===409||uploadError.error==="Duplicate"||/already exists|duplicate/i.test(uploadError.message||"");
        if(!duplicateUpload){
          const status=Number(uploadError.statusCode);
          const definitiveStorageRejection=Number.isFinite(status)&&status>=400&&status<500;
          if(!definitiveStorageRejection){
            preserveUploadLock=true;
            if(isCurrent())setMessage("תוצאת העלאת הקובץ אינה ודאית. הקובץ עשוי להישמר; רענן ובדוק לפני ניסיון נוסף.");
            return;
          }
          try{if(typeof window!=="undefined")window.sessionStorage.removeItem(storageKey);}catch{}
          throw uploadError;
        }
       }
      }
      if(!isCurrent())return;
      const payload={
        id:documentId,fleet_id:fleetId,entity_type:entityType,
        vehicle_id:entityType==="vehicle"||entityType==="equipment"?entityId:null,
        driver_id:entityType==="driver"?entityId:null,
        trailer_id:entityType==="trailer"?entityId:null,
        maintenance_record_id:entityType==="maintenance"?entityId:null,
        document_type:documentType,title:title.trim()||TYPE_OPTIONS[entityType].find(x=>x[0]===documentType)?.[1]||"מסמך",
        file_path:path,original_filename:file.name,mime_type:file.type,file_size_bytes:file.size,
        document_number:documentNumber.trim()||null,issued_at:issuedAt||null,expires_at:expiresAt||null,
        uploaded_by:requestingUserId
      };
      databaseInsertAttempted=true;
      const {error:insertError}=await withTimeout(
        supabase.from("fleet_compliance_documents").insert(payload),
        20000,
        "שמירת פרטי המסמך ארכה יותר מדי. רענן ובדוק לפני ניסיון נוסף."
      );
      if(!isCurrent())return;
      if(insertError){
        const {data:existing,error:lookupError}=await withTimeout(
          supabase.from("fleet_compliance_documents").select("id,file_path").eq("id",documentId).eq("fleet_id",fleetId).maybeSingle(),
          10000,
          "אימות שמירת המסמך ארך יותר מדי."
        );
        if(!isCurrent())return;
        if(lookupError){
          preserveUploadLock=true;
          setMessage("לא ניתן לוודא אם המסמך נשמר. הקובץ נשמר מטעמי בטיחות; רענן ובדוק לפני ניסיון נוסף.");
          return;
        }
        if(existing?.file_path!==path){
          const definitiveDatabaseRejection=typeof insertError.code==="string"&&/^(22|23|42|42501)/.test(insertError.code);
          if(!existing&&!definitiveDatabaseRejection){
            preserveUploadLock=true;
            setMessage("תוצאת שמירת המסמך אינה ודאית. הקובץ נשמר מטעמי בטיחות; רענן ובדוק לפני ניסיון נוסף.");
            return;
          }
          const {error:cleanupError}=await supabase.storage.from(BUCKET).remove([path]);
          if(cleanupError){
            preserveUploadLock=true;
            setMessage("לא ניתן לנקות את הקובץ לאחר דחיית השמירה. הוא נשמר מטעמי בטיחות; יש לפנות למנהל המערכת.");
            return;
          }
          try{if(typeof window!=="undefined")window.sessionStorage.removeItem(storageKey);}catch{}
          throw insertError;
        }
      }
      if(!isCurrent())return;
      try{if(typeof window!=="undefined")window.sessionStorage.removeItem(storageKey);}catch{}
      setFile(null);setTitle("");setDocumentNumber("");setIssuedAt("");setExpiresAt("");
      try {
        await load(fleetId,fleet.role,authGeneration);
        if(isCurrent())setMessage("המסמך הועלה ונשמר לבדיקה. הוא אינו נחשב מאומת עד לאישור מורשה.");
      } catch (refreshError) {
        if(isCurrent())setMessage("המסמך נשמר בהצלחה, אך הרשימה לא התרעננה. לחץ על רענון כדי לוודא את הופעתו.");
      }
    }catch(error){
      if(isCurrent()){
        const status=Number(error?.statusCode);
        const definitiveStorageRejection=storageUploadAttempted&&!databaseInsertAttempted&&Number.isFinite(status)&&status>=400&&status<500;
        const definitiveDatabaseRejection=databaseInsertAttempted&&typeof error?.code==="string"&&/^(22|23|42|42501)/.test(error.code);
        if((databaseInsertAttempted&&!definitiveDatabaseRejection)||(storageUploadAttempted&&!databaseInsertAttempted&&!definitiveStorageRejection)){
          preserveUploadLock=true;
          setMessage("לא ניתן לאמת את תוצאת ההעלאה או השמירה. ניסיון ההעלאה נשמר כדי למנוע כפילות; רענן ובדוק אם המסמך מופיע לפני ניסיון נוסף.");
        }else setMessage("העלאת המסמך נכשלה: "+(error?.message||"שגיאה לא ידועה"));
      }
    }
    finally{
      if(!preserveUploadLock&&uploadInFlightRef.current===uploadLockToken)uploadInFlightRef.current=null;
      if(!preserveUploadLock&&isCurrent())setBusy(false);
    }
  }

  async function openDocument(doc){
    const authGeneration=authGenerationRef.current,requestingUserId=authUserIdRef.current;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestingUserId===authUserIdRef.current;
    // Open the tab synchronously inside the tap handler so iOS Safari does not block the later signed-URL navigation.
    const tab=window.open("about:blank","_blank");
    if(tab)tab.opener=null;
    if(!tab){setMessage("הדפדפן חסם פתיחת מסמך. אפשר חלונות קופצים ונסה שוב.");return;}
    try{
      const signedUrl=FILE_SCAN_ENABLED
        ? await createCleanFileSignedUrl(supabase,BUCKET,doc.file_path)
        : (await withTimeout(supabase.storage.from(BUCKET).createSignedUrl(doc.file_path,60),10000,"פתיחת המסמך ארכה יותר מדי.")).data?.signedUrl;
      if(!signedUrl)throw new Error("לא נוצר קישור צפייה מאובטח");
      if(!isCurrent()){if(!tab.closed)tab.close();return;}
      tab.location.replace(signedUrl);
    }catch(error){if(!tab.closed)tab.close();if(isCurrent())setMessage("לא ניתן לפתוח את המסמך: "+(error?.message||"שגיאה"));}
  }

  async function reviewDocument(doc,status){
    if(!fleet||!canManage||busy||documentActionInFlightRef.current)return;
    const authGeneration=authGenerationRef.current,requestingUserId=session?.user?.id,fleetId=fleet.id;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestingUserId===authUserIdRef.current;
    const note=reviewNote.trim();
    if(status==="verified"&&note.length<5){setMessage("כדי לאשר מסמך יש להזין הערת בדיקה קצרה.");return;}
    if(note.length>1000){setMessage("הערת הבדיקה יכולה להכיל עד 1,000 תווים.");return;}
    if(status==="verified"&&doc.expires_at&&doc.expires_at<getIsraelCalendarDate()){setMessage("לא ניתן לאשר מסמך שפג תוקפו. יש להעלות מסמך עדכני.");return;}
    if(status==="rejected"&&note.length<5){setMessage("כדי לדחות מסמך יש להזין סיבת דחייה.");return;}
    const actionLockToken={};documentActionInFlightRef.current=actionLockToken;
    setBusy(true);setMessage("");
    try{
      const payload=status==="verified"
        ?{verification_status:"verified",verified_at:new Date().toISOString(),verified_by:session.user.id,verification_note:note,rejection_reason:null,updated_at:new Date().toISOString()}
        :{verification_status:"rejected",verified_at:null,verified_by:null,verification_note:null,rejection_reason:note,updated_at:new Date().toISOString()};
      const result=await supabase.from("fleet_compliance_documents").update(payload)
        .eq("id",doc.id).eq("fleet_id",fleet.id).select("id").maybeSingle();
      if(result.error||!result.data?.id){
        const {data:existing,error:lookupError}=await supabase.from("fleet_compliance_documents")
          .select("id,verification_status,verified_by,verification_note,rejection_reason")
          .eq("id",doc.id).eq("fleet_id",fleetId).maybeSingle();
        const committed=!!existing&&existing.verification_status===status&&
          (status==="verified"
            ?existing.verified_by===requestingUserId&&existing.verification_note===note
            :existing.rejection_reason===note);
        if(lookupError||!committed){
          if(isCurrent()&&lookupError)setMessage("לא ניתן לוודא אם בדיקת המסמך נשמרה. רענן את הרשימה לפני ניסיון נוסף.");
          else if(!lookupError)throw result.error||new Error("לא התקבל אישור לשמירת בדיקת המסמך.");
          return;
        }
      }
      if(!isCurrent())return;
      setReviewId("");setReviewNote("");
      try{await load(fleetId,fleet.role,authGeneration);}catch(refreshError){if(isCurrent())setMessage("הבדיקה נשמרה, אך הרשימה לא התרעננה. לחץ על רענון כדי לוודא את העדכון.");return;}
      if(isCurrent())setMessage(status==="verified"?"המסמך אושר ונרשם ביומן הביקורת.":"המסמך נדחה וסיבת הדחייה נשמרה.");
    }catch(error){if(isCurrent())setMessage("עדכון בדיקת המסמך נכשל: "+(error?.message||"שגיאה"));}
    finally{if(documentActionInFlightRef.current===actionLockToken)documentActionInFlightRef.current=null;if(isCurrent())setBusy(false);}
  }

  async function archiveDocument(doc){
    if(!fleet||!canManage||busy||documentActionInFlightRef.current)return;
    const actionLockToken={};documentActionInFlightRef.current=actionLockToken;
    const authGeneration=authGenerationRef.current,requestingUserId=session?.user?.id,fleetId=fleet.id;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestingUserId===authUserIdRef.current;
    if(!window.confirm("להעביר את המסמך לארכיון? הקובץ המקורי יישאר שמור ולא יימחק.")){
      if(documentActionInFlightRef.current===actionLockToken)documentActionInFlightRef.current=null;
      return;
    }
    setBusy(true);setMessage("");
    try{
      const archiveTimestamp=new Date().toISOString();
      const result=await supabase.from("fleet_compliance_documents")
        .update({archived_at:archiveTimestamp,updated_at:archiveTimestamp})
        .eq("id",doc.id).eq("fleet_id",fleet.id).select("id").maybeSingle();
      if(result.error||!result.data?.id){
        const {data:existing,error:lookupError}=await supabase.from("fleet_compliance_documents")
          .select("id,archived_at").eq("id",doc.id).eq("fleet_id",fleetId).maybeSingle();
        if(lookupError||!existing?.archived_at){
          if(isCurrent()&&lookupError)setMessage("לא ניתן לוודא אם המסמך הועבר לארכיון. רענן את הרשימה לפני ניסיון נוסף.");
          else if(!lookupError)throw result.error||new Error("לא התקבל אישור להעברת המסמך לארכיון.");
          return;
        }
      }
      if(!isCurrent())return;
      try{await load(fleetId,fleet.role,authGeneration);}catch(refreshError){if(isCurrent())setMessage("המסמך הועבר לארכיון, אך הרשימה לא התרעננה. לחץ על רענון כדי לוודא את העדכון.");return;}
      if(isCurrent())setMessage("המסמך הועבר לארכיון ונשמר ביומן הביקורת.");
    }catch(error){if(isCurrent())setMessage("העברת המסמך לארכיון נכשלה: "+(error?.message||"שגיאה"));}
    finally{if(documentActionInFlightRef.current===actionLockToken)documentActionInFlightRef.current=null;if(isCurrent())setBusy(false);}
  }

  if(loading)return <main className="auth-wrap"><section className="auth-card">טוען את מרכז המסמכים...</section></main>;
  return <main className="fleet-home maintenance-page" dir="rtl">
    <header className="fleet-header"><div className="auth-brand"><span><Truck size={24}/></span><div><h1>TruckSafe</h1><small>מרכז מסמכים ובקרת תוקף</small></div></div><div className="drivers-header-actions"><a className="nav-link" href="/"><ArrowRight size={16}/> חזרה ללוח הבקרה</a><button className="secondary-btn" onClick={()=>load(fleet.id,fleet.role)} disabled={busy}><RefreshCw size={15}/> רענון</button></div></header>
    <section className="fleet-content">
      <div className="section-heading"><div><h2>מרכז מסמכי צי</h2><p>מסמכי רכבים, נהגים ונגררים במקום אחד — עם תוקף, אימות והיסטוריית בדיקה</p></div><span className="role-pill">{documents.length} מסמכים פעילים</span></div>
      {message&&<div className="auth-message" role="status">{message}</div>}
      <section className="fleet-panel" style={{marginBottom:18}}>
        <div className="fleet-panel-head"><div><h3>התראות מסמכים ותוקף</h3><p>מסמכים חסרים, ממתינים לאימות או מתקרבים לפקיעה</p></div><span className="role-pill">{complianceAlerts.length} התראות</span></div>
        {complianceAlerts.length===0?<div className="fleet-empty">לא זוהו כרגע פערי מסמכי חובה ברשומות שנטענו.</div>:<div className="driver-list">
          {complianceAlerts.map((alert,index)=><article className="data-row" key={alert.entityType+"-"+alert.entityId+"-"+alert.documentType}>
            <div style={{flex:"1 1 230px"}}><b>{alert.label} · {alert.entityName}</b><p>{alert.message}</p></div>
            <span className={alert.severity==="expired"?"status-late":alert.severity==="soon"?"status-pending":"status-late"}>{alert.severity==="expired"?"פג תוקף":alert.severity==="soon"?"מתקרב לפקיעה":"חסר / לא מאומת"}</span>
            {canManage&&(alert.legacy?<a className="secondary-button" href="/">פתיחת כרטיס רכב</a>:alert.documentType?<button className="secondary-button" onClick={()=>selectAlert(alert)}>השלמת מסמך</button>:<a className="secondary-button" href="/trailers">השלמת פרטי נגרר</a>)}
          </article>)}
        </div>}
      </section>
      {canManage&&<section id="document-upload-panel" className="fleet-panel" style={{marginBottom:18, scrollMarginTop: 16 }}>
        <h3>העלאת מסמך חדש</h3>
        <form className="driver-form" onSubmit={uploadDocument}>
          <div className="driver-form-grid">
            <label>סוג פריט<select value={entityType} onChange={e=>setEntityType(e.target.value)}><option value="vehicle">רכב</option><option value="driver">נהג</option><option value="trailer">נגרר</option><option value="maintenance">טיפול / תיקון</option><option value="equipment">ציוד מיוחד</option></select></label>
            <label>בחירת פריט<select value={entityId} onChange={e=>setEntityId(e.target.value)} required><option value="">בחר...</option>{entityRows.map(item=><option key={item.id} value={item.id}>{entityLabel(item)}</option>)}</select></label>
            <label>סוג מסמך<select value={documentType} onChange={e=>setDocumentType(e.target.value)}>{TYPE_OPTIONS[entityType].map(([value,label])=><option key={value} value={value}>{label}</option>)}</select></label>
            <label>שם המסמך<input maxLength={160} value={title} onChange={e=>setTitle(e.target.value)} placeholder="למשל: ביטוח חובה 2027"/></label>
            <label>מספר מסמך<input maxLength={128} value={documentNumber} onChange={e=>setDocumentNumber(e.target.value)} placeholder="אופציונלי"/></label>
            <label>תאריך הנפקה<input type="date" value={issuedAt} onChange={e=>setIssuedAt(e.target.value)}/></label>
            <label>תוקף עד<input type="date" value={expiresAt} onChange={e=>setExpiresAt(e.target.value)}/></label>
            <label>קובץ (עד 10MB)<input type="file" accept=".pdf,.jpg,.jpeg,.png,.webp,application/pdf,image/jpeg,image/png,image/webp" onChange={e=>setFile(e.target.files?.[0]||null)} required/></label>
          </div>
          <div className="auth-message" role="note">המסמכים נשמרים באחסון פרטי. מסמך חדש מסומן כממתין לבדיקה ואינו מאשר כשירות לנסיעה באופן אוטומטי.</div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={busy||!entityId||!file}><Upload size={16}/>{busy?"מעלה ושומר...":"העלאת מסמך מאובטחת"}</button></div>
        </form>
      </section>}
      <section className="fleet-panel">
        <div className="fleet-panel-head"><div><h3>מסמכים ובדיקות</h3><p>מסמך ממתין, מאומת, נדחה או שפג תוקפו</p></div></div>
        {documents.length===0?<div className="fleet-empty">אין עדיין מסמכים פעילים להצגה.</div>:<div className="driver-list">
          {documents.map(doc=>{
            const expired=doc.expires_at&&doc.expires_at<getIsraelCalendarDate();
            const label=TYPE_OPTIONS[doc.entity_type]?.find(x=>x[0]===doc.document_type)?.[1]||doc.document_type;
            return <article className="data-row" key={doc.id}>
              <div style={{minWidth:220,flex:"1 1 260px"}}><b>{doc.title||label}</b><p>{documentEntityName(doc)} · {label}</p><p>{doc.original_filename} · {(doc.file_size_bytes/1024/1024).toFixed(2)}MB</p><p>הונפק: {formatDate(doc.issued_at)} · {expiryLabel(doc)}</p></div>
              <span className={expired?"status-late":doc.verification_status==="verified"?"status-done":doc.verification_status==="rejected"?"status-late":"status-pending"}>{expired?"פג תוקף":doc.verification_status==="verified"?"מאומת":doc.verification_status==="rejected"?"נדחה":"ממתין לבדיקה"}</span>
              <div className="row-actions"><button className="secondary-button" onClick={()=>openDocument(doc)}><ExternalLink size={14}/> פתיחת מסמך</button>
                {canManage&&doc.verification_status!=="verified"&&<button className="secondary-button" onClick={()=>{setReviewId(reviewId===doc.id?"":doc.id);setReviewNote("");}}>בדיקת מסמך</button>}
                {canManage&&<button className="secondary-button" onClick={()=>archiveDocument(doc)} disabled={busy}><Archive size={14}/> ארכיון</button>}
              </div>
              {canManage&&reviewId===doc.id&&<div style={{flex:"1 1 100%",padding:"10px 0"}}><label>הערת בדיקה / סיבת דחייה<textarea maxLength={1000} value={reviewNote} onChange={e=>setReviewNote(e.target.value)} rows={2} style={{width:"100%",border:"1px solid #e2e8f0",borderRadius:8,padding:10}}/></label><div className="row-actions"><button className="primary-button" onClick={()=>reviewDocument(doc,"verified")} disabled={busy}><ShieldCheck size={15}/> אישור מסמך</button><button className="secondary-button" onClick={()=>reviewDocument(doc,"rejected")} disabled={busy}>דחיית מסמך</button><button className="secondary-button" onClick={()=>{setReviewId("");setReviewNote("");}}>ביטול</button></div></div>}
            </article>;
          })}
        </div>}
      </section>
      {canManage&&<section className="fleet-panel" style={{marginTop:18}}>
        <div className="fleet-panel-head"><div><h3>יומן ביקורת מסמכים</h3><p>50 הפעולות האחרונות שבוצעו במסמכי החברה</p></div><span className="role-pill">{auditEvents.length} אירועים</span></div>
        {auditEvents.length===0?<div className="fleet-empty">עדיין לא נרשמו פעולות במסמכים.</div>:<div className="driver-list">
          {auditEvents.map(event=>{
            const eventLabels={uploaded:"מסמך הועלה",metadata_updated:"פרטי מסמך עודכנו",verified:"מסמך אושר",rejected:"מסמך נדחה",archived:"מסמך הועבר לארכיון"};
            const typeLabel=TYPE_OPTIONS[event.details?.entity_type]?.find(option=>option[0]===event.details?.document_type)?.[1]||event.details?.document_type||"מסמך";
            return <article className="data-row" key={event.id}>
              <div style={{flex:"1 1 220px"}}><b>{eventLabels[event.event_type]||"פעולת מסמך"} · {typeLabel}</b><p>מזהה מסמך: {String(event.document_id).slice(0,8)}…</p><p>{new Intl.DateTimeFormat("he-IL",{dateStyle:"short",timeStyle:"short",timeZone:"Asia/Jerusalem"}).format(new Date(event.created_at))}</p></div>
              <span className="role-pill">{event.details?.verification_status||event.event_type}</span>
            </article>;
          })}
        </div>}
      </section>}
    </section>
  </main>;
}
