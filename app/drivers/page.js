"use client";

import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { getIsraelCalendarDate, differenceInCalendarDays } from "../../lib/israel-date.mjs";
import { Truck, ArrowRight, Plus, Pencil, Phone, IdCard, CalendarDays, Users, LogOut } from "lucide-react";

const emptyForm = { full_name: "", phone: "", license_number: "", license_class: "", license_expires_at: "" };
function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}

export default function DriversPage() {
  const router = useRouter();
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [session, setSession] = useState(null);
  const [fleet, setFleet] = useState(null);
  const [drivers, setDrivers] = useState([]);
  const [form, setForm] = useState(emptyForm);
  const [editing, setEditing] = useState(null);
  const [showForm, setShowForm] = useState(false);
  const [message, setMessage] = useState("");
  const [inviteTarget, setInviteTarget] = useState(null);
  const [inviteEmail, setInviteEmail] = useState("");
  const [recoveryTarget, setRecoveryTarget] = useState(null);
  const [recoveryEmail, setRecoveryEmail] = useState("");
  const authGenerationRef = useRef(0);
  const authUserIdRef = useRef(null);
  const saveInFlightRef = useRef(null), createRequestRef = useRef(null), statusInFlightRef = useRef(null), inviteInFlightRef = useRef(null), recoveryInFlightRef = useRef(null);

  useEffect(() => {
    if (!isSupabaseConfigured) { setMessage("החיבור למסד הנתונים אינו מוגדר."); setLoading(false); return; }
    let alive = true;
    const initialAuthGeneration = authGenerationRef.current;
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, nextSession) => {
      const nextUserId = nextSession?.user?.id || null;
      if (nextUserId && authUserIdRef.current && nextUserId !== authUserIdRef.current) {
        authGenerationRef.current += 1;
        setSession(null); setFleet(null); setDrivers([]);
        setEditing(null); setShowForm(false); setForm(emptyForm); saveInFlightRef.current=null; createRequestRef.current=null; statusInFlightRef.current=null;inviteInFlightRef.current=null;recoveryInFlightRef.current=null; setMessage("");
        authUserIdRef.current = nextUserId;
        if (typeof window !== "undefined") window.location.reload();
        return;
      }
      if (nextUserId) authUserIdRef.current = nextUserId;
      if (!nextSession) {
        authUserIdRef.current = null;
        authGenerationRef.current += 1;
        setSession(null); setFleet(null); setDrivers([]);
        setEditing(null); setShowForm(false); setForm(emptyForm); setBusy(false); saveInFlightRef.current=null; createRequestRef.current=null; statusInFlightRef.current=null; inviteInFlightRef.current=null; recoveryInFlightRef.current=null; setMessage("");
        router.replace("/");
      }
    });
    withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.").then(async ({ data, error }) => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (error || !data.session) { router.replace("/"); return; }
      authUserIdRef.current = data.session.user.id;
      setSession(data.session);
      await loadWorkspace(data.session.user, initialAuthGeneration);
      if (alive && initialAuthGeneration === authGenerationRef.current) setLoading(false);
    }).catch(error => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      setMessage("לא הצלחנו לטעון את רשימת הנהגים: " + (error?.message || "שגיאה לא ידועה"));
      setLoading(false);
    });
    return () => { alive = false; authGenerationRef.current += 1; subscription.unsubscribe(); };
  }, [router]);

  async function loadWorkspace(user, authGeneration = authGenerationRef.current) {
    const { data, error } = await withTimeout(resolveFleetWorkspace(supabase, user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
    if (authGeneration !== authGenerationRef.current) return;
    if (error) {
      if (error.code === "AUTH_REQUIRED" || error.code === "NO_FLEET") router.replace("/");
      else setMessage("לא הצלחנו לאמת את הצי: " + error.message);
      return;
    }
    const current = data.fleet;
    setFleet(current);
    await loadDrivers(current.id, authGeneration);
  }

  async function loadDrivers(fleetId, authGeneration = authGenerationRef.current) {
    const rows = [];
    for (let offset = 0; offset < 10000; offset += 500) {
      const { data, error } = await withTimeout(supabase.from("drivers")
        .select("id,full_name,phone,license_number,license_class,license_expires_at,status,created_at,user_id")
        .eq("fleet_id", fleetId)
        .order("created_at", { ascending: false }).order("id", { ascending: true })
        .range(offset, Math.min(offset + 500, 10000) - 1),
        15000, "טעינת רשימת הנהגים ארכה יותר מדי.");
      if (authGeneration !== authGenerationRef.current) return;
      if (error) throw new Error("שגיאה בטעינת הנהגים: " + error.message);
      const page = data || [];
      rows.push(...page);
      if (page.length < 500) {
        setDrivers(rows);
        return;
      }
    }
    const { data, error } = await withTimeout(supabase.from("drivers")
      .select("id").eq("fleet_id", fleetId)
      .order("created_at", { ascending: false }).order("id", { ascending: true })
      .range(10000, 10000),
      15000, "בדיקת שלמות רשימת הנהגים ארכה יותר מדי.");
    if (authGeneration !== authGenerationRef.current) return;
    if (error) throw new Error("שגיאה בבדיקת שלמות רשימת הנהגים: " + error.message);
    if ((data || []).length) throw new Error("צי הנהגים חורג ממגבלת הטעינה הבטוחה; לא הוצגה רשימה חלקית.");
    setDrivers(rows);
  }

  function startAdd() { if (!canManageDrivers) { setMessage("אין לך הרשאה לניהול נהגים."); return; } createRequestRef.current=null; setEditing(null); setForm(emptyForm); setShowForm(true); setMessage(""); }
  function startEdit(driver) {
    if (!canManageDrivers) { setMessage("אין לך הרשאה לניהול נהגים."); return; }
    createRequestRef.current=null;setEditing(driver);
    setForm({
      full_name: driver.full_name || "", phone: driver.phone || "",
      license_number: driver.license_number || "", license_class: driver.license_class || "",
      license_expires_at: driver.license_expires_at || ""
    });
    setShowForm(true); setMessage("");
  }

  async function saveDriver(e) {
    e.preventDefault();
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    const isCurrentSession = () => generation === authGenerationRef.current
      && Boolean(requestingUserId) && requestingUserId === authUserIdRef.current
      && requestingUserId === session?.user?.id;
    if (!isCurrentSession() || busy || saveInFlightRef.current) return;
    if (!canManageDrivers) { setMessage("אין לך הרשאה לניהול נהגים."); return; }
    if (!fleet) return;
    if (!form.full_name.trim()) { setMessage("יש להזין שם מלא לנהג."); return; }
    const saveLockToken={};saveInFlightRef.current=saveLockToken;setBusy(true); setMessage("");
    try {
      const payload = {
        full_name: form.full_name.trim(), phone: form.phone.trim() || null,
        license_number: form.license_number.trim() || null,
        license_class: form.license_class.trim() || null,
        license_expires_at: form.license_expires_at || null
      };
      const wasEditing = Boolean(editing);
      const requestPayload=JSON.stringify({fleet_id:fleet.id,...payload,status:"active"});
      if(!wasEditing&&(!createRequestRef.current||createRequestRef.current.payload!==requestPayload))createRequestRef.current={payload:requestPayload,id:globalThis.crypto.randomUUID()};
      const driverId=wasEditing?editing.id:createRequestRef.current.id;
      const result = await withTimeout(wasEditing
        ? supabase.from("drivers").update(payload).eq("id",driverId).eq("fleet_id",fleet.id).select("id").maybeSingle()
        : supabase.from("drivers").insert({ ...payload, id:driverId, fleet_id: fleet.id, status: "active" }).select("id").single(),
        15000,"שמירת פרטי הנהג ארכה יותר מדי. ניתן לנסות שוב; מזהה הבקשה נשמר כדי למנוע כפילות.");
      if (!isCurrentSession()) return;
      if (result.error || !result.data?.id) {
        const {data:existing,error:lookupError}=await withTimeout(supabase.from("drivers")
          .select("id,full_name,phone,license_number,license_class,license_expires_at,status")
          .eq("id",driverId).eq("fleet_id",fleet.id).maybeSingle(),10000,"אימות שמירת הנהג ארך יותר מדי.");
        const matches=existing&&existing.full_name===payload.full_name&&existing.phone===payload.phone&&
          existing.license_number===payload.license_number&&existing.license_class===payload.license_class&&
          existing.license_expires_at===payload.license_expires_at&&(!wasEditing?existing.status==="active":true);
        if(lookupError){setMessage("לא ניתן לוודא אם פרטי הנהג נשמרו. רענן את הרשימה ובדוק לפני ניסיון נוסף.");return;}
        if(!matches)throw result.error||new Error("לא התקבל אישור שמירת הנהג.");
      }
      if (!isCurrentSession()) return;
      if(!wasEditing)createRequestRef.current=null;
      setShowForm(false); setEditing(null); setForm(emptyForm);
      try{
        await loadDrivers(fleet.id, generation);
        if (isCurrentSession()) setMessage(wasEditing ? "פרטי הנהג עודכנו." : "הנהג נוסף לצי בהצלחה.");
      }catch(refreshError){
        if(isCurrentSession())setMessage("פרטי הנהג נשמרו, אך הרשימה לא התרעננה. רענן לפני ניסיון נוסף.");
      }
    } catch (error) {
      if (isCurrentSession()) setMessage("שמירת הנהג נכשלה: " + (error?.message || "שגיאה לא ידועה"));
    } finally { if(saveInFlightRef.current===saveLockToken)saveInFlightRef.current=null;if (isCurrentSession()) setBusy(false); }
  }

  async function toggleStatus(driver) {
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    const isCurrentSession = () => generation === authGenerationRef.current
      && Boolean(requestingUserId) && requestingUserId === authUserIdRef.current
      && requestingUserId === session?.user?.id;
    if (!isCurrentSession() || busy || statusInFlightRef.current) return;
    if (!canManageDrivers) { setMessage("אין לך הרשאה לניהול נהגים."); return; }
    if (!fleet || !driver?.id) return;
    const nextStatus = driver.status === "active" ? "off_duty" : "active";
    const statusLockToken={};statusInFlightRef.current=statusLockToken;setBusy(true); setMessage("");
    try {
      if (nextStatus === "off_duty") {
        const { data: reservedTrips, error: tripError } = await withTimeout(supabase.from("trips")
          .select("id").eq("fleet_id", fleet.id).eq("driver_id", driver.id).in("status", ["planned", "active"]).limit(1),10000,"בדיקת נסיעות משויכות ארכה יותר מדי.");
        if (!isCurrentSession()) return;
        if (tripError) { setMessage("לא ניתן לבדוק נסיעות מתוכננות או פעילות: " + tripError.message); return; }
        if (reservedTrips?.length) {
          setMessage("לא ניתן להשבית נהג שמשויך לנסיעה מתוכננת או פעילה. יש להשלים או לבטל את הנסיעה תחילה.");
          return;
        }

        const { data: reservedTasks, error: taskError } = await withTimeout(supabase.from("tasks")
          .select("id").eq("fleet_id", fleet.id).eq("assigned_driver_id", driver.id).in("status", ["pending", "assigned", "in_progress"]).limit(1),10000,"בדיקת משימות משויכות ארכה יותר מדי.");
        if (!isCurrentSession()) return;
        if (taskError) { setMessage("לא ניתן לבדוק משימות משובצות: " + taskError.message); return; }
        if (reservedTasks?.length) {
          setMessage("לא ניתן להשבית נהג שמשויכת אליו משימה משובצת או בתהליך. יש להשלים או לשחרר את המשימה תחילה.");
          return;
        }

        const { data: reservedPlans, error: planError } = await withTimeout(supabase.from("daily_work_plans")
          .select("id").eq("fleet_id", fleet.id).eq("driver_id", driver.id).in("status", ["planned", "active"]).limit(1),10000,"בדיקת תוכניות עבודה משויכות ארכה יותר מדי.");
        if (!isCurrentSession()) return;
        if (planError) {
          setMessage("לא ניתן לבדוק תוכניות עבודה מתוכננות או פעילות: " + planError.message);
          return;
        }
        if (reservedPlans?.length) {
          setMessage("לא ניתן להשבית נהג בזמן תוכנית עבודה מתוכננת או פעילה. יש להשלים או לבטל את התוכנית תחילה.");
          return;
        }

        const { data: openShipments, error: shipmentError } = await withTimeout(supabase.from("shipments")
          .select("id").eq("fleet_id", fleet.id).eq("assigned_driver_id", driver.id)
          .in("status", ["planned", "assigned", "in_transit", "partially_delivered", "delivery_exception"]).limit(1),10000,"בדיקת משלוחים פתוחים ארכה יותר מדי.");
        if (!isCurrentSession()) return;
        if (shipmentError) { setMessage("לא ניתן לבדוק משלוחים פתוחים: " + shipmentError.message); return; }
        if (openShipments?.length) {
          setMessage("לא ניתן להשבית נהג שמשויך למשלוח פתוח. יש להשלים, לבטל או לשייך מחדש את המשלוח תחילה.");
          return;
        }
      }
      if (!isCurrentSession()) return;
      const { error } = await withTimeout(supabase.from("drivers").update({ status: nextStatus })
        .eq("id", driver.id).eq("fleet_id", fleet.id),15000,"עדכון סטטוס הנהג ארך יותר מדי.");
      if (!isCurrentSession()) return;
      if (error) { setMessage("לא הצלחנו לעדכן את סטטוס הנהג: " + error.message); return; }
      try{
        await loadDrivers(fleet.id, generation);
        if (isCurrentSession()) setMessage(nextStatus === "active" ? "הנהג סומן כפעיל." : "הנהג סומן כלא פעיל.");
      }catch(refreshError){
        if(isCurrentSession())setMessage("סטטוס הנהג עודכן, אך הרשימה לא התרעננה. רענן את הרשימה.");
      }
    } catch (error) {
      if (isCurrentSession()) setMessage("עדכון סטטוס הנהג נכשל: " + (error?.message || "שגיאה לא ידועה"));
    } finally { if(statusInFlightRef.current===statusLockToken)statusInFlightRef.current=null;if (isCurrentSession()) setBusy(false); }
  }

  async function sendDriverInvite(e) {
    e.preventDefault();
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    const isCurrentSession = () => generation === authGenerationRef.current
      && Boolean(requestingUserId) && requestingUserId === authUserIdRef.current
      && requestingUserId === session?.user?.id;
    if (!isCurrentSession() || !canManageDrivers || !inviteTarget || !fleet || busy || inviteInFlightRef.current) return;
    const normalizedEmail = inviteEmail.trim().toLowerCase();
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(normalizedEmail)) {
      setMessage("יש להזין כתובת מייל תקינה.");
      return;
    }
    const inviteLockToken={};inviteInFlightRef.current=inviteLockToken;setBusy(true); setMessage("");
    try {
      const { data, error } = await withTimeout(supabase.functions.invoke("invite-driver", {
        body: { driver_id: inviteTarget.id, email: normalizedEmail }
      }),20000,"שליחת ההזמנה ארכה יותר מדי. בדוק את מצב הנהג לפני ניסיון נוסף.");
      if (!isCurrentSession()) return;
      if (error || data?.error) {
        setMessage("שליחת ההזמנה נכשלה: " + (data?.error || error?.message || "שגיאה לא ידועה"));
        return;
      }
      setInviteTarget(null); setInviteEmail("");
      try{await loadDrivers(fleet.id, generation);if (isCurrentSession()) setMessage("הזמנת ההתחברות נשלחה לכתובת " + normalizedEmail + ". הנהג יקבע סיסמה דרך הקישור במייל.");}
      catch(refreshError){if(isCurrentSession())setMessage("ההזמנה נשלחה, אך רשימת הנהגים לא התרעננה. רענן את הרשימה.");}
    } catch (error) {
      if (isCurrentSession()) setMessage("שליחת ההזמנה נכשלה: " + (error?.message || "שגיאה לא ידועה"));
    } finally { if(inviteInFlightRef.current===inviteLockToken)inviteInFlightRef.current=null;if (isCurrentSession()) setBusy(false); }
  }

  async function sendDriverRecovery(e) {
    e.preventDefault();
    const generation = authGenerationRef.current;
    const requestingUserId = authUserIdRef.current;
    const isCurrentSession = () => generation === authGenerationRef.current
      && Boolean(requestingUserId) && requestingUserId === authUserIdRef.current
      && requestingUserId === session?.user?.id;
    if (!isCurrentSession() || !canManageDrivers || !recoveryTarget || !fleet || busy || recoveryInFlightRef.current) return;
    const normalizedEmail = recoveryEmail.trim().toLowerCase();
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(normalizedEmail)) {
      setMessage("יש להזין כתובת מייל תקינה.");
      return;
    }
    const recoveryLockToken={};recoveryInFlightRef.current=recoveryLockToken;setBusy(true); setMessage("");
    try {
      const redirectTo = typeof window!=="undefined" ? new URL("/?reset=1",window.location.origin).toString() : undefined;
      const { error } = await withTimeout(supabase.auth.resetPasswordForEmail(normalizedEmail, { redirectTo }),20000,"שליחת קישור איפוס הסיסמה ארכה יותר מדי.");
      if (!isCurrentSession()) return;
      if (error) {
        setMessage("לא הצלחנו לשלוח קישור התחברות מחדש: " + error.message);
        return;
      }
      setRecoveryTarget(null); setRecoveryEmail("");
      setMessage("אם כתובת המייל משויכת לחשבון, נשלח אליה קישור מאובטח. יש לפתוח אותו בדפדפן שבו הנהג משתמש ולהגדיר סיסמה חדשה.");
    } catch (error) {
      if (isCurrentSession()) setMessage("שליחת הקישור נכשלה: " + (error?.message || "שגיאה לא ידועה"));
    } finally { if(recoveryInFlightRef.current===recoveryLockToken)recoveryInFlightRef.current=null;if (isCurrentSession()) setBusy(false); }
  }

  const today = getIsraelCalendarDate();
  const licenseAlerts = drivers.filter(d=>d.license_expires_at).map(driver=>{
    try { return {...driver,days:differenceInCalendarDays(driver.license_expires_at,today),invalid:false}; }
    catch { return {...driver,days:Number.NEGATIVE_INFINITY,invalid:true}; }
  }).filter(driver=>driver.invalid||driver.days<=30).sort((a,b)=>a.days-b.days);
  const expiredLicenses=licenseAlerts.filter(driver=>driver.days<0);
  const soonLicenses=licenseAlerts.filter(driver=>driver.days>=0);
  const canManageDrivers = ["owner", "fleet_manager"].includes(fleet?.role);
  async function signOut() { await supabase.auth.signOut(); router.replace("/"); }

  if (loading) return <main className="auth-wrap"><section className="auth-card">טוען את רשימת הנהגים...</section></main>;

  return <main className="fleet-home" dir="rtl">
    <header className="fleet-header">
      <div className="auth-brand"><span><Truck size={24}/></span><div><h1>TruckSafe</h1><small>ניהול צי חכם</small></div></div>
      <div className="drivers-header-actions">
        <a className="nav-link" href="/"><ArrowRight size={16}/> חזרה ללוח הבקרה</a>
        <button className="logout-btn" onClick={signOut}><LogOut size={16}/> יציאה</button>
      </div>
    </header>
    <section className="fleet-content">
      <div className="fleet-welcome"><div><small>ניהול כוח אדם</small><h2>הנהגים שלי</h2><p>{fleet?.name || "הצי שלך"} · {drivers.length} נהגים רשומים</p></div><span className="role-pill"><Users size={14}/> {canManageDrivers ? "ניהול נהגים" : "צפייה בנהגים"}</span></div>
      {message && <div className="auth-message">{message}</div>}
      <section className="fleet-panel">
        <div className="fleet-panel-head"><div>{licenseAlerts.length>0&&<section className="fleet-panel" style={{borderRight:"4px solid #d97706"}}>
        <div className="fleet-panel-head"><div><h3>התראות תוקף רישיונות נהיגה</h3><p>רישיונות שפג תוקפם או יפוגו בתוך 30 יום</p></div><span className="role-pill">{licenseAlerts.length} התראות</span></div>
        {expiredLicenses.length>0&&<div className="auth-message" style={{background:"#fff0f0",color:"#9b1c1c"}}><b>{expiredLicenses.length} רישיונות שפג תוקפם</b></div>}
        {soonLicenses.length>0&&<div className="auth-message" style={{background:"#fff7e6",color:"#8a5700"}}><b>{soonLicenses.length} רישיונות שעומדים לפוג</b></div>}
        <div className="driver-list">{licenseAlerts.map(driver=><article className="driver-row" key={driver.id+"-expiry"}><div className="driver-avatar">{(driver.full_name||"?").trim().charAt(0)}</div><div className="driver-main"><b>{driver.full_name}</b><div className="driver-details">{!driver.invalid && <span><CalendarDays size={13}/>תוקף עד {new Intl.DateTimeFormat("he-IL",{timeZone:"Asia/Jerusalem"}).format(new Date(driver.license_expires_at+"T00:00:00.000Z"))}</span>}</div></div><span className={driver.days<0?"status-late":"status-pending"}>{driver.invalid?"תאריך תוקף לא תקין":driver.days<0?"פג לפני "+Math.abs(driver.days)+" ימים":driver.days===0?"פג היום":"נותרו "+driver.days+" ימים"}</span>{canManageDrivers && <button className="secondary-btn" onClick={()=>startEdit(driver)}>עדכון פרטים</button>}</article>)}</div>
      </section>}
      <h3>רשימת נהגים</h3><p>פרטי קשר, רישיון וסטטוס העסקה</p></div>{canManageDrivers && <button className="primary-btn" onClick={startAdd}><Plus size={16}/> הוספת נהג</button>}</div>
        {recoveryTarget && canManageDrivers && <form className="driver-form" onSubmit={sendDriverRecovery}>
          <div className="driver-form-title">שליחת קישור התחברות מחדש: {recoveryTarget.full_name}</div>
          <div className="auth-message" role="note">יישלח קישור איפוס לחשבון הקיים. לא ייווצר חשבון נוסף ולא ישתנו פרטי הנהג או ההרשאות שלו.</div>
          <div className="driver-form-grid">
            <label>כתובת המייל של חשבון הנהג<input type="email" required value={recoveryEmail} onChange={e=>setRecoveryEmail(e.target.value)} placeholder="driver@example.com" autoComplete="email"/></label>
          </div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={busy}>{busy ? "שולח קישור..." : "שליחת קישור מאובטח"}</button><button type="button" className="secondary-btn" onClick={()=>{setRecoveryTarget(null);setRecoveryEmail("");}}>ביטול</button></div>
        </form>}
        {inviteTarget && canManageDrivers && <form className="driver-form" onSubmit={sendDriverInvite}>
          <div className="driver-form-title">יצירת חשבון לנהג: {inviteTarget.full_name}</div>
          <div className="auth-message" role="note">תישלח הזמנה לכתובת המייל. לאחר אישור ההזמנה, החשבון יקושר לנהג עם הרשאת נהג בלבד.</div>
          <div className="driver-form-grid">
            <label>כתובת מייל<input type="email" required value={inviteEmail} onChange={e=>setInviteEmail(e.target.value)} placeholder="driver@example.com" autoComplete="email"/></label>
          </div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={busy}>{busy ? "שולח הזמנה..." : "שליחת הזמנה"}</button><button type="button" className="secondary-btn" onClick={()=>{setInviteTarget(null);setInviteEmail("");}}>ביטול</button></div>
        </form>}
        {showForm && canManageDrivers && <form className="driver-form" onSubmit={saveDriver}>
          <div className="driver-form-title">{editing ? "עריכת פרטי נהג" : "הוספת נהג חדש"}</div>
          <div className="auth-message" role="note">חשוב: פרטי דרגת הרישיון ותאריך התוקף הם רישום בלבד. המערכת עדיין אינה מאמתת מסמכי רישיון או התאמה חוקית בין הנהג, הרכב והנגרר. יש לבדוק את המסמכים המקוריים מול גורם מוסמך לפני שיבוץ לנסיעה.</div>
          <div className="driver-form-grid">
            <label>שם מלא *<input required value={form.full_name} onChange={e=>setForm({...form,full_name:e.target.value})} placeholder="שם הנהג"/></label>
            <label>טלפון<input type="tel" value={form.phone} onChange={e=>setForm({...form,phone:e.target.value})} placeholder="050-0000000"/></label>
            <label>מספר רישיון<input value={form.license_number} onChange={e=>setForm({...form,license_number:e.target.value})} placeholder="מספר רישיון נהיגה"/></label>
            <label>דרגת רישיון<input value={form.license_class} onChange={e=>setForm({...form,license_class:e.target.value})} placeholder="לדוגמה: C / C+E"/></label>
            <label>תוקף רישיון<input type="date" value={form.license_expires_at} onChange={e=>setForm({...form,license_expires_at:e.target.value})}/></label>
          </div>
          <div className="driver-form-actions"><button className="primary-btn" disabled={busy}>{busy ? "שומר..." : "שמירת נהג"}</button><button type="button" className="secondary-btn" onClick={()=>{setShowForm(false);setEditing(null);setForm(emptyForm);}}>ביטול</button></div>
        </form>}
        {drivers.length === 0 ? <div className="fleet-empty"><Users size={30}/><p>לא נמצאו נהגים להצגה.</p><span>{canManageDrivers ? "אפשר להוסיף נהג חדש לצי." : "אם ציפית לראות נהגים נוספים, פנה למנהל הצי לבדיקת ההרשאות."}</span></div> :
          <div className="driver-list">{drivers.map(driver => <article className="driver-row" key={driver.id}>
            <div className="driver-avatar">{(driver.full_name || "?").trim().charAt(0)}</div>
            <div className="driver-main"><b>{driver.full_name}</b><div className="driver-details">
              {driver.phone && <span><Phone size={13}/>{driver.phone}</span>}
              {driver.license_number && <span><IdCard size={13}/>רישיון {driver.license_number}{driver.license_class ? " · " + driver.license_class : ""}</span>}
              {driver.license_expires_at && <span><CalendarDays size={13}/>תוקף עד {new Date(driver.license_expires_at + "T00:00:00.000Z").toLocaleDateString("he-IL", { timeZone: "Asia/Jerusalem" })}</span>}
            </div></div>
            <span className={driver.status === "active" ? "driver-status active" : "driver-status inactive"}>{driver.status === "active" ? "פעיל" : "לא פעיל"}</span>
            {canManageDrivers && <div className="driver-actions"><button title="עריכת נהג" onClick={()=>startEdit(driver)}><Pencil size={15}/></button>{!driver.user_id ? <button disabled={busy} onClick={()=>{setInviteTarget(driver);setInviteEmail("");setRecoveryTarget(null);setMessage("");}}>יצירת חשבון</button> : <button disabled={busy} onClick={()=>{setRecoveryTarget(driver);setRecoveryEmail("");setInviteTarget(null);setMessage("");}}>שליחת קישור התחברות</button>}<button disabled={busy} onClick={()=>toggleStatus(driver)}>{driver.status === "active" ? "השבתה" : "הפעלה"}</button></div>}
          </article>)}</div>}
      </section>
      <p className="fleet-foot">TruckSafe Fleet V1 · פרטי הנהגים נשמרים במסד הנתונים של הצי</p>
    </section>
  </main>;
}
