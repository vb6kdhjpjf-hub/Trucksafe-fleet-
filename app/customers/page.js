"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { ArrowRight, Building2, MapPin, Plus, RefreshCw, Truck, Users, ClipboardList, Tags } from "lucide-react";

const emptyCustomer = () => ({display_name:"",customer_code:"",legal_name:"",contact_name:"",phone:"",email:"",notes:""});
const emptySite = () => ({site_name:"",address:"",city:"",postal_code:"",contact_name:"",contact_phone:"",delivery_instructions:""});
const managerRoles = ["owner","fleet_manager","dispatcher"];
const masterDataRoles = ["owner","fleet_manager"];
const viewRoles = ["owner","fleet_manager","dispatcher"];
function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}
async function loadAllRows(buildQuery,{pageSize=500,maxRows=10000,message="טעינת הרשומות נכשלה."}={}){
  const rows=[];
  for(let offset=0;offset<maxRows;offset+=pageSize){
    const {data,error}=await buildQuery().range(offset,offset+pageSize-1);
    if(error)throw error;
    const page=data||[];
    rows.push(...page);
    if(page.length<pageSize)return rows;
  }
  throw new Error(message+" המאגר חרג ממגבלת הטעינה הבטוחה; לא הוצגה רשימה חלקית.");
}

