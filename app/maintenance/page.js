"use client";

import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { getIsraelCalendarDate, addIsraelCalendarDays, differenceInCalendarDays } from "../../lib/israel-date.mjs";
import { serializeEnterpriseCsv } from "../../lib/enterprise-import-export.mjs";
import { Truck, ArrowRight, Plus, Wrench, RefreshCw, CalendarDays } from "lucide-react";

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

const blank = { vehicle_id: "", incident_id: "", maintenance_type: "טיפול תקופתי", description: "", scheduled_at: "", completed_at: "", odometer_km: "", status: "scheduled", cost_kind: "none", financial_amount: "", basis_odometer_km: "", target_odometer_km: "" };

export default function MaintenancePage() {
  const router = useRouter();
  const [loading,setLoading]=useState(true), [busy,setBusy]=useState(false);
  const [fleet,setFleet]=useState(null), [vehicles,setVehicles]=useState([]), [records,setRecords]=useState([]), [incidents,setIncidents]=useState([]), [financialRecords,setFinancialRecords]=useState([]), [reserveRows,setReserveRows]=useState([]);
  const [form,setForm]=useState(blank), [showForm,setShowForm]=useState(false), [message,setMessage]=useState(""), [financeRetry,setFinanceRetry]=useState(null);
  const [compliance,setCompliance]=useState({}), [financialVoidId,setFinancialVoidId]=useState(""), [financialVoidReason,setFinancialVoidReason]=useState("");
  const authGenerationRef=useRef(0), authUserIdRef=useRef(null), loadRequestGenerationRef=useRef(0), saveInFlightRef=useRef(null), createRequestRef=useRef(null);

  useEffect(()=>{
    if(!isSupabaseConfigured){setMessage("החיבור למסד הנתונים אינו מוגדר.");setLoading(false);return;}
    let alive=true;
    const clearPrivateState=()=>{
      authGenerationRef.current+=1;loadRequestGenerationRef.current+=1;
      setFleet(null);setVehicles([]);setRecords([]);setIncidents([]);setFinancialRecords([]);setReserveRows([]);setCompliance({});
      setForm(blank);setShowForm(false);setBusy(false);saveInFlightRef.current=null;createRequestRef.current=null;setMessage("");setFinanceRetry(null);setFinancialVoidId("");setFinancialVoidReason("");
    };
    const initialAuthGeneration=authGenerationRef.current;
    const {data:{subscription}}=supabase.auth.onAuthStateChange((_event,nextSession)=>{
      const nextUserId=nextSession?.user?.id||null;
      if(nextUserId&&authUserIdRef.current&&nextUserId!==authUserIdRef.current){
        clearPrivateState();authUserIdRef.current=nextUserId;
        if(typeof window!=="undefined")window.location.reload();
        return;
      }
      if(nextUserId)authUserIdRef.current=nextUserId;
      if(!nextSession){authUserIdRef.current=null;clearPrivateState();router.replace("/");}
    });
    withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.").then(async ({data,error})=>{
      if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
      if(error||!data.session){router.replace("/");return;}
      authUserIdRef.current=data.session.user.id;
      const {data:workspace,error:workspaceError}=await withTimeout(resolveFleetWorkspace(supabase,data.session.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
      if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
      if(workspaceError){
        if(workspaceError.code==="AUTH_REQUIRED"||workspaceError.code==="NO_FLEET")router.replace("/");
        else setMessage("לא הצלחנו לאמת את הצי: "+workspaceError.message);
        setLoading(false);return;
      }
      const current=workspace.fleet;
      setFleet(current); await load(current.id,initialAuthGeneration,["owner","fleet_manager"].includes(current.role)); if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);
    }).catch(error=>{if(alive&&initialAuthGeneration===authGenerationRef.current){setMessage("שגיאה בטעינת התחזוקה: "+(error?.message||"שגיאה לא ידועה"));setLoading(false);}});
    return ()=>{alive=false;authGenerationRef.current+=1;loadRequestGenerationRef.current+=1;subscription.unsubscribe();};
  },[router]);

  async function load(id,authGeneration=authGenerationRef.current,manager=false){
    const requestGeneration=++loadRequestGenerationRef.current;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadRequestGenerationRef.current;
    try{
    const [v,r,i,f,res]=await withTimeout(Promise.all([
      loadAllRows(()=>supabase.from("vehicles").select("id,registration_number,make,model,odometer_km,next_service_at,test_due_at,insurance_due_at,registration_due_at").eq("fleet_id",id).order("registration_number").order("id"),{message:"טעינת כלי הרכב נכשלה."}),
      loadAllRows(()=>supabase.from("maintenance_records").select("id,vehicle_id,incident_id,maintenance_type,description,scheduled_at,completed_at,odometer_km,status,created_at").eq("fleet_id",id).order("scheduled_at",{ascending:true}).order("id"),{message:"טעינת היסטוריית התחזוקה נכשלה."}),
      loadAllRows(()=>supabase.from("incidents").select("id,vehicle_id,incident_type,description,status,reported_at").eq("fleet_id",id).neq("status","resolved").order("reported_at",{ascending:false}).order("id"),{message:"טעינת התקלות הפתוחות נכשלה."}),
      manager ? loadAllRows(()=>supabase.from("vehicle_maintenance_financials").select("id,maintenance_record_id,vehicle_id,cost_kind,amount,currency_code,basis_odometer_km,target_odometer_km,status,void_reason,created_at").eq("fleet_id",id).order("created_at",{ascending:false}).order("id"),{message:"טעינת נתוני העלויות נכשלה."}) : Promise.resolve({data:[],error:null}),
      manager ? loadAllRows(()=>supabase.from("vehicle_maintenance_reserve_view").select("financial_id,maintenance_record_id,vehicle_id,maintenance_type,description,scheduled_at,maintenance_status,planned_cost_ils,currency_code,basis_odometer_km,target_odometer_km,current_odometer_km,reserve_cost_per_km_ils,accrued_reserve_ils,reserve_quality,km_until_service").eq("fleet_id",id).order("financial_id"),{message:"טעינת עתודות התחזוקה נכשלה."}) : Promise.resolve({data:[],error:null})
    ]),60000,"טעינת נתוני התחזוקה ארכה יותר מדי.");
    if(!isCurrent())return false;
    if(v.error || r.error || i.error || f.error || res.error){setMessage("שגיאה בטעינת הנתונים: "+(v.error?.message||r.error?.message||i.error?.message||f.error?.message||res.error?.message));return false;}
    setVehicles(v.data||[]);setIncidents(i.data||[]);setCompliance(Object.fromEntries((v.data||[]).map(x=>[x.id,{test_due_at:x.test_due_at||"",insurance_due_at:x.insurance_due_at||"",registration_due_at:x.registration_due_at||""}])));setRecords(r.data||[]);setFinancialRecords(f.data||[]);setReserveRows(res.data||[]);return true;
    }catch(error){
      if(isCurrent())setMessage("טעינת נתוני התחזוקה נכשלה: "+(error?.message||"שגיאה"));
      return false;
    }
  }
  const canManageMaintenance = ["owner", "fleet_manager"].includes(fleet?.role);
  function actionGuard(){
    const generation=authGenerationRef.current,userId=authUserIdRef.current,fleetId=fleet?.id;
    return {generation,fleetId,isCurrent:()=>generation===authGenerationRef.current&&Boolean(userId)&&userId===authUserIdRef.current&&fleetId===fleet?.id};
  }
  async function save(e){
    e.preventDefault(); const generation=authGenerationRef.current,requestingUserId=authUserIdRef.current,fleetId=fleet?.id; const isCurrent=()=>generation===authGenerationRef.current&&Boolean(requestingUserId)&&requestingUserId===authUserIdRef.current; if(!fleet || !canManageMaintenance){setMessage("אין לך הרשאה לניהול תחזוקה.");return;} if(!isCurrent()||busy||saveInFlightRef.current)return;
    if(!form.vehicle_id || !form.maintenance_type){setMessage("יש לבחור רכב וסוג טיפול.");return;}
    if(!vehicles.some(vehicle=>vehicle.id===form.vehicle_id)){setMessage("הרכב שנבחר אינו שייך לצי הפעיל. רענן את הרשימה ובחר רכב תקין.");return;}
    if(form.incident_id){const linkedIncident=incidents.find(item=>item.id===form.incident_id);if(!linkedIncident||linkedIncident.vehicle_id!==form.vehicle_id){setMessage("התקלה המקושרת חייבת להיות קיימת ומשויכת לאותו רכב שנבחר לטיפול.");return;}}
    if(form.odometer_km!==""&&(!Number.isFinite(Number(form.odometer_km))||Number(form.odometer_km)<0)){setMessage("יש להזין קילומטראז׳ תקין שאינו שלילי.");return;}
    if(form.scheduled_at&&form.completed_at&&form.completed_at<form.scheduled_at){setMessage("תאריך הביצוע אינו יכול להיות לפני מועד הטיפול המתוכנן.");return;}
    if(form.status==="completed"&&!form.completed_at){setMessage("כדי לסמן טיפול כהושלם, יש להזין גם את תאריך הביצוע.");return;}
    if(form.completed_at&&form.status!=="completed"){setMessage("אם הוזן תאריך ביצוע, יש לבחור בסטטוס הושלם.");return;}
    if(form.cost_kind!=="none"&&(!Number.isFinite(Number(form.financial_amount))||Number(form.financial_amount)<=0)){setMessage("יש להזין עלות גדולה מאפס או לבחור ללא נתון כספי.");return;}
    if(form.cost_kind==="planned_service"&&(form.status==="completed"||form.basis_odometer_km===""||form.target_odometer_km===""||!Number.isFinite(Number(form.basis_odometer_km))||!Number.isFinite(Number(form.target_odometer_km))||Number(form.basis_odometer_km)<0||Number(form.target_odometer_km)<=Number(form.basis_odometer_km))){setMessage("לתחזוקה מתוכננת יש להזין מד אוץ בסיס ויעד טיפול גבוה ממנו, ולבחור סטטוס מתוכנן או בתהליך.");return;}
    if(["actual_service","direct_repair"].includes(form.cost_kind)&&form.status!=="completed"){setMessage("עלות טיפול שבוצע או תיקון יש להזין רק לאחר סימון הרישום כהושלם.");return;}
    const saveLockToken={};saveInFlightRef.current=saveLockToken;setBusy(true);setMessage("");
    try{
      const payload={fleet_id:fleet.id,vehicle_id:form.vehicle_id,incident_id:form.incident_id||null,maintenance_type:form.maintenance_type,description:form.description.trim()||null,scheduled_at:form.scheduled_at||null,completed_at:form.completed_at||null,odometer_km:form.odometer_km===""?null:Number(form.odometer_km),status:form.status};
      const requestPayload=JSON.stringify(payload);
      if(!createRequestRef.current||createRequestRef.current.payload!==requestPayload)createRequestRef.current={payload:requestPayload,id:globalThis.crypto.randomUUID()};
      const {data:created,error}=await withTimeout(supabase.from("maintenance_records").insert({...payload,id:createRequestRef.current.id}).select("id").single(),15000,"שמירת רישום התחזוקה ארכה יותר מדי. ניתן לנסות שוב; מזהה הבקשה נשמר כדי למנוע כפילות.");
      if(!isCurrent())return;
      if(error||!created?.id){
        const {data:existing,error:lookupError}=await withTimeout(supabase.from("maintenance_records").select("id,vehicle_id,incident_id,maintenance_type,description,scheduled_at,completed_at,odometer_km,status").eq("fleet_id",fleetId).eq("id",createRequestRef.current.id).maybeSingle(),10000,"אימות שמירת הטיפול ארך יותר מדי.");
        if(!isCurrent())return;
        if(lookupError){setMessage("לא ניתן לוודא אם רישום התחזוקה נשמר. רענן ובדוק לפני ניסיון נוסף.");return;}
        const matches=existing&&existing.vehicle_id===payload.vehicle_id&&existing.incident_id===payload.incident_id&&existing.maintenance_type===payload.maintenance_type&&existing.description===payload.description&&existing.scheduled_at===payload.scheduled_at&&existing.completed_at===payload.completed_at&&Number(existing.odometer_km??0)===Number(payload.odometer_km??0)&&existing.status===payload.status;
        if(!matches)throw error||new Error("לא התקבל אישור שמירת הטיפול.");
      }
      const createdRecord=created||{id:createRequestRef.current.id};
      createRequestRef.current=null;
      setForm(blank);setShowForm(false);
      if(form.cost_kind!=="none"){
        const pending={recordId:createdRecord.id,kind:form.cost_kind,amount:Number(form.financial_amount),basis:form.cost_kind==="planned_service"?Number(form.basis_odometer_km):null,target:form.cost_kind==="planned_service"?Number(form.target_odometer_km):null,key:globalThis.crypto.randomUUID()};
        setFinanceRetry(pending);
        let financialError=null;
        try{
          const result=await withTimeout(supabase.rpc("record_vehicle_maintenance_financial",{p_fleet_id:fleetId,p_maintenance_record_id:pending.recordId,p_cost_kind:pending.kind,p_amount:pending.amount,p_basis_odometer_km:pending.basis,p_target_odometer_km:pending.target,p_idempotency_key:pending.key}),15000,"שמירת הנתון הכספי ארכה יותר מדי.");
          financialError=result.error;
        }catch(error){financialError=error;}
        if(!isCurrent())return;
        if(financialError){
          await load(fleetId,generation,canManageMaintenance);
          if(!isCurrent())return;
          setMessage("רישום הטיפול נשמר, אך הנתון הכספי עדיין לא אומת. השתמש בכפתור ניסיון חוזר לנתון הכספי; אל תיצור טיפול נוסף.");
          return;
        }
        setFinanceRetry(null);
      }
      const refreshed=await load(fleetId,generation,canManageMaintenance);
      if(!isCurrent())return;
      setMessage(refreshed?"רישום התחזוקה נשמר בהצלחה.":"רישום התחזוקה נשמר, אך הרשימה לא התרעננה. רענן לפני ניסיון נוסף.");
    }catch(error){if(isCurrent())setMessage("שמירת רישום התחזוקה נכשלה: "+(error?.message||"שגיאה לא ידועה"));}
    finally{if(saveInFlightRef.current===saveLockToken)saveInFlightRef.current=null;if(isCurrent())setBusy(false);}
  }
  async function retryFinancial(){
    const guard=actionGuard(),pending=financeRetry;
    if(!pending||!fleet||busy||!guard.isCurrent())return;
    setBusy(true);setMessage("");
    try{
      const {error}=await withTimeout(supabase.rpc("record_vehicle_maintenance_financial",{p_fleet_id:guard.fleetId,p_maintenance_record_id:pending.recordId,p_cost_kind:pending.kind,p_amount:pending.amount,p_basis_odometer_km:pending.basis,p_target_odometer_km:pending.target,p_idempotency_key:pending.key}),15000,"שמירת הנתון הכספי ארכה יותר מדי.");
      if(!guard.isCurrent())return;
      if(error)throw error;
      setFinanceRetry(null);setForm(blank);setShowForm(false);const refreshed=await load(guard.fleetId,guard.generation,canManageMaintenance);if(!guard.isCurrent())return;setMessage(refreshed?"הנתון הכספי נשמר בהצלחה.":"הנתון הכספי נשמר, אך הרשימה לא התרעננה. רענן את המסך.");
    }catch(error){if(guard.isCurrent())setMessage("שמירת הנתון הכספי עדיין נכשלה: "+(error?.message||"שגיאה"));}
    finally{if(guard.isCurrent())setBusy(false);}
  }
  async function voidFinancial(financial){
    const guard=actionGuard();
    if(!fleet||!canManageMaintenance||!financial||busy||!guard.isCurrent())return;
    const reason=financialVoidReason.trim();
    if(reason.length<8){setMessage("יש להזין סיבת ביטול של 8 תווים לפחות.");return;}
    setBusy(true);setMessage("");
    try{
      const {error}=await withTimeout(supabase.rpc("void_vehicle_maintenance_financial",{p_fleet_id:guard.fleetId,p_financial_id:financial.id,p_reason:reason}),15000,"ביטול הנתון הכספי ארך יותר מדי.");
      if(!guard.isCurrent())return;
      if(error)throw error;
      setFinancialVoidId("");setFinancialVoidReason("");const refreshed=await load(guard.fleetId,guard.generation,canManageMaintenance);if(!guard.isCurrent())return;setMessage(refreshed?"הנתון הכספי בוטל ונשמר ביומן הביקורת.":"הנתון הכספי בוטל, אך הרשימה לא התרעננה. רענן את המסך.");
    }catch(error){if(guard.isCurrent())setMessage("ביטול הנתון הכספי נכשל: "+(error?.message||"שגיאה"));}
    finally{if(guard.isCurrent())setBusy(false);}
  }
  async function saveCompliance(vehicle){
    const guard=actionGuard();
    if(!fleet||!vehicle?.id||!guard.isCurrent())return;
    if(!canManageMaintenance){setMessage("אין לך הרשאה לעדכון מסמכי רכב.");return;}
    setBusy(true);setMessage("");
    try{
      const values=compliance[vehicle.id]||{};
      const {error}=await withTimeout(supabase.from("vehicles").update({test_due_at:values.test_due_at||null,insurance_due_at:values.insurance_due_at||null,registration_due_at:values.registration_due_at||null}).eq("id",vehicle.id).eq("fleet_id",guard.fleetId),15000,"שמירת תאריכי הרכב ארכה יותר מדי.");
      if(!guard.isCurrent())return;
      if(error){setMessage("לא הצלחנו לשמור את תאריכי הרכב: "+error.message);return;}
      const refreshed=await load(guard.fleetId,guard.generation,canManageMaintenance);if(!guard.isCurrent())return;setMessage(refreshed?"תאריכי הרכב נשמרו.":"תאריכי הרכב נשמרו, אך הרשימה לא התרעננה.");
    }catch(error){if(guard.isCurrent())setMessage("שמירת תאריכי הרכב נכשלה: "+(error?.message||"שגיאה לא ידועה"));}
    finally{if(guard.isCurrent())setBusy(false);}
  }
  function exportMaintenanceCosts(){
    if(!canManageMaintenance)return;
    const rows=[["רכב","סוג נתון","סוג טיפול","תאריך","עלות בשח","מד אוץ בסיס","יעד טיפול","סטטוס"]];
    financialRecords.filter(r=>r.status==="active").forEach(r=>{const v=vehicles.find(x=>x.id===r.vehicle_id),m=records.find(x=>x.id===r.maintenance_record_id);rows.push([v?.registration_number||"",r.cost_kind,m?.maintenance_type||"",m?.completed_at||m?.scheduled_at||"",Number(r.amount||0),r.basis_odometer_km??"",r.target_odometer_km??"",r.cost_kind==="planned_service"?"תכנון":r.cost_kind==="historical_unclassified"?"היסטורי לא מסווג":"הוצאה בפועל"]);});
    const csv=serializeEnterpriseCsv(rows);
    const url=URL.createObjectURL(new Blob([csv],{type:"text/csv;charset=utf-8;"}));
    const link=document.createElement("a");link.href=url;link.download="trucksafe-maintenance-costs.csv";document.body.appendChild(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
  }
  async function markDone(record){
    const guard=actionGuard();
    if(!fleet||!record?.id||!guard.isCurrent())return;
    if(!canManageMaintenance){setMessage("אין לך הרשאה לעדכון טיפולים.");return;}
    setBusy(true);setMessage("");
    try{
      const {error}=await withTimeout(supabase.from("maintenance_records").update({status:"completed",completed_at:getIsraelCalendarDate()}).eq("id",record.id).eq("fleet_id",guard.fleetId),15000,"עדכון הטיפול ארך יותר מדי.");
      if(!guard.isCurrent())return;
      if(error){setMessage("לא הצלחנו לעדכן: "+error.message);return;}
      const refreshed=await load(guard.fleetId,guard.generation,canManageMaintenance);if(!guard.isCurrent())return;setMessage(refreshed?"הטיפול סומן כהושלם.":"הטיפול סומן כהושלם, אך הרשימה לא התרעננה.");
    }catch(error){if(guard.isCurrent())setMessage("עדכון הטיפול נכשל: "+(error?.message||"שגיאה לא ידועה"));}
    finally{if(guard.isCurrent())setBusy(false);}
  }
  async function markInProgress(record){
    const guard=actionGuard();
    if(!fleet||!record?.id||!guard.isCurrent())return;
    if(!canManageMaintenance){setMessage("אין לך הרשאה לעדכון טיפולים.");return;}
    setBusy(true);setMessage("");
    try{
      const {error}=await withTimeout(supabase.from("maintenance_records").update({status:"in_progress"}).eq("id",record.id).eq("fleet_id",guard.fleetId),15000,"עדכון הטיפול ארך יותר מדי.");
      if(!guard.isCurrent())return;
      if(error){setMessage("לא הצלחנו לעדכן: "+error.message);return;}
      const refreshed=await load(guard.fleetId,guard.generation,canManageMaintenance);if(!guard.isCurrent())return;setMessage(refreshed?"הטיפול סומן כבתהליך.":"הטיפול עודכן, אך הרשימה לא התרעננה.");
    }catch(error){if(guard.isCurrent())setMessage("עדכון הטיפול נכשל: "+(error?.message||"שגיאה לא ידועה"));}
    finally{if(guard.isCurrent())setBusy(false);}
  }
  const today=getIsraelCalendarDate();
  const inThirtyDays=addIsraelCalendarDays(today,30);
  const pending=records.filter(r=>r.status!=="completed");
  const overdue=pending.filter(r=>r.scheduled_at && r.scheduled_at<today);
  const upcoming=pending.filter(r=>r.scheduled_at && r.scheduled_at>=today && r.scheduled_at<=inThirtyDays);
  const date=v=>v?new Intl.DateTimeFormat("he-IL",{timeZone:"Asia/Jerusalem"}).format(new Date(v+"T12:00:00.000Z")):"לא נקבע";
  const vehicleDue=vehicles.filter(v=>v.next_service_at && v.next_service_at<=inThirtyDays).sort((a,b)=>a.next_service_at.localeCompare(b.next_service_at));
  const complianceItems=vehicles.flatMap(v=>[
    {vehicle:v,label:"טסט",date:v.test_due_at},
    {vehicle:v,label:"ביטוח",date:v.insurance_due_at},
    {vehicle:v,label:"רישיון רכב",date:v.registration_due_at}
  ]).filter(x=>x.date).map(x=>({...x,days:differenceInCalendarDays(x.date,today)}));
  const expiredCompliance=complianceItems.filter(x=>x.days<0);
  const soonCompliance=complianceItems.filter(x=>x.days>=0&&x.days<=30);
  const money=v=>v==null?"—":Number(v).toLocaleString("he-IL")+" ₪";
  const activeFinancials=financialRecords.filter(r=>r.status==="active");
  const actualFinancials=activeFinancials.filter(r=>["actual_service","direct_repair"].includes(r.cost_kind));
  const historicalFinancials=activeFinancials.filter(r=>r.cost_kind==="historical_unclassified");
  const totalMaintenanceCost=actualFinancials.reduce((sum,r)=>sum+Number(r.amount||0),0);
  const totalAccruedReserve=reserveRows.reduce((sum,r)=>sum+Number(r.accrued_reserve_ils||0),0);
  const costByVehicle=vehicles.map(v=>{const list=actualFinancials.filter(r=>r.vehicle_id===v.id);return {vehicle:v,total:list.reduce((sum,r)=>sum+Number(r.amount||0),0),count:list.length};}).filter(x=>x.count>0).sort((x,y)=>y.total-x.total);
  const monthlyCosts=Array.from({length:6},(_,index)=>{const d=new Date(today+"T12:00:00.000Z");d.setUTCDate(1);d.setUTCMonth(d.getUTCMonth()-index);const key=d.getUTCFullYear()+"-"+String(d.getUTCMonth()+1).padStart(2,"0");return {key,label:new Intl.DateTimeFormat("he-IL",{timeZone:"Asia/Jerusalem",month:"long",year:"numeric"}).format(d),amount:actualFinancials.filter(r=>{const m=records.find(x=>x.id===r.maintenance_record_id);return (m?.completed_at||m?.scheduled_at||r.created_at||"").slice(0,7)===key;}).reduce((sum,r)=>sum+Number(r.amount||0),0)};}).reverse();
  const financialByMaintenanceId=new Map([...activeFinancials].sort((a,b)=>new Date(a.created_at)-new Date(b.created_at)).map(r=>[r.maintenance_record_id,r]));

  if(loading)return <main className="auth-wrap"><section className="auth-card">טוען נתוני תחזוקה...</section></main>;
  return <main className="fleet-home maintenance-page" dir="rtl">
    <header className="fleet-header"><div className="auth-brand"><span><Truck size={24}/></span><div><h1>TruckSafe</h1><small>תחזוקת כלי רכב</small></div></div><a className="nav-link" href="/"><ArrowRight size={16}/> חזרה ללוח הבקרה</a></header>
    <section className="fleet-content">
      <div className="section-heading"><div><h2>טיפולים ותחזוקה</h2><p>מעקב אחר טיפולים מתוכננים, טיפולים שהושלמו ועלויות</p></div>{canManageMaintenance&&<button className="primary-button" onClick={()=>{setForm({...blank,vehicle_id:vehicles[0]?.id||""});setShowForm(true);}} disabled={!vehicles.length}><Plus size={17}/> הוספת טיפול</button>}</div>
      {message&&<div className="notice">{message}</div>}
      {financeRetry&&<div className="notice" role="alert">רישום הטיפול נשמר. הנתון הכספי ממתין לשמירה — אין ליצור טיפול נוסף. <button className="secondary-button" type="button" disabled={busy} onClick={retryFinancial}>ניסיון חוזר לשמירת הנתון הכספי</button></div>}
      {!vehicles.length&&<div className="notice">עדיין לא הוגדרו כלי רכב בצי. יש להוסיף רכב לפני רישום טיפול.</div>}
      <div className="stats-grid">
        <article className="stat-card"><Wrench/><small>רישומי תחזוקה</small><strong>{records.length}</strong></article>
        <article className="stat-card"><CalendarDays/><small>טיפולים באיחור</small><strong>{overdue.length}</strong></article>
        <article className="stat-card"><CalendarDays/><small>טיפולים ב־30 הימים הקרובים</small><strong>{upcoming.length}</strong></article>
      </div>
      {(expiredCompliance.length>0||soonCompliance.length>0)&&<section className="data-card" style={{borderRight:"4px solid #d97706"}}>
        <h3>התראות תוקף מסמכים</h3>
        {expiredCompliance.length>0&&<div className="notice" style={{background:"#fff0f0",color:"#9b1c1c"}}><strong>{expiredCompliance.length} מסמכים שפג תוקפם:</strong> {expiredCompliance.map(x=>x.vehicle.registration_number+" – "+x.label).join(" · ")}</div>}
        {soonCompliance.length>0&&<div className="notice" style={{background:"#fff7e6",color:"#8a5700"}}><strong>{soonCompliance.length} מסמכים שתוקפם מסתיים בתוך 30 יום:</strong> {soonCompliance.map(x=>x.vehicle.registration_number+" – "+x.label+" ("+x.days+" ימים)").join(" · ")}</div>}
      </section>}
      {showForm&&canManageMaintenance&&<form className="form-card" onSubmit={save}><h3>רישום טיפול חדש</h3>
        <label>רכב<select required value={form.vehicle_id} onChange={e=>setForm({...form,vehicle_id:e.target.value})}><option value="">בחירת רכב</option>{vehicles.map(v=><option key={v.id} value={v.id}>{v.registration_number} · {[v.make,v.model].filter(Boolean).join(" ")}</option>)}</select></label>
        <label>תקלה קשורה (לא חובה)<select value={form.incident_id} onChange={e=>{const selected=incidents.find(x=>x.id===e.target.value);setForm(old=>({...old,incident_id:e.target.value,description:old.description||selected?.description||"",maintenance_type:selected?.incident_type||old.maintenance_type}));}}><option value="">ללא קישור לתקלה</option>{incidents.filter(x=>x.vehicle_id===form.vehicle_id).map(x=><option key={x.id} value={x.id}>{x.incident_type} · {x.description?.slice(0,70)||"ללא תיאור"}</option>)}</select><small>בחירת תקלה תמלא אוטומטית את סוג הטיפול והתיאור, אם השדות עדיין ריקים.</small></label>
        <label>סוג טיפול<input required value={form.maintenance_type} onChange={e=>setForm({...form,maintenance_type:e.target.value})}/></label>
        <label>תיאור<textarea value={form.description} onChange={e=>setForm({...form,description:e.target.value})}/></label>
        <div className="form-grid"><label>תאריך מתוכנן<input type="date" value={form.scheduled_at} onChange={e=>setForm({...form,scheduled_at:e.target.value})}/></label><label>תאריך ביצוע<input type="date" value={form.completed_at} onChange={e=>setForm({...form,completed_at:e.target.value})}/></label><label>קילומטראז׳ בעת הטיפול<input type="number" min="0" step="0.001" value={form.odometer_km} onChange={e=>setForm({...form,odometer_km:e.target.value})}/></label></div>
        <section className="data-card" style={{marginTop:12}}><h4>נתון כספי (אופציונלי)</h4><label>סוג נתון כספי<select value={form.cost_kind} onChange={e=>setForm({...form,cost_kind:e.target.value})}><option value="none">ללא נתון כספי</option><option value="planned_service">טיפול מתוכנן — עתודה לק״מ</option><option value="actual_service">עלות טיפול שבוצע</option><option value="direct_repair">תיקון / תקלה — הוצאה ישירה</option></select></label>
        {form.cost_kind!=="none"&&<label>עלות בש״ח<input required type="number" min="0.01" step="0.01" value={form.financial_amount} onChange={e=>setForm({...form,financial_amount:e.target.value})}/></label>}
        {form.cost_kind==="planned_service"&&<div className="form-grid"><label>מד אוץ בתחילת תכנון הטיפול (ק״מ)<input required type="number" min="0" step="0.001" value={form.basis_odometer_km} onChange={e=>setForm({...form,basis_odometer_km:e.target.value})}/></label><label>יעד מד אוץ לטיפול הבא (ק״מ)<input required type="number" min="0" step="0.001" value={form.target_odometer_km} onChange={e=>setForm({...form,target_odometer_km:e.target.value})}/></label><p style={{gridColumn:"1/-1"}}>עלות לק״מ תחושב כעלות המתוכננת חלקי המרחק בין מד האוץ הבסיסי ליעד. הצבירה תיעצר בגובה העלות המתוכננת. יש להזין נתוני מד אוץ מאומתים; אין שימוש במרווח טיפולים משוער.</p></div>}
        {form.cost_kind==="actual_service"&&<p>עלות זו תירשם כהוצאה בפועל לאחר השלמת הטיפול, ללא פריסה אוטומטית.</p>}
        {form.cost_kind==="direct_repair"&&<p>תיקון או תקלה יירשמו כהוצאה ישירה בלבד, ללא חישוב עלות לק״מ.</p>}</section>
        <label>סטטוס<select value={form.status} onChange={e=>setForm({...form,status:e.target.value})}><option value="scheduled">מתוכנן</option><option value="completed">הושלם</option><option value="in_progress">בתהליך</option></select></label>
        <div className="form-actions"><button className="primary-button" disabled={busy||!form.vehicle_id||Boolean(financeRetry)}>{busy?"שומר...":"שמירת טיפול"}</button><button type="button" className="secondary-button" onClick={()=>setShowForm(false)}>ביטול</button></div>
      </form>}
      <section className="data-card"><h3>מסמכים ותוקף רכב</h3><p>הזן את מועדי הטסט, הביטוח ורישיון הרכב. TruckSafe תציג התראה כאשר מועד מתקרב או עבר.</p>{vehicles.map(v=>{const x=compliance[v.id]||{};const dates=[["test_due_at","טסט"],["insurance_due_at","ביטוח"],["registration_due_at","רישיון רכב"]];return <div className="compliance-vehicle" key={v.id}><strong>{v.registration_number} · {[v.make,v.model].filter(Boolean).join(" ")}</strong><div className="form-grid">{dates.map(([key,label])=><label key={key}>{label}<input type="date" value={x[key]||""} disabled={!canManageMaintenance} onChange={e=>setCompliance(old=>({...old,[v.id]:{...(old[v.id]||{}),[key]:e.target.value}}))}/></label>)}</div><div className="row-actions">{dates.map(([key,label])=>{const value=x[key];if(!value)return <span key={key} className="status-pending">{label}: לא הוזן</span>;const diff=differenceInCalendarDays(value,today);return <span key={key} className={diff<0?"status-late":diff<=30?"status-pending":"status-done"}>{label}: {diff<0?"באיחור":diff<=30?"מתקרב":"בתוקף"} · {date(value)}</span>;})}</div>{canManageMaintenance&&<button className="primary-button" disabled={busy} onClick={()=>saveCompliance(v)}>שמירת תאריכים</button>}</div>;})}{!vehicles.length&&<p>אין כלי רכב להצגה.</p>}</section>
      {vehicleDue.length>0&&<section className="data-card"><h3>תזכורות לפי מועד הטיפול הבא ברכב</h3>{vehicleDue.map(v=><div className="data-row" key={v.id}><div><strong>{v.registration_number} · {[v.make,v.model].filter(Boolean).join(" ")}</strong><p>מועד טיפול הבא שהוגדר ברכב: {date(v.next_service_at)}</p></div><span className={v.next_service_at<today?"status-late":"status-pending"}>{v.next_service_at<today?"עבר מועד הטיפול":"מתקרב"}</span></div>)}</section>}
      {canManageMaintenance&&<section className="data-card"><h3>עתודת תחזוקה מתוכננת</h3><p>העתודה מחושבת רק מתוכנית טיפול עם עלות ויעד מד אוץ שהוזנו במפורש. זו הערכת צבירה פנימית, לא הוצאה בפועל ולא חיוב לקוח.</p><div className="stats-grid"><article className="stat-card"><Wrench/><small>עתודה שנצברה לפי מד אוץ</small><strong>{money(totalAccruedReserve)}</strong></article><article className="stat-card"><CalendarDays/><small>תוכניות טיפול פעילות</small><strong>{reserveRows.length}</strong></article></div>{reserveRows.length?reserveRows.map(r=>{const v=vehicles.find(x=>x.id===r.vehicle_id);return <div className="data-row" key={r.financial_id}><div><strong>{v?.registration_number||"רכב"} · {r.maintenance_type}</strong><p>עלות מתוכננת: {money(r.planned_cost_ils)} · עלות לק״מ: {money(r.reserve_cost_per_km_ils)}</p><small>בסיס: {r.basis_odometer_km} ק״מ · יעד: {r.target_odometer_km} ק״מ · מד אוץ נוכחי: {r.current_odometer_km??"לא הוזן"}</small></div><div><strong>{r.accrued_reserve_ils==null?"לא ניתן לחשב":money(r.accrued_reserve_ils)}</strong><small>{r.reserve_quality==="odometer_unavailable"?"מד אוץ נוכחי חסר":r.reserve_quality==="odometer_below_basis"?"מד האוץ נמוך מבסיס התוכנית":r.reserve_quality==="service_target_reached"?"יעד הטיפול הושג":<>{r.km_until_service} ק״מ נותרו</>}</small></div></div>; }):<p>אין תוכניות טיפול עם יעד קילומטראז׳ ועלות מאומתים.</p>}</section>}{canManageMaintenance&&<section className="data-card"><div className="section-heading"><h3>הוצאות תחזוקה בפועל</h3><button className="secondary-button" onClick={exportMaintenanceCosts} disabled={!activeFinancials.length}>ייצוא לאקסל (CSV)</button></div><p>רק טיפולים שהושלמו ותיקונים שנרשמו כהוצאות בפועל. תוכניות טיפול והיסטוריה לא מסווגת מוצגות בנפרד.</p><div className="stats-grid"><article className="stat-card"><Wrench/><small>הוצאות בפועל</small><strong>{money(totalMaintenanceCost)}</strong></article><article className="stat-card"><CalendarDays/><small>רישומים בפועל</small><strong>{actualFinancials.length}</strong></article></div><h4>עלות לפי חודש</h4>{monthlyCosts.map(m=><div className="data-row" key={m.key}><strong>{m.label}</strong><strong>{money(m.amount)}</strong></div>)}<h4>עלות לפי רכב</h4>{costByVehicle.length?costByVehicle.map(x=><div className="data-row" key={x.vehicle.id}><div><strong>{x.vehicle.registration_number} · {[x.vehicle.make,x.vehicle.model].filter(Boolean).join(" ")}</strong><p>{x.count} רישומים בפועל</p></div><strong>{money(x.total)}</strong></div>):<p>אין עדיין הוצאות תחזוקה בפועל.</p>}{historicalFinancials.length>0&&<p>קיימים {historicalFinancials.length} רישומים היסטוריים לא מסווגים בסך {money(historicalFinancials.reduce((sum,r)=>sum+Number(r.amount||0),0))}. הם נשמרו, אך לא נכללו בחישובי עתודה או עלויות לק״מ.</p>}<h4>יומן נתונים כספיים</h4>{activeFinancials.map(fin=>{const v=vehicles.find(x=>x.id===fin.vehicle_id),m=records.find(x=>x.id===fin.maintenance_record_id);return <div className="data-row" key={fin.id}><div><strong>{v?.registration_number||"רכב"} · {m?.maintenance_type||"רישום תחזוקה"}</strong><p>{fin.cost_kind==="planned_service"?"תוכנית עתודה":fin.cost_kind==="actual_service"?"טיפול בפועל":fin.cost_kind==="direct_repair"?"תיקון ישיר":"היסטוריה לא מסווגת"} · {money(fin.amount)}</p></div>{fin.cost_kind!=="historical_unclassified"&&(financialVoidId===fin.id?<div className="row-actions"><input aria-label="סיבת ביטול נתון כספי" maxLength={500} value={financialVoidReason} onChange={e=>setFinancialVoidReason(e.target.value)} placeholder="סיבת ביטול (8 תווים לפחות)"/><button className="secondary-button" disabled={busy} onClick={()=>voidFinancial(fin)}>אישור ביטול</button><button className="secondary-button" onClick={()=>{setFinancialVoidId("");setFinancialVoidReason("");}}>חזרה</button></div>:<button className="secondary-button" disabled={busy} onClick={()=>{setFinancialVoidId(fin.id);setFinancialVoidReason("");}}>ביטול עם סיבה</button>)}</div>;})}</section>}<section className="data-card"><div className="section-heading"><h3>רשימת טיפולים</h3><button className="secondary-button" onClick={()=>load(fleet.id,authGenerationRef.current,canManageMaintenance)}><RefreshCw size={15}/> רענון</button></div>
        {!records.length?<p>אין עדיין רישומי תחזוקה.</p>:records.map(r=>{const vehicle=vehicles.find(v=>v.id===r.vehicle_id);const financial=financialByMaintenanceId.get(r.id);const late=r.status!=="completed"&&r.scheduled_at&&r.scheduled_at<today;return <article className="data-row" key={r.id}><div><strong>{vehicle?.registration_number||"רכב לא ידוע"} · {r.maintenance_type}</strong><p>{r.description||"ללא תיאור"} · מועד: {date(r.scheduled_at)} · ק״מ: {r.odometer_km??"—"}</p>{canManageMaintenance&&financial&&<small>נתון כספי: {financial.cost_kind==="planned_service"?"עתודת טיפול מתוכנן":financial.cost_kind==="actual_service"?"עלות טיפול בפועל":financial.cost_kind==="direct_repair"?"תיקון ישיר":"היסטוריה לא מסווגת"} · {money(financial.amount)}</small>}{r.incident_id&&<small>קשור לתקלה: {incidents.find(x=>x.id===r.incident_id)?.incident_type||"תקלה שנסגרה או לא זמינה"}</small>}</div><div className="row-actions"><span className={r.status==="completed"?"status-done":late?"status-late":"status-pending"}>{r.status==="completed"?"הושלם":late?"באיחור":r.status==="in_progress"?"בתהליך":"מתוכנן"}</span>{canManageMaintenance&&r.status!=="completed"&&<>{r.status!=="in_progress"&&<button className="secondary-button" disabled={busy} onClick={()=>markInProgress(r)}>התחל טיפול</button>}<button className="secondary-button" disabled={busy} onClick={()=>markDone(r)}>סמן כהושלם</button></> }</div></article>;})}
      </section>
    </section>
  </main>;
}
