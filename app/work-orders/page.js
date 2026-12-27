"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { createRequestStorageKey, fingerprintCreateRequest, getOrCreateCreateRequestAttempt, clearCreateRequestAttempt } from "../../lib/create-request-idempotency.mjs";
import { ArrowRight, ClipboardList, Plus, RefreshCw, Package, Link2, CheckCircle2, XCircle, Truck, Tags } from "lucide-react";

const units = [
  ["pallet","משטחים"],["carton","קרטונים"],["package","חבילות"],["piece","יחידות"],
  ["roll","גלילים"],["bundle","אגדים"],["container","מכולות"],["kg","ק״ג"],["tonne","טון"]
];
const emptyLine = () => ({item_code:"",description:"",unit:"carton",ordered_quantity:""});
const emptyForm = () => ({customer_id:"",order_reference:"",requested_window_start:"",requested_window_end:"",notes:"",lines:[emptyLine()]});
const managerRoles = ["owner","fleet_manager","dispatcher"];
const canCancelRoles = ["owner","fleet_manager"];

function withTimeout(promise,ms,message){
  let timer;
  return Promise.race([
    Promise.resolve(promise),
    new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})
  ]).finally(()=>clearTimeout(timer));
}

async function loadAllRows(buildQuery,message){
  const rows=[];
  const pageSize=500,maxRows=10000;
  for(let offset=0;offset<maxRows;offset+=pageSize){
    const {data,error}=await withTimeout(buildQuery().range(offset,offset+pageSize-1),15000,message);
    if(error)throw new Error(error.message||message);
    const page=data||[];
    rows.push(...page);
    if(page.length<pageSize)return rows;
  }
  const {data,error}=await withTimeout(buildQuery().range(maxRows,maxRows),15000,message);
  if(error)throw new Error(error.message||message);
  if((data||[]).length)throw new Error(message+" היקף הנתונים חורג מ־10,000 רשומות ולא הוצגה רשימה חלקית.");
  return rows;
}

function toIso(value){
  if(!value)return null;
  const date=new Date(value);
  return Number.isNaN(date.getTime())?null:date.toISOString();
}
function quantity(value){
  const raw=String(value??"").trim();
  if(!/^\d+(?:\.\d{1,3})?$/.test(raw))return 0;
  const n=Number(raw);
  return Number.isFinite(n)&&n>0?n:0;
}
function fmt(value){
  return new Intl.NumberFormat("he-IL",{maximumFractionDigits:3}).format(Number(value)||0);
}
function money(value,currency="ILS"){
  return new Intl.NumberFormat("he-IL",{style:"currency",currency,maximumFractionDigits:2}).format(Number(value)||0);
}