export default function CustomersPage(){
  const router = useRouter();
  const [fleet,setFleet] = useState(null);
  const [customers,setCustomers] = useState([]);
  const [sites,setSites] = useState([]);
  const [customerForm,setCustomerForm] = useState(emptyCustomer);
  const [siteForm,setSiteForm] = useState(emptySite);
  const [selectedCustomerId,setSelectedCustomerId] = useState("");
  const [showCustomerForm,setShowCustomerForm] = useState(false);
  const [showSiteForm,setShowSiteForm] = useState(false);
  const [editingCustomerId,setEditingCustomerId] = useState("");
  const [editingSiteId,setEditingSiteId] = useState("");
  const [loading,setLoading] = useState(true);
  const [saving,setSaving] = useState(false);
  const [message,setMessage] = useState("");
  const authUserIdRef = useRef(null);
  const authGenerationRef = useRef(0), loadGenerationRef = useRef(0), savingRef = useRef(false);
  const customerRequestRef = useRef(null), siteRequestRef = useRef(null);
  const canManage = managerRoles.includes(fleet?.role);
  const canView = viewRoles.includes(fleet?.role);
  const canEditMasterData = masterDataRoles.includes(fleet?.role);
  const selectedCustomer = customers.find(customer=>customer.id===selectedCustomerId) || null;

  const load = useCallback(async(fleetId,authGeneration=authGenerationRef.current)=>{
    const requestGeneration=++loadGenerationRef.current;
    const isCurrent=()=>authGeneration===authGenerationRef.current&&requestGeneration===loadGenerationRef.current;
    const [nextCustomers,nextSites] = await withTimeout(Promise.all([
      loadAllRows(()=>supabase.from("customers")
        .select("id,display_name,customer_code,legal_name,contact_name,phone,email,notes,status,created_at")
        .eq("fleet_id",fleetId).eq("status","active").order("display_name").order("id"),{
          message:"טעינת מאגר הלקוחות ואתרי האספקה ארכה יותר מדי."
        }),
      loadAllRows(()=>supabase.from("customer_sites")
        .select("id,customer_id,site_name,address,city,postal_code,contact_name,contact_phone,delivery_instructions,is_active,created_at")
        .eq("fleet_id",fleetId).eq("is_active",true).order("site_name").order("id"),{
          message:"טעינת מאגר הלקוחות ואתרי האספקה ארכה יותר מדי."
        })
    ]),15000,"טעינת מאגר הלקוחות ואתרי האספקה ארכה יותר מדי.");
    if(!isCurrent())return;
    setCustomers(nextCustomers);
    setSites(nextSites);
    setSelectedCustomerId(current=>nextCustomers.some(customer=>customer.id===current)?current:(nextCustomers[0]?.id||""));
  },[]);

  useEffect(()=>{
    let alive=true;
    const clearPrivateState=()=>{
      authGenerationRef.current+=1;loadGenerationRef.current+=1;
      setFleet(null);setCustomers([]);setSites([]);setCustomerForm(emptyCustomer());setSiteForm(emptySite());
      setSelectedCustomerId("");setShowCustomerForm(false);setShowSiteForm(false);setEditingCustomerId("");setEditingSiteId("");setSaving(false);savingRef.current=false;customerRequestRef.current=null;siteRequestRef.current=null;setMessage("");setLoading(true);
    };
    const initialAuthGeneration=authGenerationRef.current;
    (async()=>{
      try{
        if(!isSupabaseConfigured) throw new Error("חיבור Supabase לא מוגדר.");
        const {data:{session},error:sessionError}=await withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.");
        if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
        if(sessionError || !session){router.replace("/");return;}
        authUserIdRef.current=session.user.id;
        const {data,error}=await withTimeout(resolveFleetWorkspace(supabase,session.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
        if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
        if(error) throw new Error(error.message || error.code || "לא ניתן לאמת את סביבת הצי.");
        setFleet(data.fleet);
        if(!viewRoles.includes(data.fleet.role)){
          setMessage("הגישה למאגר הלקוחות מוגבלת לבעלים, מנהל צי ומפעיל.");
          setLoading(false);
          return;
        }
        await load(data.fleet.id,initialAuthGeneration);
        if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);
      }catch(error){
        if(alive&&initialAuthGeneration===authGenerationRef.current){setMessage("טעינת מאגר הלקוחות נכשלה: "+(error?.message||"שגיאה"));setLoading(false);}
      }
    })();
    const {data:{subscription}}=supabase.auth.onAuthStateChange((_event,session)=>{
      if(!session){
        authUserIdRef.current=null;clearPrivateState();router.replace("/");
        return;
      }
      if(authUserIdRef.current && session.user.id!==authUserIdRef.current){
        clearPrivateState();authUserIdRef.current=session.user.id;
        if(typeof window!=="undefined")window.location.replace("/");
      }else if(session.user.id)authUserIdRef.current=session.user.id;
    });
    return ()=>{alive=false;authGenerationRef.current+=1;loadGenerationRef.current+=1;subscription.unsubscribe();};
  },[router,load]);

  async function refresh(){
    if(!fleet)return;
    const generation=authGenerationRef.current,userId=authUserIdRef.current;
    const isCurrent=()=>generation===authGenerationRef.current&&userId===authUserIdRef.current;
    try{await load(fleet.id,generation);if(isCurrent())setMessage("מאגר הלקוחות עודכן.");}
    catch(error){if(isCurrent())setMessage("רענון נכשל: "+(error?.message||"שגיאה"));}
  }

  async function createCustomer(event){
    event.preventDefault();
    if(!fleet || !canManage || saving || savingRef.current)return;
    if(!customerForm.display_name.trim()){setMessage("יש להזין שם לקוח.");return;}
    const actionGeneration=authGenerationRef.current,actionUserId=authUserIdRef.current;
    const isCurrent=()=>actionGeneration===authGenerationRef.current&&actionUserId===authUserIdRef.current;
    savingRef.current=true;setSaving(true);setMessage("");
    try{
      const payload={
        p_fleet_id:fleet.id,
        p_display_name:customerForm.display_name.trim(),
        p_customer_code:customerForm.customer_code.trim()||null,
        p_legal_name:customerForm.legal_name.trim()||null,
        p_contact_name:customerForm.contact_name.trim()||null,
        p_phone:customerForm.phone.trim()||null,
        p_email:customerForm.email.trim().toLowerCase()||null,
        p_notes:customerForm.notes.trim()||null
      };
      const requestPayload=JSON.stringify(payload);
      if(!customerRequestRef.current||customerRequestRef.current.payload!==requestPayload)customerRequestRef.current={payload:requestPayload,id:globalThis.crypto.randomUUID()};
      const {data,error}=await withTimeout(supabase.rpc("create_customer_idempotent",{...payload,p_request_id:customerRequestRef.current.id}),15000,"שמירת הלקוח ארכה יותר מדי. ניתן לנסות שוב בבטחה; מזהה הבקשה נשמר כדי למנוע כפילות.");
      if(error)throw error;
      if(!isCurrent())return;
      if(data)setSelectedCustomerId(data);
      customerRequestRef.current=null;
      setCustomerForm(emptyCustomer());setShowCustomerForm(false);
      try{
        await load(fleet.id,actionGeneration);
        if(isCurrent())setMessage("הלקוח נשמר בהצלחה.");
      }catch(refreshError){
        if(isCurrent())setMessage("הלקוח נשמר, אך הרשימה לא התרעננה. רענן את המאגר לפני ניסיון נוסף.");
      }
    }catch(error){if(isCurrent())setMessage(error?.message?.includes("ארכה יותר מדי")?"לא ניתן לוודא אם הלקוח נשמר. רענן את המאגר ובדוק לפני ניסיון נוסף.":"שמירת הלקוח נכשלה: "+(error?.message||"שגיאה"));}
    finally{savingRef.current=false;if(isCurrent())setSaving(false);}
  }

  function beginEditCustomer(customer){
    setCustomerForm({display_name:customer.display_name||"",customer_code:customer.customer_code||"",legal_name:customer.legal_name||"",contact_name:customer.contact_name||"",phone:customer.phone||"",email:customer.email||"",notes:customer.notes||""});
    setEditingCustomerId(customer.id);setShowCustomerForm(true);setShowSiteForm(false);setMessage("");
  }
  async function saveCustomerEdit(event){
    event.preventDefault();if(!fleet||!canEditMasterData||!editingCustomerId||saving||savingRef.current)return;
    if(!customerForm.display_name.trim()){setMessage("יש להזין שם לקוח.");return;}
    const gen=authGenerationRef.current,uid=authUserIdRef.current,isCurrent=()=>gen===authGenerationRef.current&&uid===authUserIdRef.current;
    savingRef.current=true;setSaving(true);setMessage("");
    try{
      const {error}=await withTimeout(supabase.rpc("update_customer",{p_fleet_id:fleet.id,p_customer_id:editingCustomerId,p_display_name:customerForm.display_name.trim(),p_customer_code:customerForm.customer_code.trim()||null,p_legal_name:customerForm.legal_name.trim()||null,p_contact_name:customerForm.contact_name.trim()||null,p_phone:customerForm.phone.trim()||null,p_email:customerForm.email.trim().toLowerCase()||null,p_notes:customerForm.notes.trim()||null}),15000,"עדכון פרטי הלקוח ארך יותר מדי.");
      if(error)throw error;if(!isCurrent())return;
      setEditingCustomerId("");setCustomerForm(emptyCustomer());setShowCustomerForm(false);
      try{await load(fleet.id,gen);if(isCurrent())setMessage("פרטי הלקוח עודכנו ונרשמו ביומן הבקרה.");}catch{if(isCurrent())setMessage("הלקוח עודכן, אך הרשימה לא התרעננה. רענן לפני ניסיון נוסף.");}
    }catch(error){if(isCurrent())setMessage("עדכון הלקוח נכשל: "+(error?.message||"שגיאה"));}
    finally{savingRef.current=false;if(isCurrent())setSaving(false);}
  }
  async function archiveCustomer(customer){
    if(!fleet||!canEditMasterData||saving||savingRef.current)return;
    if(!window.confirm("לארכב את "+customer.display_name+"? הלקוח יוסר מהרשימה הפעילה, אך היסטוריית המשלוחים והמסמכים תישמר. לא ניתן לארכב לקוח שיש לו אתרי אספקה פעילים."))return;
    const gen=authGenerationRef.current,uid=authUserIdRef.current,isCurrent=()=>gen===authGenerationRef.current&&uid===authUserIdRef.current;
    savingRef.current=true;setSaving(true);setMessage("");
    try{const {error}=await withTimeout(supabase.rpc("archive_customer",{p_fleet_id:fleet.id,p_customer_id:customer.id}),15000,"ארכוב הלקוח ארך יותר מדי.");if(error)throw error;if(!isCurrent())return;try{await load(fleet.id,gen);if(isCurrent())setMessage("הלקוח הועבר לארכיון. ההיסטוריה נשמרה.");}catch{if(isCurrent())setMessage("הלקוח הועבר לארכיון, אך הרשימה לא התרעננה. רענן את המאגר.");}}
    catch(error){if(isCurrent())setMessage("ארכוב הלקוח נכשל: "+(error?.message||"שגיאה"));}
    finally{savingRef.current=false;if(isCurrent())setSaving(false);}
  }
  function beginEditSite(site){
    setSelectedCustomerId(site.customer_id);setSiteForm({site_name:site.site_name||"",address:site.address||"",city:site.city||"",postal_code:site.postal_code||"",contact_name:site.contact_name||"",contact_phone:site.contact_phone||"",delivery_instructions:site.delivery_instructions||""});
    setEditingSiteId(site.id);setShowSiteForm(true);setShowCustomerForm(false);setMessage("");
  }
  async function saveSiteEdit(event){
    event.preventDefault();if(!fleet||!canEditMasterData||!editingSiteId||!selectedCustomer||saving||savingRef.current)return;
    if(!siteForm.site_name.trim()||!siteForm.address.trim()){setMessage("יש להזין שם אתר וכתובת אספקה.");return;}
    const gen=authGenerationRef.current,uid=authUserIdRef.current,isCurrent=()=>gen===authGenerationRef.current&&uid===authUserIdRef.current;
    savingRef.current=true;setSaving(true);setMessage("");
    try{
      const {error}=await withTimeout(supabase.rpc("update_customer_site",{p_fleet_id:fleet.id,p_customer_id:selectedCustomer.id,p_site_id:editingSiteId,p_site_name:siteForm.site_name.trim(),p_address:siteForm.address.trim(),p_city:siteForm.city.trim()||null,p_postal_code:siteForm.postal_code.trim()||null,p_contact_name:siteForm.contact_name.trim()||null,p_contact_phone:siteForm.contact_phone.trim()||null,p_delivery_instructions:siteForm.delivery_instructions.trim()||null}),15000,"עדכון אתר האספקה ארך יותר מדי.");
      if(error)throw error;if(!isCurrent())return;
      setEditingSiteId("");setSiteForm(emptySite());setShowSiteForm(false);
      try{await load(fleet.id,gen);if(isCurrent())setMessage("פרטי אתר האספקה עודכנו ונרשמו ביומן הבקרה.");}catch{if(isCurrent())setMessage("האתר עודכן, אך הרשימה לא התרעננה. רענן לפני ניסיון נוסף.");}
    }catch(error){if(isCurrent())setMessage("עדכון אתר האספקה נכשל: "+(error?.message||"שגיאה"));}
    finally{savingRef.current=false;if(isCurrent())setSaving(false);}
  }
  async function archiveSite(site){
    if(!fleet||!canEditMasterData||saving||savingRef.current)return;
    if(!window.confirm("לארכב את אתר האספקה "+site.site_name+"? היסטוריית המשלוחים תישמר."))return;
    const gen=authGenerationRef.current,uid=authUserIdRef.current,isCurrent=()=>gen===authGenerationRef.current&&uid===authUserIdRef.current;
    savingRef.current=true;setSaving(true);setMessage("");
    try{const {error}=await withTimeout(supabase.rpc("archive_customer_site",{p_fleet_id:fleet.id,p_customer_id:site.customer_id,p_site_id:site.id}),15000,"ארכוב אתר האספקה ארך יותר מדי.");if(error)throw error;if(!isCurrent())return;try{await load(fleet.id,gen);if(isCurrent())setMessage("אתר האספקה הועבר לארכיון. ההיסטוריה נשמרה.");}catch{if(isCurrent())setMessage("אתר האספקה הועבר לארכיון, אך הרשימה לא התרעננה. רענן את המאגר.");}}
    catch(error){if(isCurrent())setMessage("ארכוב אתר האספקה נכשל: "+(error?.message||"שגיאה"));}
    finally{savingRef.current=false;if(isCurrent())setSaving(false);}
  }

  async function createSite(event){
    event.preventDefault();
    if(!fleet || !canManage || !selectedCustomer || saving || savingRef.current)return;
    if(!siteForm.site_name.trim() || !siteForm.address.trim()){setMessage("יש להזין שם אתר וכתובת אספקה.");return;}
    const actionGeneration=authGenerationRef.current,actionUserId=authUserIdRef.current;
    const isCurrent=()=>actionGeneration===authGenerationRef.current&&actionUserId===authUserIdRef.current;
    savingRef.current=true;setSaving(true);setMessage("");
    try{
      const payload={
        p_fleet_id:fleet.id,p_customer_id:selectedCustomer.id,
        p_site_name:siteForm.site_name.trim(),p_address:siteForm.address.trim(),
        p_city:siteForm.city.trim()||null,p_postal_code:siteForm.postal_code.trim()||null,
        p_contact_name:siteForm.contact_name.trim()||null,p_contact_phone:siteForm.contact_phone.trim()||null,
        p_delivery_instructions:siteForm.delivery_instructions.trim()||null
      };
      const requestPayload=JSON.stringify(payload);
      if(!siteRequestRef.current||siteRequestRef.current.payload!==requestPayload)siteRequestRef.current={payload:requestPayload,id:globalThis.crypto.randomUUID()};
      const {error}=await withTimeout(supabase.rpc("create_customer_site_idempotent",{...payload,p_request_id:siteRequestRef.current.id}),15000,"שמירת אתר האספקה ארכה יותר מדי. ניתן לנסות שוב בבטחה; מזהה הבקשה נשמר כדי למנוע כפילות.");
      if(error)throw error;
      if(!isCurrent())return;
      siteRequestRef.current=null;
      setSiteForm(emptySite());setShowSiteForm(false);
      try{
        await load(fleet.id,actionGeneration);
        if(isCurrent())setMessage("אתר האספקה נשמר בהצלחה.");
      }catch(refreshError){
        if(isCurrent())setMessage("אתר האספקה נשמר, אך הרשימה לא התרעננה. רענן את המאגר לפני ניסיון נוסף.");
      }
    }catch(error){if(isCurrent())setMessage(error?.message?.includes("ארכה יותר מדי")?"לא ניתן לוודא אם אתר האספקה נשמר. רענן את המאגר ובדוק לפני ניסיון נוסף.":"שמירת אתר האספקה נכשלה: "+(error?.message||"שגיאה"));}
    finally{savingRef.current=false;if(isCurrent())setSaving(false);}
  }

  if(loading)return <main className="auth-wrap"><section className="auth-card">טוען מאגר לקוחות…</section></main>;

  return <main className="fleet-home maintenance-page" dir="rtl">
    <header className="fleet-header">
      <div className="auth-brand"><span><Building2 size={24}/></span><div><h1>TruckSafe</h1><small>לקוחות ואתרי אספקה</small></div></div>
      <div className="drivers-header-actions">
        <a className="nav-link" href="/"><ArrowRight size={16}/> לוח הבקרה</a>
        <a className="nav-link" href="/shipments"><Truck size={16}/> משלוחים</a>
        <a className="nav-link" href="/work-orders"><ClipboardList size={16}/> הזמנות עבודה</a>
        <a className="nav-link" href="/price-lists"><Tags size={16}/> מחירונים</a>
      </div>
    </header>
    <section className="fleet-content">
      <div className="fleet-welcome">
        <div><small>צי: {fleet?.name||"הצי הפעיל"}</small><h2>מאגר לקוחות ואתרי אספקה</h2><p>פרטי לקוח מנוהלים בנפרד מכתובת המסירה שנשמרת בצילום המשלוח.</p></div>
        {canManage&&<button className="primary-btn" onClick={()=>{setShowCustomerForm(value=>!value);setMessage("");}}><Plus size={16}/> לקוח חדש</button>}
      </div>
      {message&&<div className="notice" role="status">{message}</div>}
      {!canView&&<div className="notice">אין לך הרשאה לצפות במאגר הלקוחות.</div>}
      {canView&&<>
        <div className="fleet-stats">
          <article><Users/><strong>{customers.length}</strong><span>לקוחות פעילים</span></article>
          <article><MapPin/><strong>{sites.length}</strong><span>אתרי אספקה פעילים</span></article>
          <article><Building2/><strong>{customers.filter(customer=>customer.customer_code).length}</strong><span>לקוחות עם מספר עסק</span></article>
          <article><RefreshCw/><strong>{fleet?.role==="dispatcher"?"תפעול":"ניהול"}</strong><span>הרשאה לפי תפקיד</span></article>
        </div>
        {showCustomerForm&&canManage&&<form className="form-card driver-form" onSubmit={editingCustomerId?saveCustomerEdit:createCustomer}>
          <h3>{editingCustomerId?"עריכת פרטי לקוח":"רישום לקוח חדש"}</h3>
          <div className="driver-form-grid">
            <label>שם לקוח / חברה<input required maxLength={160} value={customerForm.display_name} onChange={event=>setCustomerForm({...customerForm,display_name:event.target.value})}/></label>
            <label>שם משפטי<input maxLength={200} value={customerForm.legal_name} onChange={event=>setCustomerForm({...customerForm,legal_name:event.target.value})}/></label>
            <label>קוד לקוח במערכת<input maxLength={80} value={customerForm.customer_code} onChange={event=>setCustomerForm({...customerForm,customer_code:event.target.value})}/></label>
            <label>איש קשר<input maxLength={160} value={customerForm.contact_name} onChange={event=>setCustomerForm({...customerForm,contact_name:event.target.value})}/></label>
            <label>טלפון<input type="tel" maxLength={40} value={customerForm.phone} onChange={event=>setCustomerForm({...customerForm,phone:event.target.value})}/></label>
            <label>דוא״ל<input type="email" maxLength={254} value={customerForm.email} onChange={event=>setCustomerForm({...customerForm,email:event.target.value})}/></label>
            <label className="shipment-wide">הערות<textarea rows="3" maxLength={2000} value={customerForm.notes} onChange={event=>setCustomerForm({...customerForm,notes:event.target.value})}/></label>
          </div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={saving}>{saving?"שומר…":editingCustomerId?"שמירת שינויים":"שמירת לקוח"}</button><button type="button" className="secondary-btn" disabled={saving} onClick={()=>{setShowCustomerForm(false);setEditingCustomerId("");setCustomerForm(emptyCustomer());}}>ביטול</button></div>
        </form>}
        <section className="fleet-panel" style={{marginTop:18}}>
          <div className="fleet-panel-head"><div><h3>לקוחות פעילים</h3><p>רשומות הלקוחות של הצי הנוכחי בלבד</p></div><button className="nav-link" onClick={refresh}><RefreshCw size={15}/> רענון</button></div>
          {customers.length===0?<div className="fleet-empty">עדיין לא נרשמו לקוחות. בעלים או מנהל צי יכולים להוסיף לקוח ראשון.</div>:
            <div className="vehicle-list">{customers.map(customer=>{
              const customerSites=sites.filter(site=>site.customer_id===customer.id);
              return <article className="vehicle-row" key={customer.id}>
                <Building2 size={20}/>
                <div style={{flex:1,minWidth:0}}>
                  <b>{customer.display_name}</b>
                  <small>{[customer.legal_name,customer.customer_code?("קוד לקוח "+customer.customer_code):null,customer.contact_name,customer.phone,customer.email].filter(Boolean).join(" · ")||"לא הוזנו פרטי קשר נוספים"}</small>
                  <small>{customerSites.length} אתרי אספקה פעילים</small>
                  {customerSites.map(site=><div key={site.id} style={{display:"flex",gap:10,alignItems:"flex-start",marginTop:10,paddingTop:8,borderTop:"1px solid var(--border, #e5e7eb)"}}><MapPin size={14}/><span style={{display:"grid",gap:3,minWidth:0}}><b>{site.site_name}</b><small>{[site.address,site.city,site.contact_name,site.contact_phone].filter(Boolean).join(" · ")}</small>{site.delivery_instructions&&<small>{site.delivery_instructions}</small>}</span>{canEditMasterData&&<div style={{display:"flex",gap:6,flexWrap:"wrap"}}><button type="button" className="secondary-btn" onClick={()=>beginEditSite(site)}>עריכה</button><button type="button" className="secondary-btn" disabled={saving} onClick={()=>archiveSite(site)}>ארכוב</button></div>}</div>)}
                </div>
                {canManage&&<div style={{display:"flex",gap:8,flexWrap:"wrap"}}>{canEditMasterData&&<><button type="button" className="secondary-btn" onClick={()=>beginEditCustomer(customer)}>עריכת לקוח</button><button type="button" className="secondary-btn" disabled={saving} onClick={()=>archiveCustomer(customer)}>ארכוב לקוח</button></>}<button type="button" className="secondary-btn" onClick={()=>{setSelectedCustomerId(customer.id);setShowSiteForm(value=>!value);setEditingSiteId("");setSiteForm(emptySite());}}>הוספת אתר</button></div>}
              </article>;
            })}</div>}
        </section>
        {showSiteForm&&canManage&&selectedCustomer&&<form className="form-card driver-form" onSubmit={editingSiteId?saveSiteEdit:createSite} style={{marginTop:18}}>
          <h3>{editingSiteId?"עריכת אתר אספקה":"אתר אספקה חדש"} · {selectedCustomer.display_name}</h3>
          <div className="driver-form-grid">
            <label>שם האתר<input required maxLength={160} value={siteForm.site_name} onChange={event=>setSiteForm({...siteForm,site_name:event.target.value})}/></label>
            <label>כתובת מלאה<input required maxLength={300} value={siteForm.address} onChange={event=>setSiteForm({...siteForm,address:event.target.value})}/></label>
            <label>עיר<input maxLength={100} value={siteForm.city} onChange={event=>setSiteForm({...siteForm,city:event.target.value})}/></label>
            <label>מיקוד<input maxLength={20} value={siteForm.postal_code} onChange={event=>setSiteForm({...siteForm,postal_code:event.target.value})}/></label>
            <label>איש קשר<input maxLength={160} value={siteForm.contact_name} onChange={event=>setSiteForm({...siteForm,contact_name:event.target.value})}/></label>
            <label>טלפון איש קשר<input type="tel" maxLength={40} value={siteForm.contact_phone} onChange={event=>setSiteForm({...siteForm,contact_phone:event.target.value})}/></label>
            <label className="shipment-wide">הנחיות פריקה<textarea rows="3" maxLength={1000} value={siteForm.delivery_instructions} onChange={event=>setSiteForm({...siteForm,delivery_instructions:event.target.value})}/></label>
          </div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={saving}>{saving?"שומר…":editingSiteId?"שמירת שינויים":"שמירת אתר אספקה"}</button><button type="button" className="secondary-btn" disabled={saving} onClick={()=>{setShowSiteForm(false);setEditingSiteId("");setSiteForm(emptySite());}}>ביטול</button></div>
        </form>}
        <p className="fleet-foot">עריכה וארכוב זמינים לבעלים ולמנהלי צי בלבד; כל שינוי מתועד ביומן אירועים. כתובות משלוח קיימות נשארות צילום היסטורי ואינן משתנות כאשר כרטיס הלקוח מתעדכן.</p>
      </>}
    </section>
  </main>;
}
