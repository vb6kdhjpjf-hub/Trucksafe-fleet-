"use client";

import { useCallback,useEffect,useRef,useState } from "react";
import { useRouter } from "next/navigation";
import { supabase,isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { ArrowRight,RefreshCw,Tags,Package,Plus,CheckCircle2,ShieldCheck } from "lucide-react";

const units=[["pallet","משטחים"],["carton","קרטונים"],["package","חבילות"],["piece","יחידות"],["roll","גלילים"],["bundle","אגדים"],["container","מכולות"],["kg","ק״ג"],["tonne","טון"]];
const roles=["owner","fleet_manager","dispatcher"];
const money=(v,c="ILS")=>new Intl.NumberFormat("he-IL",{style:"currency",currency:c,maximumFractionDigits:2}).format(Number(v)||0);
const emptyItem={item_code:"",description:"",unit:"carton"};
const emptyList={name:"",list_kind:"base",customer_id:"",currency:"ILS",is_default:true};
const emptyPrice={commercial_item_id:"",unit_price:"",vat_rate_bps:"1800",price_includes_vat:false};

export default function PriceListsPage(){
 const router=useRouter();
 const [fleet,setFleet]=useState(null);
 const [customers,setCustomers]=useState([]);
 const [items,setItems]=useState([]);
 const [lists,setLists]=useState([]);
 const [entries,setEntries]=useState([]);
 const [itemForm,setItemForm]=useState(emptyItem);
 const [listForm,setListForm]=useState(emptyList);
 const [priceForm,setPriceForm]=useState(emptyPrice);
 const [assignForm,setAssignForm]=useState({customer_id:"",price_list_id:""});
 const [selectedListId,setSelectedListId]=useState("");
 const [loading,setLoading]=useState(true);
 const [saving,setSaving]=useState(false);
 const [message,setMessage]=useState("");
 const [error,setError]=useState("");
 const authUserIdRef=useRef(null);
 const authGenerationRef=useRef(0);
 const canManage=["owner","fleet_manager"].includes(fleet?.role);
 const selectedList=lists.find(x=>x.id===selectedListId)||lists[0]||null;

 const load=useCallback(async(fleetId,authGeneration=authGenerationRef.current)=>{
  const userId=authUserIdRef.current;
  const isCurrent=()=>authGeneration===authGenerationRef.current&&userId===authUserIdRef.current;
  const [c,i,l]=await Promise.all([
   supabase.from("customers").select("id,display_name,default_price_list_id").eq("fleet_id",fleetId).eq("status","active").order("display_name"),
   supabase.from("commercial_items").select("id,item_code,description,unit,status").eq("fleet_id",fleetId).order("description"),
   supabase.from("price_lists").select("id,name,list_kind,customer_id,currency,is_default,status,customers(display_name)").eq("fleet_id",fleetId).order("created_at",{ascending:false})
  ]);
  if(!isCurrent())return;
  if(c.error||i.error||l.error)throw new Error(c.error?.message||i.error?.message||l.error?.message||"טעינת מחירונים נכשלה");
  const nextLists=l.data||[];
  const listIds=nextLists.map(x=>x.id);
  const e=listIds.length?await supabase.from("price_list_items").select("id,price_list_id,commercial_item_id,unit_price,vat_rate_bps,price_includes_vat,status,valid_from,valid_to,commercial_items(item_code,description,unit)").eq("fleet_id",fleetId).in("price_list_id",listIds).order("created_at",{ascending:false}):{data:[],error:null};
  if(!isCurrent())return;
  if(e.error)throw e.error;
  setCustomers(c.data||[]);setItems(i.data||[]);setLists(nextLists);setEntries(e.data||[]);
  setSelectedListId(current=>nextLists.some(x=>x.id===current)?current:(nextLists[0]?.id||""));
 },[]);

 useEffect(()=>{
  let alive=true;
  const clearPrivateState=()=>{
   authGenerationRef.current+=1;
   setFleet(null);setCustomers([]);setItems([]);setLists([]);setEntries([]);
   setSelectedListId("");setItemForm(emptyItem);setListForm(emptyList);setPriceForm(emptyPrice);
   setAssignForm({customer_id:"",price_list_id:""});setSaving(false);setMessage("");setError("");
  };
  const initialAuthGeneration=authGenerationRef.current;
  const {data:{subscription}}=supabase.auth.onAuthStateChange((_event,session)=>{
   const nextUserId=session?.user?.id||null;
   if(nextUserId&&authUserIdRef.current&&nextUserId!==authUserIdRef.current){
    clearPrivateState();authUserIdRef.current=nextUserId;
    if(typeof window!=="undefined")window.location.reload();
    return;
   }
   if(nextUserId)authUserIdRef.current=nextUserId;
   if(!session){
    authUserIdRef.current=null;clearPrivateState();router.replace("/");
   }
  });
  (async()=>{
   try{
    if(!isSupabaseConfigured)throw new Error("חיבור Supabase אינו מוגדר");
    const {data:{session},error:authError}=await supabase.auth.getSession();
    if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
    if(authError||!session){router.replace("/");return;}
    authUserIdRef.current=session.user.id;
    const {data,error:workspaceError}=await resolveFleetWorkspace(supabase,session.user.id);
    if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
    if(workspaceError)throw new Error(workspaceError.message||"לא ניתן לאמת את סביבת הצי");
    setFleet(data.fleet);
    if(!roles.includes(data.fleet.role)){setError("אין הרשאה לצפות במחירוני הצי.");setLoading(false);return;}
    await load(data.fleet.id,initialAuthGeneration);
    if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);
   }catch(e){if(alive&&initialAuthGeneration===authGenerationRef.current){setError("טעינת המחירונים נכשלה: "+(e?.message||"שגיאה"));setLoading(false);}}
  })();
  return ()=>{alive=false;authGenerationRef.current+=1;subscription.unsubscribe();};
 },[router,load]);

 async function refresh(){
  if(!fleet)return;setError("");setMessage("");
  try{await load(fleet.id);setMessage("הנתונים עודכנו.");}catch(e){setError("רענון נכשל: "+(e?.message||"שגיאה"));}
 }
 async function run(label,fn){
  if(!fleet||saving||!authUserIdRef.current)return;
  const actionGeneration=authGenerationRef.current;
  const actionUserId=authUserIdRef.current;
  const isCurrent=()=>actionGeneration===authGenerationRef.current&&actionUserId===authUserIdRef.current;
  setSaving(true);setError("");setMessage("");
  try{
   await fn();
   if(!isCurrent())return;
   try{await load(fleet.id,actionGeneration);if(isCurrent())setMessage(label);}
   catch(refreshError){if(isCurrent())setError("הפעולה נשמרה בהצלחה, אך רענון הנתונים נכשל: "+(refreshError?.message||"שגיאה")+". אין צורך לבצע את הפעולה שוב.");}
  }catch(e){if(isCurrent())setError("הפעולה לא הושלמה: "+(e?.message||"שגיאה"));}
  finally{if(isCurrent())setSaving(false);}
 }
 async function createItem(e){
  e.preventDefault();if(!canManage)return;
  await run("המוצר או השירות נוסף לקטלוג.",async()=>{
   const {error}=await supabase.rpc("create_commercial_item",{p_fleet_id:fleet.id,p_item_code:itemForm.item_code.trim(),p_description:itemForm.description.trim(),p_unit:itemForm.unit});
   if(error)throw error;setItemForm(emptyItem);
  });
 }
 async function createList(e){
  e.preventDefault();if(!canManage)return;
  if(listForm.list_kind==="customer"&&!listForm.customer_id){setError("יש לבחור לקוח למחירון.");return;}
  let createdId=null;
  await run("המחירון נוצר כטיוטה. הוסף מחירים ואז הפעל אותו.",async()=>{
   const {data,error}=await supabase.rpc("create_price_list",{p_fleet_id:fleet.id,p_name:listForm.name.trim(),p_list_kind:listForm.list_kind,p_customer_id:listForm.list_kind==="customer"?listForm.customer_id:null,p_currency:listForm.currency,p_is_default:listForm.list_kind==="base"&&listForm.is_default});
   if(error)throw error;createdId=data;setListForm(emptyList);
  });
  if(createdId)setSelectedListId(createdId);
 }
 async function setPrice(e){
  e.preventDefault();if(!canManage||!selectedList)return;
  await run("מחיר נשמר. מחיר קודם נשאר בהיסטוריה.",async()=>{
   const {error}=await supabase.rpc("set_price_list_item",{p_fleet_id:fleet.id,p_price_list_id:selectedList.id,p_commercial_item_id:priceForm.commercial_item_id,p_unit_price:Number(priceForm.unit_price),p_vat_rate_bps:Number(priceForm.vat_rate_bps),p_price_includes_vat:priceForm.price_includes_vat});
   if(error)throw error;setPriceForm(emptyPrice);
  });
 }
 async function activate(){
  if(!canManage||!selectedList)return;
  await run("המחירון הופעל.",async()=>{const {error}=await supabase.rpc("activate_price_list",{p_fleet_id:fleet.id,p_price_list_id:selectedList.id});if(error)throw error;});
 }
 async function assign(e){
  e.preventDefault();if(!canManage)return;
  await run("שיוך המחירון ללקוח עודכן.",async()=>{const {error}=await supabase.rpc("assign_customer_price_list",{p_fleet_id:fleet.id,p_customer_id:assignForm.customer_id,p_price_list_id:assignForm.price_list_id||null});if(error)throw error;});
 }

 if(loading)return <main className="auth-wrap"><section className="auth-card">טוען מחירונים…</section></main>;
 return <main className="fleet-home maintenance-page" dir="rtl">
  <header className="fleet-header">
   <div className="auth-brand"><span><Tags size={24}/></span><div><h1>TruckSafe</h1><small>מחירונים ומסחר</small></div></div>
   <div className="drivers-header-actions">
    <a className="nav-link" href="/"><ArrowRight size={16}/> לוח הבקרה</a>
    <a className="nav-link" href="/customers"><Package size={16}/> לקוחות</a>
    <a className="nav-link" href="/work-orders"><Tags size={16}/> הזמנות עבודה</a>
   </div>
  </header>
  <section className="fleet-content">
   <div className="fleet-welcome"><div><small>צי: {fleet?.name||"הצי הפעיל"}</small><h2>מחירונים וקטלוג</h2><p>מחירון בסיסי לכל הצי, מחירון ייעודי לכל לקוח ומחיר חריג המאושר בתוך הזמנת עבודה.</p></div><button className="nav-link" onClick={refresh}><RefreshCw size={15}/> רענון</button></div>
   {message&&<div className="notice" role="status"><CheckCircle2 size={16}/>{message}</div>}
   {error&&<div className="auth-message" role="alert">{error}</div>}
   <div className="fleet-stats">
    <article><Package/><strong>{items.length}</strong><span>פריטים בקטלוג</span></article>
    <article><Tags/><strong>{lists.filter(x=>x.status==="active").length}</strong><span>מחירונים פעילים</span></article>
    <article><ShieldCheck/><strong>{entries.filter(x=>x.status==="active").length}</strong><span>מחירים פעילים</span></article>
    <article><Package/><strong>{customers.filter(x=>x.default_price_list_id).length}</strong><span>לקוחות עם מחירון אישי</span></article>
   </div>
   {canManage&&<>
    <form className="form-card driver-form" onSubmit={createItem}>
     <h3>הוספת מוצר או שירות לקטלוג</h3>
     <div className="driver-form-grid">
      <label>קוד פריט<input required maxLength={120} value={itemForm.item_code} onChange={e=>setItemForm({...itemForm,item_code:e.target.value})}/></label>
      <label>תיאור<input required maxLength={300} value={itemForm.description} onChange={e=>setItemForm({...itemForm,description:e.target.value})}/></label>
      <label>יחידת מידה<select value={itemForm.unit} onChange={e=>setItemForm({...itemForm,unit:e.target.value})}>{units.map(u=><option key={u[0]} value={u[0]}>{u[1]}</option>)}</select></label>
     </div>
     <div className="driver-form-actions"><button className="primary-btn" disabled={saving}><Plus size={15}/> הוספת פריט</button></div>
    </form>
    <form className="form-card driver-form" onSubmit={createList} style={{marginTop:16}}>
     <h3>יצירת מחירון</h3>
     <div className="driver-form-grid">
      <label>שם המחירון<input required maxLength={160} value={listForm.name} onChange={e=>setListForm({...listForm,name:e.target.value})}/></label>
      <label>סוג מחירון<select value={listForm.list_kind} onChange={e=>setListForm({...listForm,list_kind:e.target.value,customer_id:""})}><option value="base">מחירון בסיסי</option><option value="customer">מחירון ייעודי ללקוח</option></select></label>
      {listForm.list_kind==="customer"&&<label>לקוח<select required value={listForm.customer_id} onChange={e=>setListForm({...listForm,customer_id:e.target.value})}><option value="">בחירת לקוח…</option>{customers.map(c=><option key={c.id} value={c.id}>{c.display_name}</option>)}</select></label>}
      <label>מטבע<select value={listForm.currency} onChange={e=>setListForm({...listForm,currency:e.target.value})}><option value="ILS">שקל חדש (ILS)</option><option value="USD">דולר (USD)</option><option value="EUR">אירו (EUR)</option></select></label>
      {listForm.list_kind==="base"&&<label className="shipment-wide"><input type="checkbox" checked={listForm.is_default} onChange={e=>setListForm({...listForm,is_default:e.target.checked})}/> מחירון ברירת מחדל לצי</label>}
     </div>
     <div className="driver-form-actions"><button className="primary-btn" disabled={saving}><Plus size={15}/> יצירת מחירון</button></div>
    </form>
   </>}
   <section className="fleet-panel" style={{marginTop:18}}>
    <div className="fleet-panel-head"><div><h3>מחירונים</h3><p>מחירון לקוח גובר על מחירון הבסיס עבור אותו פריט.</p></div></div>
    {lists.length===0?<div className="fleet-empty">עדיין לא נוצרו מחירונים.</div>:<div className="vehicle-list">
     {lists.map(list=><button type="button" key={list.id} className={"vehicle-row "+((selectedList?.id===list.id)?"selected":"")} onClick={()=>{setSelectedListId(list.id);setPriceForm(emptyPrice);}}>
      <Tags size={18}/><div style={{flex:1,minWidth:0,textAlign:"right"}}><b>{list.name}</b><small>{list.list_kind==="base"?"מחירון בסיס":("מחירון לקוח · "+(list.customers?.display_name||"לקוח"))} · {list.currency}{list.is_default?" · ברירת מחדל":""}</small></div>
      <span className={"status "+(list.status==="active"?"status-blue":list.status==="archived"?"status-amber":"")}>{list.status==="active"?"פעיל":list.status==="draft"?"טיוטה":"בארכיון"}</span>
     </button>)}
    </div>}
   </section>
   {selectedList&&<section className="fleet-panel" style={{marginTop:18}}>
    <div className="fleet-panel-head"><div><h3>{selectedList.name}</h3><p>{selectedList.currency} · {selectedList.list_kind==="base"?"מחירון בסיס":"מחירון לקוח"}</p></div>
     {canManage&&selectedList.status!=="active"&&<button className="primary-btn" disabled={saving} onClick={activate}><CheckCircle2 size={15}/> הפעלת מחירון</button>}
    </div>
    {canManage&&<form className="form-card driver-form" onSubmit={setPrice}>
     <h3>הוספת מחיר לפריט</h3>
     <div className="driver-form-grid">
      <label>מוצר / שירות<select required value={priceForm.commercial_item_id} onChange={e=>setPriceForm({...priceForm,commercial_item_id:e.target.value})}><option value="">בחירת פריט…</option>{items.filter(i=>i.status==="active").map(i=><option key={i.id} value={i.id}>{i.item_code} · {i.description} ({units.find(u=>u[0]===i.unit)?.[1]||i.unit})</option>)}</select></label>
      <label>מחיר ליחידה<input required type="number" min="0" step="0.0001" value={priceForm.unit_price} onChange={e=>setPriceForm({...priceForm,unit_price:e.target.value})}/></label>
      <label>מע״מ (באחוזים)<input required type="number" min="0" max="30" step="0.01" value={(Number(priceForm.vat_rate_bps)||0)/100} onChange={e=>setPriceForm({...priceForm,vat_rate_bps:String(Math.round(Number(e.target.value)*100))})}/></label>
      <label className="shipment-wide"><input type="checkbox" checked={priceForm.price_includes_vat} onChange={e=>setPriceForm({...priceForm,price_includes_vat:e.target.checked})}/> המחיר שהוזן כולל מע״מ</label>
     </div>
     <div className="driver-form-actions"><button className="primary-btn" disabled={saving||!items.length}><Plus size={15}/> שמירת מחיר</button></div>
     <small className="fleet-foot">עדכון מחיר יוצר רשומה חדשה ומשאיר את המחיר הקודם בהיסטוריה.</small>
    </form>}
    <div className="vehicle-list" style={{marginTop:12}}>
     {entries.filter(x=>x.price_list_id===selectedList.id).length===0?<div className="fleet-empty">אין עדיין מחירים במחירון זה.</div>:entries.filter(x=>x.price_list_id===selectedList.id).map(entry=><article className="vehicle-row" key={entry.id}>
      <Package size={18}/><div style={{flex:1,minWidth:0}}><b>{entry.commercial_items?.description||"פריט"} · {entry.commercial_items?.item_code||""}</b><small>{entry.commercial_items?.unit||""} · {entry.status==="active"?"מחיר נוכחי":"מחיר היסטורי"} · מע״מ {Number(entry.vat_rate_bps)/100}% {entry.price_includes_vat?"כולל":"בנוסף"}</small></div>
      <div style={{textAlign:"left"}}><b>{money(entry.unit_price,selectedList.currency)}</b><small>{new Date(entry.valid_from).toLocaleDateString("he-IL")}</small></div>
     </article>)}
    </div>
   </section>}
   {canManage&&<form className="form-card driver-form" onSubmit={assign} style={{marginTop:18}}>
    <h3>שיוך מחירון ללקוח</h3><p>המחירון האישי חל רק על הלקוח שנבחר. אם לא קיים מחיר לפריט, המערכת תחפש אותו במחירון הבסיס.</p>
    <div className="driver-form-grid">
     <label>לקוח<select required value={assignForm.customer_id} onChange={e=>setAssignForm({customer_id:e.target.value,price_list_id:""})}><option value="">בחירת לקוח…</option>{customers.map(c=><option key={c.id} value={c.id}>{c.display_name}</option>)}</select></label>
     <label>מחירון אישי<select value={assignForm.price_list_id} onChange={e=>setAssignForm({...assignForm,price_list_id:e.target.value})}><option value="">ללא — שימוש במחירון הבסיס</option>{lists.filter(l=>l.status==="active"&&l.list_kind==="customer"&&l.customer_id===assignForm.customer_id).map(l=><option key={l.id} value={l.id}>{l.name}</option>)}</select></label>
    </div>
    <div className="driver-form-actions"><button className="primary-btn" disabled={saving||!assignForm.customer_id}>שמירת שיוך</button></div>
   </form>}
   <p className="fleet-foot">המחירים שנקלטו בהזמנת עבודה נשמרים כהעתק היסטורי. מחירון חדש לא משנה הזמנות שאושרו.</p>
  </section>
 </main>;
}