export default function WorkOrdersPage(){
  const router=useRouter();
  const [fleet,setFleet]=useState(null);
  const [customers,setCustomers]=useState([]);
  const [orders,setOrders]=useState([]);
  const [lines,setLines]=useState([]);
  const [allocations,setAllocations]=useState([]);
  const [shipments,setShipments]=useState([]);
  const [shipmentLines,setShipmentLines]=useState([]);
  const [form,setForm]=useState(emptyForm);
  const [selectedId,setSelectedId]=useState("");
  const [showForm,setShowForm]=useState(false);
  const [visibleOrderCount,setVisibleOrderCount]=useState(100);
  const [allocationForm,setAllocationForm]=useState({work_order_line_id:"",shipment_id:"",shipment_line_id:"",allocated_quantity:"",review_reason:""});
  const [loading,setLoading]=useState(true);
  const [saving,setSaving]=useState(false);
  const [message,setMessage]=useState("");
  const [error,setError]=useState("");
  const authUserIdRef=useRef(null);
  const createAttemptRef=useRef(null);
  const authGenerationRef=useRef(0),loadGenerationRef=useRef(0);
  const canManage=managerRoles.includes(fleet?.role);
  const captureAuthContext=()=>{const generation=authGenerationRef.current,userId=authUserIdRef.current;return {generation,isCurrent:()=>generation===authGenerationRef.current&&userId===authUserIdRef.current};};
  const selected=orders.find(order=>order.id===selectedId)||orders[0]||null;
  const visibleOrders=orders.slice(0,visibleOrderCount);
  const selectedLines=lines.filter(line=>line.work_order_id===selected?.id);
  const selectedAllocations=allocations.filter(a=>a.work_order_id===selected?.id);
  const availableShipments=shipments.filter(s=>s.customer_id===selected?.customer_id&&["planned","assigned"].includes(s.status));

  const load=useCallback(async(fleetId,authGeneration=authGenerationRef.current)=>{
    const requestGeneration=++loadGenerationRef.current;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadGenerationRef.current;
    const [customerRows,orderRows,shipmentRows,lineRows,allocationRows,shipmentLineRows]=await withTimeout(Promise.all([
      loadAllRows(()=>supabase.from("customers").select("id,display_name,customer_code").eq("fleet_id",fleetId).eq("status","active").order("display_name").order("id"),"טעינת הלקוחות נכשלה."),
      loadAllRows(()=>supabase.from("work_orders").select("id,customer_id,order_reference,status,requested_window_start,requested_window_end,notes,created_at,customers(display_name)").eq("fleet_id",fleetId).order("created_at",{ascending:false}).order("id"),"טעינת הזמנות העבודה נכשלה."),
      loadAllRows(()=>supabase.from("shipments").select("id,customer_id,customer_name,customer_reference,delivery_reference,status,scheduled_at").eq("fleet_id",fleetId).order("scheduled_at").order("id"),"טעינת המשלוחים נכשלה."),
      loadAllRows(()=>supabase.from("work_order_lines").select("id,work_order_id,line_no,item_code,description,unit,ordered_quantity,unit_price,currency,vat_rate_bps,price_includes_vat,price_source,pricing_status,line_net_total,line_vat_amount,line_gross_total").eq("fleet_id",fleetId).order("work_order_id").order("line_no").order("id"),"טעינת שורות ההזמנה נכשלה."),
      loadAllRows(()=>supabase.from("work_order_line_allocations").select("id,work_order_id,work_order_line_id,shipment_id,shipment_line_id,allocated_quantity,status,review_reason,release_reason,created_at").eq("fleet_id",fleetId).order("created_at",{ascending:false}).order("id"),"טעינת הקצאות שורות ההזמנה נכשלה."),
      loadAllRows(()=>supabase.from("shipment_lines").select("id,shipment_id,item_code,description,unit,planned_quantity").eq("fleet_id",fleetId).order("shipment_id").order("id"),"טעינת שורות המשלוחים נכשלה.")
    ]),60000,"טעינת הזמנות העבודה ארכה יותר מדי. בדוק את החיבור ונסה לרענן.");
    if(!isCurrent())return;
    setCustomers(customerRows);
    setOrders(orderRows);
    setLines(lineRows);
    setAllocations(allocationRows);
    setShipments(shipmentRows);
    setShipmentLines(shipmentLineRows);
    setSelectedId(current=>orderRows.some(o=>o.id===current)?current:(orderRows[0]?.id||""));
  },[]);

  useEffect(()=>{
    let alive=true;
    const clearPrivateState=()=>{
      authGenerationRef.current+=1;loadGenerationRef.current+=1;
      setFleet(null);setCustomers([]);setOrders([]);setLines([]);setAllocations([]);setShipments([]);setShipmentLines([]);setVisibleOrderCount(100);
      setForm(emptyForm());setSelectedId("");setShowForm(false);setAllocationForm({work_order_line_id:"",shipment_id:"",shipment_line_id:"",allocated_quantity:"",review_reason:""});
      createAttemptRef.current=null;setSaving(false);setMessage("");setError("");setLoading(true);
    };
    const initialAuthGeneration=authGenerationRef.current;
    (async()=>{
      try{
        if(!isSupabaseConfigured)throw new Error("חיבור Supabase אינו מוגדר.");
        const {data:{session},error:sessionError}=await supabase.auth.getSession();
        if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
        if(sessionError||!session){router.replace("/");return;}
        authUserIdRef.current=session.user.id;
        const {data,error:workspaceError}=await resolveFleetWorkspace(supabase,session.user.id);
        if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
        if(workspaceError)throw new Error(workspaceError.message||workspaceError.code||"לא ניתן לאמת את סביבת הצי");
        setFleet(data.fleet);
        if(!managerRoles.includes(data.fleet.role)){
          setError("הגישה להזמנות עבודה מוגבלת לבעלים, מנהל צי ומפעיל.");
          setLoading(false);return;
        }
        await load(data.fleet.id,initialAuthGeneration);
        if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);
      }catch(e){if(alive&&initialAuthGeneration===authGenerationRef.current){setError("טעינת הזמנות העבודה נכשלה: "+(e?.message||"שגיאה"));setLoading(false);}}
    })();
    const {data:{subscription}}=supabase.auth.onAuthStateChange((_event,session)=>{
      if(!session){authUserIdRef.current=null;clearPrivateState();router.replace("/");return;}
      if(authUserIdRef.current&&session.user.id!==authUserIdRef.current){
        clearPrivateState();authUserIdRef.current=session.user.id;
        if(typeof window!=="undefined")window.location.replace("/");
      }else if(session.user.id)authUserIdRef.current=session.user.id;
    });
    return ()=>{alive=false;authGenerationRef.current+=1;loadGenerationRef.current+=1;subscription.unsubscribe();};
  },[router,load]);

  async function refresh(){
    if(!fleet)return;const generation=authGenerationRef.current,userId=authUserIdRef.current;const isCurrent=()=>generation===authGenerationRef.current&&userId===authUserIdRef.current;
    setError("");setMessage("");
    try{await load(fleet.id,generation);if(isCurrent())setMessage("הנתונים עודכנו.");}
    catch(e){if(isCurrent())setError("רענון נכשל: "+(e?.message||"שגיאה"));}
  }

  function updateLine(index,field,value){
    setForm(current=>({...current,lines:current.lines.map((line,i)=>i===index?{...line,[field]:value}:line)}));
  }
  function addLine(){
    if(form.lines.length>=200)return;
    setForm(current=>({...current,lines:[...current.lines,emptyLine()]}));
  }

  async function createOrder(event){
    event.preventDefault();
    if(!fleet||!canManage||saving)return;
    const authContext=captureAuthContext();
    if(!form.customer_id){setError("יש לבחור לקוח להזמנה.");return;}
    const normalizedLines=form.lines.map(line=>({
      item_code:line.item_code.trim()||null,
      description:line.description.trim(),
      unit:line.unit,
      ordered_quantity:quantity(line.ordered_quantity)
    }));
    if(normalizedLines.some(line=>!line.description||!line.ordered_quantity)){
      setError("יש להשלים תיאור וכמות תקינה בכל שורות ההזמנה.");return;
    }
    const start=toIso(form.requested_window_start),end=toIso(form.requested_window_end);
    if(form.requested_window_start&&!start||form.requested_window_end&&!end){
      setError("תאריך או שעה אינם תקינים.");return;
    }
    if(start&&end&&new Date(end)<new Date(start)){setError("סיום חלון האספקה לא יכול להיות לפני תחילתו.");return;}
    const payload={
      p_fleet_id:fleet.id,p_customer_id:form.customer_id,
      p_order_reference:form.order_reference.trim()||null,
      p_external_source:null,p_external_order_id:null,
      p_requested_window_start:start,p_requested_window_end:end,
      p_notes:form.notes.trim()||null,p_lines:normalizedLines
    };
    setSaving(true);setError("");setMessage("");
    let storage=null;
    try{if(typeof window!=="undefined")storage=window.localStorage;}catch{}
    try{
      const fingerprint=await fingerprintCreateRequest(payload);
      const storageKey=createRequestStorageKey("create_work_order",fleet.id,authUserIdRef.current);
      let attempt=createAttemptRef.current;
      if(!attempt||attempt.fingerprint!==fingerprint){
        attempt=getOrCreateCreateRequestAttempt({storage,storageKey,fingerprint});
        createAttemptRef.current={...attempt,storageKey};
      }else if(!attempt.storageKey){
        attempt.storageKey=storageKey;
      }
      const {data,error:rpcError}=await supabase.rpc("create_work_order",{...payload,p_idempotency_key:attempt.key});
      if(rpcError)throw rpcError;
      clearCreateRequestAttempt({storage,storageKey:attempt.storageKey,key:attempt.key});
      createAttemptRef.current=null;
      if(!authContext.isCurrent())return;
      setSelectedId(data);setForm(emptyForm());setShowForm(false);
      setMessage("הזמנת העבודה נשמרה כטיוטה.");
      try{await load(fleet.id,authContext.generation);}
      catch(refreshError){if(authContext.isCurrent())setError("ההזמנה נשמרה בהצלחה, אך רענון הרשימה נכשל: "+(refreshError?.message||"שגיאה")+". אפשר ללחוץ על רענון; אין צורך ליצור את ההזמנה מחדש.");}
    }catch(e){if(authContext.isCurrent())setError("שמירת הזמנת העבודה נכשלה: "+(e?.message||"שגיאה")+". ניתן לנסות שוב עם אותם פרטים; מפתח הבקשה נשמר כדי למנוע כפילות.");}
    finally{if(authContext.isCurrent())setSaving(false);}
  }

  async function runOrderAction(action,order,reason){
    if(!fleet||saving)return;
    const authContext=captureAuthContext();
    setSaving(true);setError("");setMessage("");
    try{
      const args=action==="confirm_work_order"
        ?{p_fleet_id:fleet.id,p_work_order_id:order.id}
        :{p_fleet_id:fleet.id,p_work_order_id:order.id,p_reason:reason};
      const {error:rpcError}=await supabase.rpc(action,args);
      if(rpcError)throw rpcError;
      if(!authContext.isCurrent())return;
      setMessage(action==="confirm_work_order"?"ההזמנה אושרה וניתן לשייך אליה משלוחים.":"ההזמנה בוטלה.");
      try{await load(fleet.id,authContext.generation);}
      catch(refreshError){if(authContext.isCurrent())setError("הפעולה נשמרה, אך רענון הרשימה נכשל: "+(refreshError?.message||"שגיאה")+". אין צורך לבצע את הפעולה שוב.");}
    }catch(e){if(authContext.isCurrent())setError("הפעולה לא הושלמה: "+(e?.message||"שגיאה"));}
    finally{if(authContext.isCurrent())setSaving(false);}
  }

  async function allocate(event){
    event.preventDefault();
    if(!fleet||!selected||saving)return;
    const authContext=captureAuthContext();
    const amount=quantity(allocationForm.allocated_quantity);
    if(!allocationForm.work_order_line_id||!allocationForm.shipment_id||!allocationForm.shipment_line_id||!amount){
      setError("יש לבחור שורת הזמנה, משלוח, שורת משלוח וכמות.");return;
    }
    setSaving(true);setError("");setMessage("");
    try{
      const {error:rpcError}=await supabase.rpc("allocate_work_order_line_to_shipment_line",{
        p_fleet_id:fleet.id,p_work_order_id:selected.id,
        p_work_order_line_id:allocationForm.work_order_line_id,
        p_shipment_id:allocationForm.shipment_id,p_shipment_line_id:allocationForm.shipment_line_id,
        p_allocated_quantity:amount,p_review_reason:allocationForm.review_reason.trim()||null
      });
      if(rpcError)throw rpcError;
      if(!authContext.isCurrent())return;
      setAllocationForm({work_order_line_id:"",shipment_id:"",shipment_line_id:"",allocated_quantity:"",review_reason:""});
      setMessage("הכמות שויכה למשלוח בהצלחה.");
      try{await load(fleet.id,authContext.generation);}
      catch(refreshError){if(authContext.isCurrent())setError("השיוך נשמר, אך רענון הרשימה נכשל: "+(refreshError?.message||"שגיאה")+". אין צורך לשייך שוב.");}
    }catch(e){if(authContext.isCurrent())setError("שיוך הכמות נכשל: "+(e?.message||"שגיאה"));}
    finally{if(authContext.isCurrent())setSaving(false);}
  }

  async function refreshLinePrice(line){
    if(!fleet||!selected||saving)return;
    const authContext=captureAuthContext();
    setSaving(true);setError("");setMessage("");
    try{
      const {error:rpcError}=await supabase.rpc("refresh_work_order_line_price_from_list",{
        p_fleet_id:fleet.id,p_work_order_id:selected.id,p_work_order_line_id:line.id
      });
      if(rpcError)throw rpcError;
      if(!authContext.isCurrent())return;
      setMessage("המחיר עודכן לפי המחירון הפעיל.");
      await load(fleet.id,authContext.generation);
    }catch(e){if(authContext.isCurrent())setError("רענון המחיר נכשל: "+(e?.message||"שגיאה"));}
    finally{if(authContext.isCurrent())setSaving(false);}
  }

  async function overrideLinePrice(line){
    if(!fleet||!selected||saving||!canCancelRoles.includes(fleet.role))return;
    const raw=window.prompt("מחיר מכירה ליחידה (עד 4 ספרות אחרי הנקודה):");
    if(raw===null)return;
    if(!/^\\d+(?:\\.\\d{1,4})?$/.test(raw.trim())){setError("מחיר היחידה אינו תקין.");return;}
    const reason=window.prompt("סיבת אישור המחיר החריג (לפחות 8 תווים):");
    if(reason===null)return;
    if(reason.trim().length<8){setError("נדרשת סיבת אישור של לפחות 8 תווים.");return;}
    const authContext=captureAuthContext();
    setSaving(true);setError("");setMessage("");
    try{
      const {error:rpcError}=await supabase.rpc("apply_work_order_line_price_override",{
        p_fleet_id:fleet.id,p_work_order_id:selected.id,p_work_order_line_id:line.id,
        p_unit_price:Number(raw),p_vat_rate_bps:1800,p_price_includes_vat:false,p_reason:reason.trim()
      });
      if(rpcError)throw rpcError;
      if(!authContext.isCurrent())return;
      setMessage("המחיר החריג אושר ונשמר ביומן הביקורת.");
      await load(fleet.id,authContext.generation);
    }catch(e){if(authContext.isCurrent())setError("אישור המחיר החריג נכשל: "+(e?.message||"שגיאה"));}
    finally{if(authContext.isCurrent())setSaving(false);}
  }

  async function releaseAllocation(allocation){
    if(!fleet||saving)return;
    const authContext=captureAuthContext();
    const reason=window.prompt("סיבת שחרור ההקצאה (לפחות 8 תווים):");
    if(reason===null)return;
    if(reason.trim().length<8){setError("יש להזין סיבת שחרור מפורטת של לפחות 8 תווים.");return;}
    setSaving(true);setError("");setMessage("");
    try{
      const {error:rpcError}=await supabase.rpc("release_work_order_line_allocation",{
        p_fleet_id:fleet.id,p_allocation_id:allocation.id,p_reason:reason.trim()
      });
      if(rpcError)throw rpcError;
      if(!authContext.isCurrent())return;
      setMessage("ההקצאה שוחררה ונשמרה בהיסטוריית הביקורת.");
      try{await load(fleet.id,authContext.generation);}
      catch(refreshError){if(authContext.isCurrent())setError("השחרור נשמר, אך רענון הרשימה נכשל: "+(refreshError?.message||"שגיאה")+". אין צורך לשחרר שוב.");}
    }catch(e){if(authContext.isCurrent())setError("שחרור ההקצאה נכשל: "+(e?.message||"שגיאה"));}
    finally{if(authContext.isCurrent())setSaving(false);}
  }

  if(loading)return <main className="auth-wrap"><section className="auth-card">טוען הזמנות עבודה…</section></main>;

  return <main className="fleet-home maintenance-page" dir="rtl">
    <header className="fleet-header">
      <div className="auth-brand"><span><ClipboardList size={24}/></span><div><h1>TruckSafe</h1><small>הזמנות עבודה מסחריות</small></div></div>
      <div className="drivers-header-actions">
        <a className="nav-link" href="/"><ArrowRight size={16}/> לוח הבקרה</a>
        <a className="nav-link" href="/customers"><Package size={16}/> לקוחות</a>
        <a className="nav-link" href="/shipments"><Truck size={16}/> משלוחים</a>\n        <a className="nav-link" href="/price-lists"><Tags size={16}/> מחירונים</a>
        <a className="nav-link" href="/price-lists"><Tags size={16}/> מחירונים</a>
      </div>
    </header>
    <section className="fleet-content">
      <div className="fleet-welcome">
        <div><small>צי: {fleet?.name||"הצי הפעיל"}</small><h2>הזמנות עבודה</h2><p>כל הזמנה שייכת ללקוח אחד. אפשר לממש אותה באמצעות כמה משלוחים, בלי לערבב לקוחות או מטענים.</p></div>
        <button className="primary-btn" onClick={()=>{setShowForm(v=>!v);setError("");setMessage("");}}><Plus size={16}/> הזמנה חדשה</button>
      </div>
      {message&&<div className="notice" role="status"><CheckCircle2 size={16}/>{message}</div>}
      {error&&<div className="auth-message" role="alert">{error}</div>}
      <div className="fleet-stats">
        <article><ClipboardList/><strong>{orders.length}</strong><span>הזמנות עבודה</span></article>
        <article><CheckCircle2/><strong>{orders.filter(o=>o.status==="confirmed").length}</strong><span>הזמנות מאושרות</span></article>
        <article><Link2/><strong>{allocations.filter(a=>a.status==="active").length}</strong><span>הקצאות פעילות</span></article>
        <article><Package/><strong>{orders.filter(o=>o.status==="draft").length}</strong><span>טיוטות</span></article>
      </div>
      {showForm&&<form className="form-card driver-form" onSubmit={createOrder}>
        <h3>יצירת הזמנת עבודה</h3>
        <div className="driver-form-grid">
          <label>לקוח
            <select required value={form.customer_id} onChange={e=>setForm({...form,customer_id:e.target.value})}>
              <option value="">בחירת לקוח…</option>{customers.map(c=><option key={c.id} value={c.id}>{c.display_name}{c.customer_code?" · "+c.customer_code:""}</option>)}
            </select>
          </label>
          <label>מספר הזמנה / אסמכתה<input maxLength={120} value={form.order_reference} onChange={e=>setForm({...form,order_reference:e.target.value})} placeholder="מספר הזמנת לקוח"/></label>
          <label>תחילת חלון אספקה<input type="datetime-local" value={form.requested_window_start} onChange={e=>setForm({...form,requested_window_start:e.target.value})}/></label>
          <label>סיום חלון אספקה<input type="datetime-local" value={form.requested_window_end} onChange={e=>setForm({...form,requested_window_end:e.target.value})}/></label>
          <label className="shipment-wide">הערות<textarea rows="2" maxLength={2000} value={form.notes} onChange={e=>setForm({...form,notes:e.target.value})}/></label>
        </div>
        <div className="fleet-panel-head" style={{marginTop:18}}><div><h3>שורות ההזמנה</h3><p>הכמויות נשמרות ביחידות מפורשות ולא מומרות למשקל.</p></div><button type="button" className="secondary-btn" onClick={addLine} disabled={form.lines.length>=200}><Plus size={15}/> הוספת שורה</button></div>
        <div className="driver-form-grid">{form.lines.map((line,index)=><div className="form-card shipment-wide" key={index} style={{padding:12,margin:0}}>
          <b>שורה {index+1}</b><div className="driver-form-grid" style={{marginTop:10}}>
            <label>קוד פריט<input maxLength={120} value={line.item_code} onChange={e=>updateLine(index,"item_code",e.target.value)}/></label>
            <label>תיאור<input required maxLength={300} value={line.description} onChange={e=>updateLine(index,"description",e.target.value)}/></label>
            <label>יחידה<select value={line.unit} onChange={e=>updateLine(index,"unit",e.target.value)}>{units.map(([value,label])=><option key={value} value={value}>{label}</option>)}</select></label>
            <label>כמות מוזמנת<input required type="number" min="0.001" step="0.001" value={line.ordered_quantity} onChange={e=>updateLine(index,"ordered_quantity",e.target.value)}/></label>
          </div>
          {form.lines.length>1&&<button type="button" className="secondary-btn" style={{marginTop:8}} onClick={()=>setForm(current=>({...current,lines:current.lines.filter((_,i)=>i!==index)}))}>הסרת שורה</button>}
        </div>)}</div>
        <div className="driver-form-actions"><button className="primary-btn" disabled={saving||customers.length===0}>{saving?"שומר…":"שמירת טיוטה"}</button><button type="button" className="secondary-btn" disabled={saving} onClick={()=>setShowForm(false)}>סגירה</button></div>
        {customers.length===0&&<p className="fleet-empty">יש להוסיף לקוח לפני יצירת הזמנת עבודה.</p>}
      </form>}
      <section className="fleet-panel" style={{marginTop:18}}>
        <div className="fleet-panel-head"><div><h3>רשימת הזמנות</h3><p>הזמנות והקצאות של הצי הנוכחי בלבד</p></div><button className="nav-link" onClick={refresh}><RefreshCw size={15}/> רענון</button></div>
        {orders.length===0?<div className="fleet-empty">עדיין לא נוצרו הזמנות עבודה.</div>:<>
          <div className="vehicle-list">
            {visibleOrders.map(order=><button type="button" key={order.id} className={"vehicle-row "+(selected?.id===order.id?"selected":"")} onClick={()=>{setSelectedId(order.id);setAllocationForm({work_order_line_id:"",shipment_id:"",shipment_line_id:"",allocated_quantity:"",review_reason:""});}}>
              <ClipboardList size={20}/><div style={{flex:1,minWidth:0,textAlign:"right"}}><b>{order.order_reference||"הזמנה ללא מספר"}</b><small>{order.customers?.display_name||"לקוח לא ידוע"} · {new Date(order.created_at).toLocaleDateString("he-IL")}</small></div>
              <span className={"status "+(order.status==="confirmed"?"status-blue":order.status==="cancelled"?"status-amber":"")}>{order.status==="draft"?"טיוטה":order.status==="confirmed"?"מאושרת":"בוטלה"}</span>
            </button>)}
          </div>
          {visibleOrders.length<orders.length&&<div className="driver-form-actions" style={{marginTop:12}}><button type="button" className="secondary-btn" onClick={()=>setVisibleOrderCount(count=>Math.min(count+100,orders.length))}>הצג עוד 100 הזמנות ({orders.length-visibleOrders.length} נותרו)</button></div>}
        </>}
      </section>
      {selected&&<section className="fleet-panel" style={{marginTop:18}}>
        <div className="fleet-panel-head"><div><h3>{selected.order_reference||"הזמנת עבודה"}</h3><p>{selected.customers?.display_name||"לקוח"} · {selected.status==="draft"?"טיוטה":selected.status==="confirmed"?"מאושרת":"בוטלה"}</p></div>
          <div className="drivers-header-actions">
            {selected.status==="draft"&&<button className="primary-btn" disabled={saving} onClick={()=>runOrderAction("confirm_work_order",selected)}><CheckCircle2 size={15}/> אישור הזמנה</button>}
            {canCancelRoles.includes(fleet?.role)&&selected.status!=="cancelled"&&<button className="secondary-btn" disabled={saving} onClick={()=>{const reason=window.prompt("סיבת ביטול ההזמנה (לפחות 8 תווים):");if(reason!==null&&reason.trim().length>=8)runOrderAction("cancel_work_order",selected,reason.trim());else if(reason!==null)setError("נדרשת סיבת ביטול של לפחות 8 תווים.");}}><XCircle size={15}/> ביטול</button>}
          </div>
        </div>
        <div className="fleet-stats" style={{marginTop:12}}>
          <article><Package/><strong>{selectedLines.filter(line=>line.pricing_status!=="unpriced").length}/{selectedLines.length}</strong><span>שורות עם מחיר</span></article>
          <article><CheckCircle2/><strong>{money(selectedLines.reduce((sum,line)=>sum+Number(line.line_net_total||0),0),selectedLines.find(line=>line.currency)?.currency||"ILS")}</strong><span>סה״כ לפני מע״מ</span></article>
          <article><Package/><strong>{money(selectedLines.reduce((sum,line)=>sum+Number(line.line_vat_amount||0),0),selectedLines.find(line=>line.currency)?.currency||"ILS")}</strong><span>מע״מ</span></article>
          <article><Package/><strong>{money(selectedLines.reduce((sum,line)=>sum+Number(line.line_gross_total||0),0),selectedLines.find(line=>line.currency)?.currency||"ILS")}</strong><span>סה״כ כולל מע״מ</span></article>
        </div>
        <div className="vehicle-list">
          {selectedLines.map(line=>{
            const active=selectedAllocations.filter(a=>a.work_order_line_id===line.id&&a.status==="active");
            const allocated=active.reduce((sum,a)=>sum+Number(a.allocated_quantity),0);
            return <article className="vehicle-row" key={line.id}>
              <Package size={18}/>
              <div style={{flex:1,minWidth:0}}>
                <b>{line.description}</b>
                <small>{line.item_code||"ללא קוד פריט"} · {units.find(u=>u[0]===line.unit)?.[1]||line.unit}</small>
                <small>{line.pricing_status==="unpriced"?"לא תומחר":line.price_source==="manual_override"?"מחיר חריג שאושר":line.price_source==="customer_list"?"מחירון לקוח":"מחירון בסיס"} · {line.unit_price===null?"—":money(line.unit_price,line.currency||"ILS")} ליחידה</small>
                {line.pricing_status!=="unpriced"&&<small>נטו {money(line.line_net_total,line.currency||"ILS")} · מע״מ {money(line.line_vat_amount,line.currency||"ILS")} · כולל {money(line.line_gross_total,line.currency||"ILS")}</small>}
              </div>
              <div style={{textAlign:"left"}}>
                <b>{fmt(allocated)} / {fmt(line.ordered_quantity)}</b><small>הוקצו / הוזמנו</small>
                {selected.status==="draft"&&line.pricing_status==="unpriced"&&<small style={{color:"#a15c00"}}>נדרש מחיר לפני אישור</small>}
              </div>
              {selected.status==="draft"&&<div style={{display:"grid",gap:6}}>
                {line.pricing_status!=="approved_override"&&<button type="button" className="secondary-btn" disabled={saving} onClick={()=>refreshLinePrice(line)}>רענון מחירון</button>}
                {canCancelRoles.includes(fleet?.role)&&<button type="button" className="secondary-btn" disabled={saving} onClick={()=>overrideLinePrice(line)}>מחיר חריג</button>}
              </div>}
            </article>;
          })}
        </div>
        {selected.status==="confirmed"&&<form className="form-card driver-form" onSubmit={allocate} style={{marginTop:16}}>
          <h3>שיוך כמות למשלוח</h3>
          <p>המערכת תאפשר שיוך רק לאותו לקוח, באותה יחידת מידה, ותמנע חריגה מהכמות בהזמנה או במשלוח.</p>
          <div className="driver-form-grid">
            <label>שורת הזמנה<select required value={allocationForm.work_order_line_id} onChange={e=>setAllocationForm({...allocationForm,work_order_line_id:e.target.value,shipment_line_id:""})}><option value="">בחירת שורה…</option>{selectedLines.map(l=><option key={l.id} value={l.id}>{l.line_no}. {l.description} · {fmt(l.ordered_quantity)} {l.unit}</option>)}</select></label>
            <label>משלוח של אותו לקוח<select required value={allocationForm.shipment_id} onChange={e=>setAllocationForm({...allocationForm,shipment_id:e.target.value,shipment_line_id:""})}><option value="">בחירת משלוח…</option>{availableShipments.map(s=><option key={s.id} value={s.id}>{s.delivery_reference||s.customer_reference||s.id.slice(0,8)} · {s.customer_name}</option>)}</select></label>
            <label>שורת מטען במשלוח<select required value={allocationForm.shipment_line_id} onChange={e=>setAllocationForm({...allocationForm,shipment_line_id:e.target.value})}><option value="">בחירת שורת מטען…</option>{shipmentLines.filter(l=>l.shipment_id===allocationForm.shipment_id).map(l=><option key={l.id} value={l.id}>{l.description} · {fmt(l.planned_quantity)} {l.unit}</option>)}</select></label>
            <label>כמות לשיוך<input required type="number" min="0.001" step="0.001" value={allocationForm.allocated_quantity} onChange={e=>setAllocationForm({...allocationForm,allocated_quantity:e.target.value})}/></label>
            <label className="shipment-wide">הערת בדיקה אנושית (נדרשת כאשר אין קוד פריט תואם)<textarea rows="2" maxLength={500} value={allocationForm.review_reason} onChange={e=>setAllocationForm({...allocationForm,review_reason:e.target.value})}/></label>
          </div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={saving||availableShipments.length===0}><Link2 size={15}/> שיוך למשלוח</button></div>
          {availableShipments.length===0&&<p className="fleet-empty">אין כרגע משלוחים מתאימים ללקוח זה בסטטוס מתוכנן או משויך.</p>}
        </form>}
        {selectedAllocations.length>0&&<div className="fleet-panel" style={{marginTop:16}}>
          <div className="fleet-panel-head"><div><h3>היסטוריית הקצאות</h3><p>כל שינוי נשמר עם סיבה וזהות מבצע.</p></div></div>
          {selectedAllocations.map(a=>{
            const shipment=shipments.find(s=>s.id===a.shipment_id);
            const line=shipmentLines.find(l=>l.id===a.shipment_line_id);
            return <article className="vehicle-row" key={a.id}>
              <Link2 size={17}/><div style={{flex:1,minWidth:0}}><b>{shipment?.delivery_reference||shipment?.customer_reference||"משלוח"}</b><small>{line?.description||"שורת מטען"} · {fmt(a.allocated_quantity)} {line?.unit||""} · {a.status==="active"?"פעילה":"שוחררה"}</small>{a.review_reason&&<small>בדיקה: {a.review_reason}</small>}{a.release_reason&&<small>שחרור: {a.release_reason}</small>}</div>
              {a.status==="active"&&selected.status!=="cancelled"&&<button type="button" className="secondary-btn" disabled={saving} onClick={()=>releaseAllocation(a)}>שחרור</button>}
            </article>;
          })}
        </div>}
      </section>}
    </section>
  </main>;
}
