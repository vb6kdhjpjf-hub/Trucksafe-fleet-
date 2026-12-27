"use client";

import { useEffect, useRef, useState } from "react";
import { supabase, isSupabaseConfigured } from "../lib/supabase";
import { Truck, ShieldCheck, LogOut, Plus, Users, Navigation, AlertTriangle, ClipboardList, BarChart3, Wrench, Route, Scale, FileText, Fuel, Tags, Wallet, Gauge } from "lucide-react";
import TurnstileCaptcha from "../components/TurnstileCaptcha";
import { isDriverEligibleForVehicleAssignment } from "../lib/driver-eligibility.mjs";
import { isSupportedFleetRole } from "../lib/fleet-membership.mjs";
import { validateVehicleEvidenceFile } from "../lib/vehicle-evidence-files.mjs";
function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}

export default function Home() {
  const [session,setSession]=useState(null);
  const [fleet,setFleet]=useState(null);
  const [loading,setLoading]=useState(true);
  const [workspaceChecked,setWorkspaceChecked]=useState(false);
  const [workspaceError,setWorkspaceError]=useState("");
  const fleetLoadRef=useRef(0);
  const authGenerationRef=useRef(0);
  const authUserIdRef=useRef(null);
  const vehicleCreateRequestRef=useRef(null);
  const vehicleCreateInFlightRef=useRef(null);
  const liveLocationRequestRef=useRef(0);
  const liveLocationInFlightRef=useRef(false);
  const [busy,setBusy]=useState(false);
  const [mode,setMode]=useState("login");
  const [email,setEmail]=useState("");
  const [password,setPassword]=useState("");
  const [newPassword,setNewPassword]=useState("");
  const [recoveryMode,setRecoveryMode]=useState(false);
  const [name,setName]=useState("");
  const [fleetName,setFleetName]=useState("");
  const [message,setMessage]=useState("");
  const [captchaToken,setCaptchaToken]=useState("");
  const captchaRef=useRef(null);
  const [vehicles,setVehicles]=useState([]);
  const [registrationSchemaReady,setRegistrationSchemaReady]=useState(false);
  const [registrationUploadBusy,setRegistrationUploadBusy]=useState("");
  const [registrationViewBusy,setRegistrationViewBusy]=useState("");
  const [registrationReviewBusy,setRegistrationReviewBusy]=useState("");
  const [registrationReviewNotes,setRegistrationReviewNotes]=useState({});
  const [drivers,setDrivers]=useState([]);
  const [activeTrips,setActiveTrips]=useState(0);
  const [openIncidents,setOpenIncidents]=useState(0);
  const [incidentAlerts,setIncidentAlerts]=useState([]);
  const [activeTasks,setActiveTasks]=useState(0);
  const [maintenanceAlerts,setMaintenanceAlerts]=useState([]);
  const [liveLocations,setLiveLocations]=useState([]);
  const [showVehicle,setShowVehicle]=useState(false);
  const [registration,setRegistration]=useState("");
  const [vehicleType,setVehicleType]=useState("משאית");
  const [bodyType,setBodyType]=useState("rigid_truck");
  const [vehicleMake,setVehicleMake]=useState("");
  const [assignedDriverId,setAssignedDriverId]=useState("");
  const [routingVehicleType,setRoutingVehicleType]=useState("StraightTruck");
  const [heightCm,setHeightCm]=useState("");
  const [widthCm,setWidthCm]=useState("");
  const [lengthCm,setLengthCm]=useState("");
  const [grossWeightKg,setGrossWeightKg]=useState("");
  const [emptyWeightKg,setEmptyWeightKg]=useState("");
  const [axleCount,setAxleCount]=useState("");
  const [trailerCount,setTrailerCount]=useState("0");
  const [weightPerAxleKg,setWeightPerAxleKg]=useState("");
  const [editingVehicleId,setEditingVehicleId]=useState("");

  async function loadFleet(user) {
    const requestId=++fleetLoadRef.current;
    const authGeneration=authGenerationRef.current;
    setWorkspaceChecked(false);
    setWorkspaceError("");
    const isCurrent=()=>requestId===fleetLoadRef.current&&authGeneration===authGenerationRef.current;
    try{
    const membershipResult=await withTimeout(supabase.from("fleet_members").select("fleet_id,role").eq("user_id",user.id).limit(2),10000,"בדיקת החברות בצי ארכה יותר מדי.");
    if(!isCurrent())return;
    if(membershipResult.error){
      setFleet(null);
      setWorkspaceError("לא הצלחנו לאמת את החברות בצי. לא נבחר צי באופן אוטומטי ולא ניצור ארגון חדש. פרטים: "+membershipResult.error.message);
      setWorkspaceChecked(true);
      return;
    }
    const memberships=membershipResult.data||[];
    if(memberships.length>1){
      setFleet(null);
      setWorkspaceError("לחשבון משויכים כמה ציים. כדי למנוע הצגת נתונים או ביצוע פעולות בצי הלא נכון, נדרש לבחור צי במפורש לפני המשך העבודה.");
      setWorkspaceChecked(true);
      return;
    }
    let current=null;
    let role="owner";
    if(memberships.length===1){
      const membership=memberships[0];
      if(!isSupportedFleetRole(membership.role)){
        setFleet(null);
        setWorkspaceError("תפקיד החברות בצי אינו תקין. הגישה נחסמה עד שבעל הצי יתקן את ההרשאה.");
        setWorkspaceChecked(true);
        return;
      }
      role=membership.role;
      const fleetResult=await withTimeout(supabase.from("fleets").select("id,name").eq("id",membership.fleet_id).single(),10000,"טעינת פרטי הצי ארכה יותר מדי.");
      if(!isCurrent())return;
      if(fleetResult.error){
        setFleet(null);
        setWorkspaceError("הארגון קיים אך לא הצלחנו לטעון אותו. לא נבקש ליצור ארגון נוסף. פרטים: "+fleetResult.error.message);
        setWorkspaceChecked(true);
        return;
      }
      current=fleetResult.data;
    }else{
      // Recover an existing owner's workspace before ever offering to create a new one.
      const ownedResult=await withTimeout(supabase.from("fleets").select("id,name").eq("owner_user_id",user.id).limit(2),10000,"בדיקת הארגון הקיים ארכה יותר מדי.");
      if(!isCurrent())return;
      if(ownedResult.error){
        setFleet(null);
        setWorkspaceError("לא הצלחנו לבדוק את הארגון הקיים. לא ניצור ארגון חדש כדי למנוע כפילות. פרטים: "+ownedResult.error.message);
        setWorkspaceChecked(true);
        return;
      }
      const ownedFleets=ownedResult.data||[];
      if(ownedFleets.length>1){
        setFleet(null);
        setWorkspaceError("לחשבון יש כמה ציים בבעלותך. נדרשת בחירת צי מפורשת לפני המשך העבודה.");
        setWorkspaceChecked(true);
        return;
      }
      current=ownedFleets[0]||null;
    }
    if(!current){
      setFleet(null);
      setWorkspaceChecked(true);
      return;
    }
    setFleet({...current,role});
    setWorkspaceChecked(true);
    const [v,d,tr,inc,incRows,ta,latestLocations,maint]=await withTimeout(Promise.all([
      supabase.from("vehicles").select("id,registration_number,make,model,vehicle_type,body_type,status,assigned_driver_id,test_due_at,insurance_due_at,registration_due_at,next_service_at,routing_vehicle_type,height_cm,width_cm,length_cm,gross_weight_kg,empty_weight_kg,axle_count,trailer_count,weight_per_axle_kg,is_demo").eq("fleet_id",current.id).order("created_at",{ascending:false}),
      supabase.from("drivers").select("id,full_name,phone,status,license_number,license_class,license_expires_at").eq("fleet_id",current.id).order("created_at",{ascending:false}),
      supabase.from("trips").select("id",{count:"exact",head:true}).eq("fleet_id",current.id).eq("status","active"),
      supabase.from("incidents").select("id",{count:"exact",head:true}).eq("fleet_id",current.id).neq("status","resolved"),
      supabase.from("incidents").select("id,incident_type,severity,description,status,reported_at,vehicle_id").eq("fleet_id",current.id).neq("status","resolved").order("reported_at",{ascending:false}).limit(8),
      supabase.from("tasks").select("id",{count:"exact",head:true}).eq("fleet_id",current.id).in("status",["pending","assigned","in_progress"]),
      supabase.rpc("get_latest_trip_locations",{p_fleet_id:current.id}),
      supabase.from("maintenance_records").select("id,vehicle_id,maintenance_type,scheduled_at,status,description").eq("fleet_id",current.id).neq("status","completed").order("scheduled_at",{ascending:true}).limit(30)
    ]),15000,"טעינת נתוני לוח הבקרה ארכה יותר מדי.");
    if(!isCurrent())return;
    if(v.error)setMessage("שגיאה בטעינת כלי הרכב: "+v.error.message);
    else {
      const {data:verificationRows,error:verificationError}=await withTimeout(supabase
        .from("vehicles")
        .select("id,registration_verification_status,registration_document_path,registration_document_uploaded_at,registration_verified_at,registration_verification_note")
        .eq("fleet_id",current.id),10000,"טעינת מסמכי הרכב ארכה יותר מדי.");
      if(!isCurrent())return;
      const verificationById=new Map((verificationRows||[]).map(row=>[row.id,row]));
      setRegistrationSchemaReady(!verificationError);
      setVehicles((v.data||[]).map(vehicle=>({...vehicle,...(verificationById.get(vehicle.id)||{})})));
    }
    if(d.error)setMessage("שגיאה בטעינת הנהגים: "+d.error.message); else setDrivers(d.data||[]);
    if(tr.error)setMessage("שגיאה בטעינת הנסיעות: "+tr.error.message); else setActiveTrips(tr.count||0);
    if(inc.error)setMessage("שגיאה בטעינת אירועי בטיחות: "+inc.error.message); else setOpenIncidents(inc.count||0);
    if(incRows.error)setMessage("שגיאה בטעינת פירוט אירועי בטיחות: "+incRows.error.message); else setIncidentAlerts(incRows.data||[]);
    if(ta.error)setMessage("שגיאה בטעינת המשימות: "+ta.error.message); else setActiveTasks(ta.count||0);
    if(maint.error)setMessage("שגיאה בטעינת תזכורות תחזוקה: "+maint.error.message); else setMaintenanceAlerts(maint.data||[]);
    if(latestLocations.error){setMessage("שגיאה בטעינת מיקומי נסיעות: "+latestLocations.error.message);setLiveLocations([]);}
    else setLiveLocations((latestLocations.data||[]).map(loc=>({...loc,id:loc.trip_id,driver:loc.driver_name||"נהג לא ידוע",vehicle:loc.vehicle_registration||"רכב לא ידוע"})));
    }catch(error){
      if(isCurrent()){
        setFleet(null);
        setWorkspaceError("טעינת הצי נכשלה: "+(error?.message||"שגיאה לא ידועה")+". רענן את המסך לפני ניסיון נוסף.");
        setWorkspaceChecked(true);
      }
    }
  }

  async function refreshLiveLocations() {
    if(!fleet?.id||liveLocationInFlightRef.current)return;
    const requestId=++liveLocationRequestRef.current;
    const authGeneration=authGenerationRef.current;
    const currentFleetId=fleet.id;
    const isCurrent=()=>requestId===liveLocationRequestRef.current&&authGeneration===authGenerationRef.current&&fleet?.id===currentFleetId;
    liveLocationInFlightRef.current=true;
    try{
      const {data,error}=await withTimeout(supabase.rpc("get_latest_trip_locations",{p_fleet_id:currentFleetId}),12000,"רענון מיקומי הנהגים ארך יותר מדי.");
      if(!isCurrent())return;
      if(error){setMessage("שגיאה ברענון מיקומי הנהגים: "+error.message);return;}
      setLiveLocations((data||[]).map(loc=>({...loc,id:loc.trip_id,driver:loc.driver_name||"נהג לא ידוע",vehicle:loc.vehicle_registration||"רכב לא ידוע"})));
    }catch(error){
      if(isCurrent())setMessage("רענון מיקומי הנהגים נכשל: "+(error?.message||"שגיאה לא ידועה"));
    }finally{
      if(requestId===liveLocationRequestRef.current)liveLocationInFlightRef.current=false;
    }
  }

  useEffect(()=>{
    if(!session||!fleet?.id) return;
    refreshLiveLocations();
    const refreshTimer=setInterval(refreshLiveLocations,15000);
    return ()=>clearInterval(refreshTimer);
  },[session?.user?.id,fleet?.id,drivers,vehicles]);

  useEffect(()=>{
    if(!isSupabaseConfigured){setLoading(false);return;}
    let alive=true;
    const searchParams=new URLSearchParams(window.location.search);
    const hashParams=new URLSearchParams(window.location.hash.replace(/^#/,""));
    const recoveryLink=searchParams.get("reset")==="1"||searchParams.get("type")==="recovery"||hashParams.get("type")==="recovery";
    if(recoveryLink)setRecoveryMode(true);

    // Subscribe before reading the session so a PASSWORD_RECOVERY event is not missed.
    const clearPrivateState=()=>{
      authGenerationRef.current+=1;
      fleetLoadRef.current+=1;
      liveLocationRequestRef.current+=1;liveLocationInFlightRef.current=false;
      vehicleCreateRequestRef.current=null;vehicleCreateInFlightRef.current=null;
      setFleet(null);setWorkspaceChecked(false);setWorkspaceError("");
      setVehicles([]);setDrivers([]);setActiveTrips(0);setOpenIncidents(0);setIncidentAlerts([]);
      setActiveTasks(0);setMaintenanceAlerts([]);setLiveLocations([]);
      setRegistrationSchemaReady(false);setRegistrationUploadBusy("");setRegistrationViewBusy("");
      setRegistrationReviewBusy("");setRegistrationReviewNotes({});
      setShowVehicle(false);setRegistration("");setVehicleType("משאית");setBodyType("rigid_truck");
      setVehicleMake("");setAssignedDriverId("");setRoutingVehicleType("StraightTruck");
      setHeightCm("");setWidthCm("");setLengthCm("");setGrossWeightKg("");setEmptyWeightKg("");
      setAxleCount("");setTrailerCount("0");setWeightPerAxleKg("");setEditingVehicleId("");
      setPassword("");setNewPassword("");setRecoveryMode(false);setBusy(false);
    };
    const initialAuthGeneration=authGenerationRef.current;
    const {data:{subscription}}=supabase.auth.onAuthStateChange((event,next)=>{
      if(event==="PASSWORD_RECOVERY"){
        setRecoveryMode(true);
        setMessage("קישור האיפוס אומת. הזן סיסמה חדשה.");
      }
      const nextUserId=next?.user?.id||null;
      if(nextUserId&&authUserIdRef.current&&nextUserId!==authUserIdRef.current){
        clearPrivateState();authUserIdRef.current=nextUserId;setSession(next);
        if(typeof window!=="undefined")window.location.reload();
        return;
      }
      if(nextUserId)authUserIdRef.current=nextUserId;
      setSession(next);
      if(!next){
        const hadAuthenticatedUser=Boolean(authUserIdRef.current);
        authUserIdRef.current=null;
        // Supabase emits INITIAL_SESSION with null for a genuinely signed-out
        // browser. Do not advance the auth generation in that case: the
        // bootstrap getSession() check below must be allowed to finish and
        // reveal the sign-in form. Clear private state for an actual sign-out
        // or when a previously authenticated identity disappears.
        if(event==="SIGNED_OUT"||hadAuthenticatedUser){
          clearPrivateState();
          setLoading(false);
        }
      }
    });

    // Read local Auth storage first. An unauthenticated browser should reach
    // the sign-in form immediately; only an existing persisted token needs a
    // round-trip to Auth for server-side identity validation.
    supabase.auth.getSession().then(async ({data:sessionData,error:sessionError})=>{
      if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
      if(sessionError){
        setMessage("לא הצלחנו לקרוא את מצב ההתחברות. יש להתחבר מחדש עם החשבון הפעיל.");
        await supabase.auth.signOut();
        if(alive&&initialAuthGeneration===authGenerationRef.current){
          authUserIdRef.current=null;setSession(null);setFleet(null);setLoading(false);
        }
        return;
      }

      const persistedSession=sessionData?.session;
      if(!persistedSession?.access_token){
        // No cached credentials: do not call getUser() with no JWT.
        authUserIdRef.current=null;
        setSession(null);
        setFleet(null);
        setLoading(false);
        return;
      }

      const {data,error}=await supabase.auth.getUser(persistedSession.access_token);
      if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
      if(error||!data?.user?.id){
        setMessage("פג תוקף ההתחברות או שהחשבון אינו זמין. יש להתחבר מחדש עם החשבון הפעיל.");
        await supabase.auth.signOut();
        if(alive&&initialAuthGeneration===authGenerationRef.current){
          authUserIdRef.current=null;setSession(null);setFleet(null);setLoading(false);
        }
        return;
      }

      const {data:{session:currentSession},error:currentSessionError}=await supabase.auth.getSession();
      if(!alive||initialAuthGeneration!==authGenerationRef.current)return;
      if(currentSessionError||currentSession?.user?.id!==data.user.id){
        setMessage("מצב ההתחברות השתנה במהלך האימות. יש להתחבר מחדש.");
        if(alive&&initialAuthGeneration===authGenerationRef.current){
          authUserIdRef.current=null;setSession(null);setFleet(null);setLoading(false);
        }
        return;
      }
      authUserIdRef.current=data.user.id;
      setSession(currentSession);
      if(!recoveryLink)await loadFleet(data.user);
      if(alive&&initialAuthGeneration===authGenerationRef.current)setLoading(false);
    }).catch(error=>{
      if(alive&&initialAuthGeneration===authGenerationRef.current){
        setMessage("לא ניתן לאמת את ההתחברות: "+(error?.message||"שגיאה לא ידועה"));
        setLoading(false);
      }
    });
    return ()=>{alive=false;authGenerationRef.current+=1;fleetLoadRef.current+=1;liveLocationRequestRef.current+=1;liveLocationInFlightRef.current=false;subscription.unsubscribe();};
  },[]);

  function resetCaptcha(){
    setCaptchaToken("");
    try { captchaRef.current?.reset(); } catch {}
  }

  async function authenticate(e){
    e.preventDefault();
    if(!captchaToken){setMessage("יש להשלים תחילה את אימות האבטחה.");return;}
    const verifiedCaptchaToken=captchaToken;
    setBusy(true);
    setMessage("");
    try {
      const cleanEmail=email.trim().toLowerCase();
      const result=mode==="signup"
        ? await supabase.auth.signUp({email:cleanEmail,password,options:{data:{full_name:name.trim()},emailRedirectTo:window.location.origin+"/",captchaToken:verifiedCaptchaToken}})
        : await supabase.auth.signInWithPassword({email:cleanEmail,password,options:{captchaToken:verifiedCaptchaToken}});
      if(result.error){
        const msg=result.error.message||"Unknown authentication error";
        const lower=msg.toLowerCase();
        if(lower.includes("invalid login credentials")) setMessage("המייל או הסיסמה אינם נכונים. בדוק את הפרטים או השתמש באיפוס סיסמה.");
        else if(lower.includes("email not confirmed")) setMessage("כתובת המייל עדיין לא אומתה. בדוק את תיבת הדואר ואת תיקיית הספאם.");
        else if(lower.includes("too many requests")) setMessage("בוצעו יותר מדי ניסיונות. המתן מעט ונסה שוב.");
        else setMessage("ההתחברות נכשלה: "+msg);
      } else if(mode==="signup"&&!result.data.session){
        const existingUser=result.data.user;
        if(existingUser?.email_confirmed_at||existingUser?.confirmed_at){
          setMode("login");
          setMessage("החשבון הזה כבר קיים ומאומת. אין צורך להירשם שוב — עבור להתחברות והזן את הסיסמה הקיימת.");
        } else if(Array.isArray(existingUser?.identities)&&existingUser.identities.length===0){
          setMode("login");
          setMessage("כבר קיים חשבון עם כתובת המייל הזו, אך הוא עדיין לא אומת. שליחת המיילים מוגבלת כרגע; נסה שוב מאוחר יותר או השתמש בחשבון המאומת.");
        } else {
          setMessage("בקשת ההרשמה התקבלה. אם כתובת המייל עדיין לא אומתה, בדוק את תיבת הדואר ואת תיקיית הספאם.");
        }
      } else {
        setMessage(mode==="signup"?"החשבון נוצר בהצלחה.":"התחברת בהצלחה.");
        if(result.data.session){setSession(result.data.session);await loadFleet(result.data.session.user);}
      }
    } catch(error) {
      setMessage("לא הצלחנו להשלים את ההתחברות. בדוק את החיבור לאינטרנט ונסה שוב. פירוט: "+(error?.message||"שגיאה לא ידועה"));
    } finally {
      resetCaptcha();
      setBusy(false);
    }
  }

  async function sendPasswordReset(){
    if(!email.trim()){setMessage("יש להזין תחילה את כתובת המייל.");return;}
    if(!captchaToken){setMessage("יש להשלים תחילה את אימות האבטחה.");return;}
    const verifiedCaptchaToken=captchaToken;
    setBusy(true);setMessage("");
    try {
      const {error}=await supabase.auth.resetPasswordForEmail(email.trim().toLowerCase(),{redirectTo:window.location.origin+"/?reset=1",captchaToken:verifiedCaptchaToken});
      if(error)setMessage("לא הצלחנו לשלוח קישור לאיפוס סיסמה: "+error.message);
      else setMessage("אם קיימת כתובת כזו במערכת, נשלח אליה קישור לאיפוס סיסמה. בדוק גם בתיקיית הספאם.");
    } catch(error) {
      setMessage("שליחת קישור האיפוס נכשלה: "+(error?.message||"שגיאה לא ידועה"));
    } finally {resetCaptcha();setBusy(false);}
  }

  async function saveNewPassword(e){
    e.preventDefault();
    if(newPassword.length<6){setMessage("הסיסמה החדשה חייבת להכיל לפחות 6 תווים.");return;}
    setBusy(true);setMessage("");
    try {
      const {data,error}=await supabase.auth.updateUser({password:newPassword});
      if(error)setMessage("לא הצלחנו לעדכן את הסיסמה: "+error.message);
      else {
        setRecoveryMode(false);
        setNewPassword("");
        window.history.replaceState({},document.title,window.location.pathname);
        const user=data.user||(await supabase.auth.getUser()).data.user;
        if(user) await loadFleet(user);
        setMessage("הסיסמה עודכנה בהצלחה. כעת אפשר להמשיך למערכת.");
      }
    } catch(error) {
      setMessage("עדכון הסיסמה נכשל: "+(error?.message||"שגיאה לא ידועה"));
    } finally {setBusy(false);}
  }

  async function createFleet(e){
    e.preventDefault();setBusy(true);setMessage("");
    const {error}=await supabase.from("fleets").insert({name:fleetName.trim(),owner_user_id:session.user.id});
    if(error)setMessage("לא הצלחנו ליצור צי: "+error.message);
    else {await loadFleet(session.user);setMessage("הצי נוצר בהצלחה.");}
    setBusy(false);
  }

  function hasEligibleSelectedDriver(){
    return !assignedDriverId || drivers.some(driver=>driver.id===assignedDriverId && isDriverEligibleForVehicleAssignment(driver));
  }

  async function addVehicle(e){
    e.preventDefault();
    const generation=authGenerationRef.current,userId=authUserIdRef.current,fleetId=fleet?.id;
    const isCurrent=()=>generation===authGenerationRef.current&&Boolean(userId)&&userId===authUserIdRef.current&&userId===session?.user?.id&&fleetId===fleet?.id;
    if(!fleetId||!userId||!isSupportedFleetRole(fleet.role)||!["owner","fleet_manager"].includes(fleet.role)){setMessage("רק בעלים או מנהל צי יכולים להוסיף רכב.");return;}
    if(vehicleCreateInFlightRef.current)return;
    if(!hasEligibleSelectedDriver()){setMessage("הנהג שנבחר אינו פעיל או שרישיון הנהיגה שלו פג/לא הוגדר. יש לבחור נהג מתאים או להשאיר ללא שיוך.");return;}
    const optionalNumber=value=>value.trim()===""?null:Number(value);
    const routing={
      height_cm:optionalNumber(heightCm),
      width_cm:optionalNumber(widthCm),
      length_cm:optionalNumber(lengthCm),
      gross_weight_kg:optionalNumber(grossWeightKg),
      empty_weight_kg:optionalNumber(emptyWeightKg),
      axle_count:optionalNumber(axleCount),
      trailer_count:optionalNumber(trailerCount) ?? 0,
      weight_per_axle_kg:optionalNumber(weightPerAxleKg),
      routing_vehicle_type:routingVehicleType
    };
    const supplied=[heightCm,widthCm,lengthCm,grossWeightKg,emptyWeightKg,axleCount,weightPerAxleKg].some(value=>value.trim()!=="");
    if(supplied&&(
      !Number.isFinite(routing.height_cm)||routing.height_cm<100||routing.height_cm>600||
      !Number.isFinite(routing.width_cm)||routing.width_cm<100||routing.width_cm>350||
      !Number.isFinite(routing.length_cm)||routing.length_cm<200||routing.length_cm>3000||
      !Number.isFinite(routing.gross_weight_kg)||routing.gross_weight_kg<1000||routing.gross_weight_kg>100000||
      !Number.isFinite(routing.empty_weight_kg)||routing.empty_weight_kg<500||routing.empty_weight_kg>routing.gross_weight_kg||
      !Number.isInteger(routing.axle_count)||routing.axle_count<2||routing.axle_count>12||
      !Number.isInteger(routing.trailer_count)||routing.trailer_count<0||routing.trailer_count>3||
      !Number.isFinite(routing.weight_per_axle_kg)||routing.weight_per_axle_kg<500||routing.weight_per_axle_kg>30000||
      !["StraightTruck","Tractor"].includes(routing.routing_vehicle_type)
    )){
      setMessage("פרטי הניתוב חלקיים או לא תקינים. יש למלא גובה, רוחב, אורך, משקל כולל מותר, משקל ריק ומספר סרנים בטווחים המוצגים, או להשאיר את כל פרטי הניתוב ריקים.");
      return;
    }
    const payload={fleet_id:fleetId,registration_number:registration.trim(),vehicle_type:vehicleType,body_type:bodyType,make:vehicleMake.trim()||null,status:"available",assigned_driver_id:assignedDriverId||null,
      ...(supplied?routing:{height_cm:null,width_cm:null,length_cm:null,gross_weight_kg:null,empty_weight_kg:null,axle_count:null,trailer_count:0,weight_per_axle_kg:null,routing_vehicle_type:null})
    };
    if(!payload.registration_number){setMessage("יש להזין מספר רישוי לרכב.");return;}
    const storageKey="trucksafe:vehicle-create:"+fleetId+":"+userId;
    const requestPayload=JSON.stringify(payload);
    let pending=vehicleCreateRequestRef.current;
    if(!pending||pending.storageKey!==storageKey||pending.fingerprint!==requestPayload){
      let stored=null;
      try{if(typeof window!=="undefined"){const parsed=JSON.parse(window.sessionStorage.getItem(storageKey)||"null");if(parsed?.fingerprint===requestPayload&&typeof parsed.id==="string")stored=parsed;}}catch{}
      pending=stored?{...stored,storageKey}:{fingerprint:requestPayload,id:globalThis.crypto.randomUUID(),storageKey};
      vehicleCreateRequestRef.current=pending;
      if(!stored)try{if(typeof window!=="undefined")window.sessionStorage.setItem(storageKey,JSON.stringify({fingerprint:requestPayload,id:pending.id}));}catch{}
    }
    const requestId=pending.id;
    const vehicleCreateLockToken={};vehicleCreateInFlightRef.current=vehicleCreateLockToken;setBusy(true);setMessage("");
    try{
      const {error}=await withTimeout(supabase.from("vehicles").insert({...payload,id:requestId}),15000,"שמירת הרכב ארכה יותר מדי. ניתן לנסות שוב עם אותם פרטים.");
      if(!isCurrent())return;
      if(error){
        if(error.code!=="23505")throw error;
        const {data:byId,error:idError}=await withTimeout(supabase.from("vehicles").select("id,fleet_id,registration_number").eq("fleet_id",fleetId).eq("id",requestId).maybeSingle(),10000,"אימות שמירת הרכב ארך יותר מדי.");
        if(!isCurrent())return;
        if(idError)throw idError;
        let confirmed=Boolean(byId&&byId.registration_number===payload.registration_number);
        if(!confirmed){
          const {data:byRegistration,error:registrationError}=await withTimeout(
            supabase.from("vehicles").select("id,fleet_id,registration_number,vehicle_type,body_type,make,assigned_driver_id,height_cm,width_cm,length_cm,gross_weight_kg,empty_weight_kg,axle_count,trailer_count,weight_per_axle_kg,routing_vehicle_type").eq("fleet_id",fleetId).eq("registration_number",payload.registration_number).maybeSingle(),
            10000,
            "בדיקת מספר הרישוי הקיים ארכה יותר מדי."
          );
          if(!isCurrent())return;
          if(registrationError)throw registrationError;
          confirmed=Boolean(byRegistration&&byRegistration.vehicle_type===payload.vehicle_type&&byRegistration.body_type===payload.body_type&&byRegistration.make===payload.make&&byRegistration.assigned_driver_id===payload.assigned_driver_id&&
            Number(byRegistration.height_cm??0)===Number(payload.height_cm??0)&&Number(byRegistration.width_cm??0)===Number(payload.width_cm??0)&&Number(byRegistration.length_cm??0)===Number(payload.length_cm??0)&&Number(byRegistration.gross_weight_kg??0)===Number(payload.gross_weight_kg??0)&&Number(byRegistration.empty_weight_kg??0)===Number(payload.empty_weight_kg??0)&&Number(byRegistration.axle_count??0)===Number(payload.axle_count??0)&&Number(byRegistration.trailer_count??0)===Number(payload.trailer_count??0)&&Number(byRegistration.weight_per_axle_kg??0)===Number(payload.weight_per_axle_kg??0)&&byRegistration.routing_vehicle_type===payload.routing_vehicle_type);
        }
        if(!confirmed)throw new Error("מספר הרישוי כבר קיים בצי עם פרטים אחרים. בדוק את הרכב הקיים לפני ניסיון נוסף.");
      }
      if(!isCurrent())return;
      vehicleCreateRequestRef.current=null;
      try{if(typeof window!=="undefined")window.sessionStorage.removeItem(storageKey);}catch{}
      setRegistration("");setVehicleMake("");setAssignedDriverId("");setBodyType("rigid_truck");setShowVehicle(false);
      setRoutingVehicleType("StraightTruck");setHeightCm("");setWidthCm("");setLengthCm("");setGrossWeightKg("");setEmptyWeightKg("");setAxleCount("");setTrailerCount("0");setWeightPerAxleKg("");
      try{
        await loadFleet(session.user);
        if(isCurrent())setMessage("הרכב נשמר לצי. אם הרשימה לא התעדכנה, רענן את המסך לפני ניסיון נוסף.");
      }catch(refreshError){
        if(isCurrent())setMessage("הרכב נשמר, אך רשימת הצי לא התרעננה. רענן את המסך לפני ניסיון נוסף.");
      }
    }catch(error){
      if(isCurrent())setMessage("לא הצלחנו להוסיף רכב: "+(error?.message||"שגיאה")+". מפתח הבקשה נשמר כדי למנוע כפילות.");
    }finally{
      if(vehicleCreateInFlightRef.current===vehicleCreateLockToken)vehicleCreateInFlightRef.current=null;
      if(isCurrent())setBusy(false);
    }
  }

  function startEditVehicle(vehicle) {
    setShowVehicle(false);
    setEditingVehicleId(vehicle.id);
    setVehicleType(vehicle.vehicle_type || "משאית");
    setBodyType(vehicle.body_type || "rigid_truck");
    setVehicleMake(vehicle.make || "");
    setAssignedDriverId(vehicle.assigned_driver_id || "");
    setRoutingVehicleType(vehicle.routing_vehicle_type || "StraightTruck");
    setHeightCm(vehicle.height_cm == null ? "" : String(vehicle.height_cm));
    setWidthCm(vehicle.width_cm == null ? "" : String(vehicle.width_cm));
    setLengthCm(vehicle.length_cm == null ? "" : String(vehicle.length_cm));
    setGrossWeightKg(vehicle.gross_weight_kg == null ? "" : String(vehicle.gross_weight_kg));
    setEmptyWeightKg(vehicle.empty_weight_kg == null ? "" : String(vehicle.empty_weight_kg));
    setAxleCount(vehicle.axle_count == null ? "" : String(vehicle.axle_count));
    setTrailerCount(vehicle.trailer_count == null ? "0" : String(vehicle.trailer_count));
    setWeightPerAxleKg(vehicle.weight_per_axle_kg == null ? "" : String(vehicle.weight_per_axle_kg));
    setMessage("עריכת פרטי הרכב. יש להזין נתונים לפי רישיון הרכב בלבד.");
  }

  async function saveVehicleEdits(e) {
    e.preventDefault();
    if (!editingVehicleId || !fleet?.id || !["owner","fleet_manager"].includes(fleet.role)) return;
    if(!hasEligibleSelectedDriver()){setMessage("הנהג המשויך אינו פעיל או שרישיון הנהיגה שלו פג/לא הוגדר. יש לבחור נהג מתאים או להסיר את השיוך.");return;}
    setBusy(true);setMessage("");
    const optionalNumber=value=>value.trim()===""?null:Number(value);
    const routing={
      height_cm:optionalNumber(heightCm),
      width_cm:optionalNumber(widthCm),
      length_cm:optionalNumber(lengthCm),
      gross_weight_kg:optionalNumber(grossWeightKg),
      empty_weight_kg:optionalNumber(emptyWeightKg),
      axle_count:optionalNumber(axleCount),
      trailer_count:optionalNumber(trailerCount) ?? 0,
      weight_per_axle_kg:optionalNumber(weightPerAxleKg),
      routing_vehicle_type:routingVehicleType
    };
    const supplied=[heightCm,widthCm,lengthCm,grossWeightKg,emptyWeightKg,axleCount,weightPerAxleKg].some(value=>value.trim()!=="");
    if(supplied&&(
      !Number.isFinite(routing.height_cm)||routing.height_cm<100||routing.height_cm>600||
      !Number.isFinite(routing.width_cm)||routing.width_cm<100||routing.width_cm>350||
      !Number.isFinite(routing.length_cm)||routing.length_cm<200||routing.length_cm>3000||
      !Number.isFinite(routing.gross_weight_kg)||routing.gross_weight_kg<1000||routing.gross_weight_kg>100000||
      !Number.isFinite(routing.empty_weight_kg)||routing.empty_weight_kg<500||routing.empty_weight_kg>routing.gross_weight_kg||
      !Number.isInteger(routing.axle_count)||routing.axle_count<2||routing.axle_count>12||
      !Number.isInteger(routing.trailer_count)||routing.trailer_count<0||routing.trailer_count>3||
      (!Number.isFinite(routing.weight_per_axle_kg)||routing.weight_per_axle_kg<500||routing.weight_per_axle_kg>30000)||
      !["StraightTruck","Tractor"].includes(routing.routing_vehicle_type)
    )){
      setMessage("פרטי הניתוב חלקיים או לא תקינים. יש למלא את כל נתוני הרכב לפי הרישיון, או להשאיר את כולם ריקים.");
      setBusy(false);
      return;
    }
    const payload={
      vehicle_type:vehicleType,
      body_type:bodyType,
      make:vehicleMake.trim()||null,
      assigned_driver_id:assignedDriverId||null,
      ...(supplied?routing:{height_cm:null,width_cm:null,length_cm:null,gross_weight_kg:null,empty_weight_kg:null,axle_count:null,trailer_count:0,weight_per_axle_kg:null,routing_vehicle_type:null})
    };
    const {data,error}=await supabase.from("vehicles").update(payload).eq("id",editingVehicleId).eq("fleet_id",fleet.id).eq("is_demo",false).select("id").maybeSingle();
    if(error||!data){
      setMessage("לא הצלחנו לעדכן את פרטי הרכב: "+(error?.message||"הרכב לא נמצא או שאין הרשאה."));
    } else {
      const changedVerificationFields=["vehicle_type","body_type","make","height_cm","width_cm","length_cm","gross_weight_kg","empty_weight_kg","axle_count","trailer_count","weight_per_axle_kg","routing_vehicle_type"];
      const previous=vehicles.find(vehicle=>vehicle.id===editingVehicleId);
      const verificationRelevantChanged=previous&&changedVerificationFields.some(key=>String(previous[key]??"")!==String(payload[key]??""));
      setEditingVehicleId("");
      await loadFleet(session.user);
      setMessage(verificationRelevantChanged
        ?"פרטי הרכב עודכנו. שינוי בפרטי הזיהוי או המפרט מחייב בדיקה מחדש של הרישיון."
        :"פרטי הרכב עודכנו בהצלחה.");
    }
    setBusy(false);
  }

  function cancelEditVehicle() {
    setEditingVehicleId("");
    setMessage("");
  }

  async function uploadVehicleRegistration(vehicle,file) {
    if(!file)return;
    if(!fleet?.id||!["owner","fleet_manager"].includes(fleet.role)||vehicle.is_demo){
      setMessage("רק בעלים או מנהל צי יכולים להעלות רישיון לרכב פעיל שאינו רכב הדגמה.");
      return;
    }
    const fileIssue=validateVehicleEvidenceFile(file);
    if(fileIssue){
      setMessage(fileIssue==="too_large"?"גודל הקובץ המרבי הוא 8MB.":"אפשר להעלות PDF או תמונה (JPG, PNG, WEBP) בלבד.");
      return;
    }
    const safeName=file.name.normalize("NFKD").replace(/[^a-zA-Z0-9._-]/g,"_").slice(-90)||"registration";
    const path=`${fleet.id}/${vehicle.id}/${crypto.randomUUID()}-${safeName}`;
    setRegistrationUploadBusy(vehicle.id);
    setMessage("");
    try{
      const {error:uploadError}=await supabase.storage.from("vehicle-registrations").upload(path,file,{contentType:file.type,upsert:false});
      if(uploadError)throw uploadError;
      const {data,error:updateError}=await supabase.from("vehicles").update({
        registration_document_path:path,
        registration_document_uploaded_at:new Date().toISOString(),
        registration_verification_status:"pending"
      }).eq("id",vehicle.id).eq("fleet_id",fleet.id).select("id").maybeSingle();
      if(updateError||!data){
        await supabase.storage.from("vehicle-registrations").remove([path]);
        throw updateError||new Error("לא ניתן לעדכן את פרטי הרכב");
      }
      await loadFleet(session.user);
      setMessage("הרישיון הועלה באופן פרטי ונשלח לבדיקה. הרכב עדיין אינו מאושר לניווט.");
    }catch(error){
      setMessage("העלאת הרישיון לא הושלמה: "+(error?.message||"שגיאה לא ידועה"));
    }finally{
      setRegistrationUploadBusy("");
    }
  }

  async function viewVehicleRegistration(vehicle) {
    if (!fleet?.id || !["owner", "fleet_manager"].includes(fleet.role) || vehicle.is_demo ||
        !vehicle.registration_document_path ||
        !vehicle.registration_document_path.startsWith(`${fleet.id}/${vehicle.id}/`)) {
      setMessage("אין הרשאה לצפות במסמך הזה או שהנתיב אינו תקין.");
      return;
    }
    setRegistrationViewBusy(vehicle.id);
    setMessage("");
    const popup = window.open("about:blank", "_blank");
    if (!popup) {
      setMessage("הדפדפן חסם פתיחת חלון. אפשר לאפשר חלונות קופצים ולנסות שוב.");
      setRegistrationViewBusy("");
      return;
    }
    try {
      const { data, error } = await supabase.storage
        .from("vehicle-registrations")
        .createSignedUrl(vehicle.registration_document_path, 60);
      if (error || !data?.signedUrl) throw error || new Error("לא נוצר קישור צפייה מאובטח");
      popup.opener = null;
      popup.location.replace(data.signedUrl);
    } catch (error) {
      popup.close();
      setMessage("לא הצלחנו לפתוח את מסמך הרישוי: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      setRegistrationViewBusy("");
    }
  }

  async function reviewVehicleRegistration(vehicle, decision) {
    const note = (registrationReviewNotes[vehicle.id] || "").trim();
    if (note.length < 5 || note.length > 1000) {
      setMessage("יש להזין הערת בדיקה באורך 5 עד 1000 תווים.");
      return;
    }
    if (!vehicle.registration_document_path || vehicle.is_demo ||
        !["owner", "fleet_manager"].includes(fleet?.role)) {
      setMessage("אין הרשאה לבדוק את הרישיון הזה.");
      return;
    }
    setRegistrationReviewBusy(vehicle.id);
    setMessage("");
    try {
      const { data, error } = await supabase.rpc("review_vehicle_registration", {
        p_vehicle_id: vehicle.id,
        p_decision: decision,
        p_note: note
      });
      if (error) throw error;
      const result = typeof data === "string" ? JSON.parse(data) : data;
      setVehicles(current => current.map(item => item.id === vehicle.id ? {
        ...item,
        registration_verification_status: result?.status || decision,
        registration_verified_at: result?.verified_at || null,
        registration_verified_by: result?.verified_by || session?.user?.id,
        registration_verification_note: result?.note || note
      } : item));
      setRegistrationReviewNotes(current => ({ ...current, [vehicle.id]: "" }));
      setMessage(decision === "verified" ? "הרישיון אושר. הרכב עדיין כפוף לכל בדיקות הבטיחות הנוספות." : "הרישיון נדחה והסיבה נשמרה.");
    } catch (error) {
      setMessage("לא ניתן לשמור את החלטת הבדיקה: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      setRegistrationReviewBusy("");
    }
  }

  async function markVehicleAsDemo(vehicle) {
    if (!fleet?.id || !["owner", "fleet_manager"].includes(fleet.role)) {
      setMessage("אין לחשבון הרשאה לעדכן את פרטי הרכב.");
      return;
    }
    const confirmed = window.confirm("לסמן את משאית MAN כרכב הדגמה בלבד ולאפס את מספר הנגררים ל־0? הנתונים לא ישמשו לניווט אמיתי.");
    if (!confirmed) return;
    setBusy(true);
    setMessage("");
    try {
      const { data, error } = await supabase
        .from("vehicles")
        .update({ is_demo: true, trailer_count: 0, updated_at: new Date().toISOString() })
        .eq("id", vehicle.id)
        .eq("fleet_id", fleet.id)
        .select("id,is_demo,trailer_count")
        .maybeSingle();
      if (error) {
        setMessage("העדכון נחסם על ידי הרשאות המערכת: " + error.message);
      } else if (!data) {
        setMessage("לא בוצע עדכון. ייתכן שאין לך הרשאת בעלים או שהרכב אינו שייך לצי הפעיל.");
      } else {
        await loadFleet(session.user);
        setMessage("המשאית סומנה כרכב הדגמה בלבד ומספר הנגררים עודכן ל־0. נתוני המידות והמשקלים נשארו לא מאומתים.");
      }
    } catch (error) {
      setMessage("לא הצלחנו לעדכן את הרכב: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      setBusy(false);
    }
  }

  async function signOut(){await supabase.auth.signOut();setMessage("התנתקת מהמערכת.");}

  const canManageFleetVehicles = ["owner","fleet_manager"].includes(fleet?.role);

  if(!isSupabaseConfigured)return <main className="auth-wrap"><section className="auth-card"><Truck size={36}/><h1>TruckSafe Fleet</h1><p>החיבור למסד הנתונים עדיין לא הוגדר. יש לבדוק את משתני הסביבה ב-Vercel.</p></section></main>;
  if(loading)return <main className="auth-wrap"><section className="auth-card">טוען את סביבת TruckSafe...</section></main>;

  if(recoveryMode)return <main className="auth-wrap"><section className="auth-card">
    <div className="auth-brand"><span><Truck size={25}/></span><div><h1>TruckSafe</h1><small>איפוס סיסמה</small></div></div>
    <h2>בחירת סיסמה חדשה</h2><p>הזן סיסמה חדשה לחשבון שלך.</p>
    <form onSubmit={saveNewPassword} className="auth-form">
      <label>סיסמה חדשה<input type="password" minLength={6} required value={newPassword} onChange={e=>setNewPassword(e.target.value)} placeholder="לפחות 6 תווים"/></label>
      <button className="primary-btn" disabled={busy}>{busy?"מעדכן...":"שמירת סיסמה חדשה"}</button>
    </form>
    {message&&<div className="auth-message">{message}</div>}
  </section></main>;

  if(!session)return <main className="auth-wrap"><section className="auth-card">
    <div className="auth-brand"><span><Truck size={25}/></span><div><h1>TruckSafe</h1><small>ניהול צי חכם ובטוח</small></div></div>
    <h2>{mode==="login"?"כניסה למערכת":"יצירת חשבון חדש"}</h2><p>התחבר כדי לנהל את כלי הרכב, הנהגים והמשימות שלך.</p>
    <form onSubmit={authenticate} className="auth-form">
      {mode==="signup"&&<label>שם מלא<input required value={name} onChange={e=>setName(e.target.value)} placeholder="השם שלך"/></label>}
      <label>כתובת אימייל<input type="email" required value={email} onChange={e=>setEmail(e.target.value)} placeholder="name@example.com"/></label>
      <label>סיסמה<input type="password" minLength={6} required value={password} onChange={e=>setPassword(e.target.value)} placeholder="לפחות 6 תווים"/></label>
      <TurnstileCaptcha ref={captchaRef} onToken={setCaptchaToken}/>
      <button type="submit" className="primary-btn" disabled={busy}>{busy?"נא להמתין...":mode==="login"?"התחברות":"יצירת חשבון"}</button>
    </form>
    <button className="auth-switch" onClick={()=>{resetCaptcha();setMode(mode==="login"?"signup":"login");setMessage("");}} >{mode==="login"?"אין לך חשבון? יצירת חשבון":"כבר יש לך חשבון? התחברות"}</button>
    {mode==="login"&&<button type="button" className="auth-switch" disabled={busy} onClick={sendPasswordReset}>שכחתי סיסמה – שליחת קישור לאיפוס</button>}
    {message&&<div className="auth-message">{message}</div>}
    <small className="secure-note"><ShieldCheck size={14}/> החיבור מאובטח באמצעות Supabase</small>
  </section></main>;

  if(!fleet&&!workspaceChecked)return <main className="auth-wrap"><section className="auth-card">בודק את הארגון וההרשאות שלך...</section></main>;

  if(!fleet&&workspaceError)return <main className="auth-wrap"><section className="auth-card">
    <div className="auth-brand"><span><Truck size={25}/></span><div><h1>TruckSafe</h1><small>בדיקת סביבת העבודה</small></div></div>
    <h2>לא ניצור ארגון כפול</h2><p>{workspaceError}</p>
    <button className="primary-btn" disabled={busy} onClick={()=>loadFleet(session.user)}>בדיקה מחדש</button>
    <button className="auth-switch" onClick={signOut}>התנתקות</button>
  </section></main>;

  if(!fleet)return <main className="auth-wrap"><section className="auth-card">
    <div className="auth-brand"><span><Truck size={25}/></span><div><h1>TruckSafe</h1><small>הקמת סביבת העבודה</small></div></div>
    <h2>לא נמצא ארגון בחשבון</h2><p>בדקנו גם חברות בארגון וגם ארגונים שבבעלותך. רק אם זו סביבת עבודה חדשה, אפשר ליצור ארגון.</p>
    <form onSubmit={createFleet} className="auth-form"><label>שם הצי / החברה<input required value={fleetName} onChange={e=>setFleetName(e.target.value)} placeholder="לדוגמה: צי ההובלה שלי"/></label><button className="primary-btn" disabled={busy}>{busy?"יוצר צי...":"יצירת הצי והמשך"}</button></form>
    {message&&<div className="auth-message">{message}</div>}<button className="auth-switch" onClick={signOut}>התנתקות</button>
  </section></main>;

  return <main className="fleet-home" dir="rtl">
    <header className="fleet-header"><div className="auth-brand"><span><Truck size={24}/></span><div><h1>TruckSafe</h1><small>ניהול צי חכם</small></div></div><div className="drivers-header-actions">
      {fleet.role!=="driver"&&<nav className="fleet-nav-groups" aria-label="ניווט ראשי">
        <details className="fleet-nav-group"><summary>בית</summary><div className="fleet-nav-menu"><a href="/">לוח הבקרה</a></div></details>
        <details className="fleet-nav-group"><summary>עבודה</summary><div className="fleet-nav-menu">
          <a href="/daily-work">תוכניות עבודה</a><a href="/tasks">משימות ונסיעות</a><a href="/shipments">משלוחים ותעודות</a>{["owner","fleet_manager","dispatcher"].includes(fleet.role)&&<><a href="/customers">לקוחות ואתרי אספקה</a><a href="/work-orders">הזמנות עבודה</a></>}<a href="/map">מפת נהגים</a><a href="/incidents">אירועי בטיחות</a>
          {["owner","fleet_manager"].includes(fleet.role)&&<><a href="/price-lists">מחירונים וקטלוג</a><a href="/routing">ניווט משאיות</a><a href="/road-restrictions">מגבלות דרך</a></>}
        </div></details>
        <details className="fleet-nav-group"><summary>צי</summary><div className="fleet-nav-menu">
          <a href="/drivers">ניהול נהגים</a><a href="/maintenance">תחזוקת רכבים</a><a href="/special-equipment">ציוד מיוחד ומנופים</a>
          {["owner","fleet_manager"].includes(fleet.role)&&<a href="/imports">קליטת נתונים</a>}
        </div></details>
        <details className="fleet-nav-group"><summary>כסף</summary><div className="fleet-nav-menu">{["owner","fleet_manager"].includes(fleet.role)&&<><a href="/fuel"><Fuel size={16}/> דלק ותדלוקים</a><a href="/trip-costs"><Wallet size={16}/> הוצאות נסיעה וחלוקת עלויות</a><a href="/vehicle-usage"><Gauge size={16}/> קילומטרים תפעוליים לא משויכים</a></>}<span className="fleet-nav-coming">רווחיות מלאה וחשבוניות — בהכנה</span></div></details>
        <details className="fleet-nav-group"><summary>תובנות</summary><div className="fleet-nav-menu"><a href="/daily-report">דוח יומי</a><a href="/history">היסטוריית נסיעות</a><a href="/reports">דוחות נסיעות</a></div></details>
      </nav>}
      {fleet.role==="driver"&&<nav className="fleet-nav-groups" aria-label="ניווט נהג">
        <details className="fleet-nav-group"><summary>המשימה שלי</summary><div className="fleet-nav-menu"><a href="/daily-work">תוכנית העבודה שלי</a><a href="/tasks">המשימות והנסיעות שלי</a><a href="/shipments">המשלוחים שלי</a><a href="/map">המפה</a><a href="/history">היסטוריית נסיעות</a></div></details>
        <details className="fleet-nav-group"><summary>בדיקה ודיווח</summary><div className="fleet-nav-menu"><a href="/incidents">דיווחי בטיחות</a></div></details>
        <details className="fleet-nav-group"><summary>עזרה</summary><div className="fleet-nav-menu"><span className="fleet-nav-coming">מוקד עזרה — בהכנה</span></div></details>
      </nav>}
      <button className="logout-btn" onClick={signOut}><LogOut size={16}/> יציאה</button>
    </div></header>
    <section className="fleet-content"><div className="fleet-welcome"><div><small>סביבת ניהול פעילה</small><h2>{fleet.name}</h2><p>שלום {session.user.user_metadata?.full_name||session.user.email}</p></div><span className="role-pill">{fleet.role==="owner"?"בעלים":fleet.role}</span></div>
      {message&&<div className="auth-message">{message}</div>}
      <div className="fleet-stats"><article><Truck/><strong>{vehicles.length}</strong><span>כלי רכב בצי</span></article><article><Users/><strong>{drivers.length}</strong><span>נהגים רשומים</span></article><article><ClipboardList/><strong>{activeTasks}</strong><span>משימות פתוחות</span></article><article><Navigation/><strong>{activeTrips}</strong><span>נסיעות פעילות</span></article><article><AlertTriangle/><strong>{openIncidents}</strong><span>אירועי בטיחות פתוחים</span></article></div>
      {(() => { const today=new Date(); today.setHours(0,0,0,0); const due=[]; vehicles.forEach(v=>{[["test_due_at","טסט"],["insurance_due_at","ביטוח"],["registration_due_at","רישיון רכב"],["next_service_at","טיפול תקופתי"]].forEach(([key,label])=>{if(!v[key])return;const date=new Date(v[key]+"T00:00:00");const days=Math.ceil((date-today)/86400000);if(days<=30)due.push({id:v.id+key,vehicle:v.registration_number,label,date:v[key],days});});});const driverDue=drivers.filter(d=>d.license_expires_at).map(d=>{const days=Math.ceil((new Date(d.license_expires_at+"T00:00:00")-today)/86400000);return {id:d.id+"license",vehicle:d.full_name,label:"תוקף רישיון נהיגה",date:d.license_expires_at,days,type:"driver"};}).filter(x=>x.days<=30);const all=[...due.map(x=>({...x,type:"vehicle"})),...driverDue,...maintenanceAlerts.map(x=>({id:x.id,vehicle:vehicles.find(v=>v.id===x.vehicle_id)?.registration_number||"רכב לא ידוע",label:x.maintenance_type||"תחזוקה",date:x.scheduled_at,days:x.scheduled_at?Math.ceil((new Date(x.scheduled_at+"T00:00:00")-today)/86400000):null,type:"maintenance"}))].sort((a,b)=>(a.days??9999)-(b.days??9999));return <section className="fleet-panel"><div className="fleet-panel-head"><div><h3>התראות בטיחות ותחזוקה</h3><p>מסמכים שפג תוקפם או עומדים לפוג, וטיפולים שטרם הושלמו</p></div><div style={{display:"flex",gap:10,flexWrap:"wrap"}}><a className="nav-link" href="/drivers">ניהול נהגים ({driverDue.length} רישיונות)</a><a className="nav-link" href="/maintenance">ניהול תחזוקה</a></div></div>{all.length===0?<div className="fleet-empty"><ShieldCheck size={24}/><p>אין כרגע התראות פתוחות.</p></div>:<div className="vehicle-list">{all.map(x=><div className="vehicle-row" key={x.id}><AlertTriangle size={19}/><div><b>{x.vehicle} · {x.label}</b><small>{x.type==="maintenance"?"טיפול מתוכנן":"תוקף מסמך"} · {x.date||"ללא תאריך"}</small></div><span className={x.days!==null&&x.days<0?"status-late":"status-pending"}>{x.days===null?"ממתין":x.days<0?"באיחור "+Math.abs(x.days)+" ימים":x.days===0?"היום":"בעוד "+x.days+" ימים"}</span></div>)}</div>}</section>; })()}
      <section className="fleet-panel"><div className="fleet-panel-head"><div><h3>מרכז אירועי בטיחות</h3><p>אירועים פתוחים אחרונים לפי חומרה ומועד דיווח</p></div><a className="nav-link" href="/incidents">ניהול אירועים</a></div>
      {incidentAlerts.length===0?<div className="fleet-empty"><ShieldCheck size={24}/><p>אין אירועי בטיחות פתוחים כרגע.</p></div>:<div className="vehicle-list">{incidentAlerts.map(item=><div className="vehicle-row" key={item.id}><AlertTriangle size={19}/><div><b>{item.incident_type||"אירוע בטיחות"} · {vehicles.find(v=>v.id===item.vehicle_id)?.registration_number||"רכב לא ידוע"}</b><small>{item.description||"ללא תיאור"} · {item.reported_at?new Date(item.reported_at).toLocaleString("he-IL"):"תאריך לא ידוע"}</small></div><span className={["high","critical"].includes(String(item.severity||"").toLowerCase())?"status-late":"status-pending"}>{({low:"נמוכה",medium:"בינונית",high:"גבוהה",critical:"קריטית"})[String(item.severity||"").toLowerCase()]||item.severity||"לא צוינה"}</span></div>)}</div>}
      </section>
      <section className="fleet-panel"><div className="fleet-panel-head"><div><h3>מיקומי נהגים בזמן אמת</h3><p>המיקום האחרון שנשמר בכל נסיעה פעילה</p></div><span className="role-pill">{liveLocations.length} מיקומים</span></div>
      {liveLocations.length===0?<div className="fleet-empty"><Navigation size={26}/><p>עדיין אין נקודות GPS בנסיעות הפעילות.</p><span>כדי לראות נהג כאן, יש להתחיל מעקב GPS במסך משימות ונסיעות.</span></div>:<div className="vehicle-list">{liveLocations.map(loc=><div className="vehicle-row" key={loc.id}><Navigation size={20}/><div><b>{loc.driver} · {loc.vehicle}</b><small>עודכן: {new Date(loc.recorded_at).toLocaleString("he-IL")} · {loc.speed_kmh==null?"מהירות לא זמינה":Math.round(Number(loc.speed_kmh))+" קמ״ש"}</small><small style={{color:!loc.recorded_at||Date.now()-new Date(loc.recorded_at).getTime()>10*60*1000?"#b42318":Date.now()-new Date(loc.recorded_at).getTime()>2*60*1000?"#a15c00":"#16803c",fontWeight:600}}>{!loc.recorded_at?"זמן עדכון לא ידוע":Date.now()-new Date(loc.recorded_at).getTime()>10*60*1000?"המיקום לא עודכן מעל 10 דקות":Date.now()-new Date(loc.recorded_at).getTime()>2*60*1000?"המיקום מתעכב — מעל 2 דקות":"מיקום מעודכן"}</small><small>{Number(loc.latitude).toFixed(5)}, {Number(loc.longitude).toFixed(5)}</small></div><a className="nav-link" target="_blank" rel="noreferrer" href={"https://www.google.com/maps?q="+loc.latitude+","+loc.longitude}>פתיחה במפה</a></div>)}</div>}
      </section>
      <section className="fleet-panel"><div className="fleet-panel-head"><div><h3>כלי הרכב שלי</h3><p>נתונים שנשמרים במסד הנתונים של הצי</p></div>{canManageFleetVehicles&&<button className="primary-btn" onClick={()=>setShowVehicle(!showVehicle)}><Plus size={16}/> הוספת רכב</button>}</div>
      {showVehicle&&canManageFleetVehicles&&<form className="vehicle-form" onSubmit={addVehicle}>
        <label>מספר רישוי<input required value={registration} onChange={e=>setRegistration(e.target.value)} placeholder="12-345-67"/></label>
        <label>סוג רכב<select value={vehicleType} onChange={e=>setVehicleType(e.target.value)}><option>משאית</option><option>גורר</option><option>נגרר</option><option>מסחרית</option><option>רכב אחר</option></select></label>
        <label>סיווג מרכב<select value={bodyType} onChange={e=>setBodyType(e.target.value)}><option value="rigid_truck">משאית קשיחה</option><option value="tractor_unit">ראש גורר</option><option value="semi_trailer">סמי־טריילר</option><option value="full_trailer">משאית עם גרור</option><option value="articulated_crane">משאית מנוף זרוע מפרקית</option><option value="telescopic_crane">משאית מנוף טלסקופי</option><option value="loader_crane">משאית מנוף העמסה</option><option value="heavy_lift_crane">משאית מנוף כבד</option><option value="mobile_crane">עגורן נייד</option><option value="aerial_platform">משאית סל / במת הרמה</option><option value="recovery_crane">רכב חילוץ עם מנוף</option><option value="concrete_mixer">מערבל בטון</option><option value="concrete_pump">משאבת בטון</option><option value="tipper">משאית רכינה</option><option value="tanker">מכלית</option><option value="refrigerated">משאית קירור</option><option value="car_carrier">מובילית</option><option value="low_loader">מוביל חריג / low-loader</option><option value="other_special">רכב כבד מיוחד – אחר</option></select></label>
  <label>יצרן / דגם<input value={vehicleMake} onChange={e=>setVehicleMake(e.target.value)} placeholder="לדוגמה: Volvo FH"/></label>
        <label>נהג משויך<select value={assignedDriverId} onChange={e=>setAssignedDriverId(e.target.value)}><option value="">ללא נהג משויך</option>{drivers.filter(d=>isDriverEligibleForVehicleAssignment(d)).map(d=><option key={d.id} value={d.id}>{d.full_name}</option>)}</select><small>מוצגים רק נהגים פעילים עם תאריך תוקף רישיון תקין שלא פג. יש לוודא בנפרד שדרגת הרישיון מתאימה לרכב.</small></label>
        <div style={{gridColumn:"1 / -1",borderTop:"1px solid #e5eaf1",paddingTop:12,marginTop:4}}>
          <b>נתוני משאית לניווט (אופציונלי)</b>
          <p style={{fontSize:12,color:"#718096",margin:"5px 0 10px"}}>יש להזין לפי רישיון הרכב ומדידה בפועל. נתונים חלקיים לא יישמרו כפרופיל ניתוב.</p>
        </div>
        <label>מבנה רכב<select value={routingVehicleType} onChange={e=>setRoutingVehicleType(e.target.value)}><option value="StraightTruck">משאית קשיחה</option><option value="Tractor">גורר / ראש גורר</option></select></label>
        <label>גובה כולל (ס״מ)<input type="number" min="100" max="600" step="1" value={heightCm} onChange={e=>setHeightCm(e.target.value)} placeholder="לפי מדידה"/></label>
        <label>רוחב כולל (ס״מ)<input type="number" min="100" max="350" step="1" value={widthCm} onChange={e=>setWidthCm(e.target.value)} placeholder="כולל מראות אם נדרש"/></label>
        <label>אורך כולל (ס״מ)<input type="number" min="200" max="3000" step="1" value={lengthCm} onChange={e=>setLengthCm(e.target.value)} placeholder="כולל נגרר"/></label>
        <label>משקל כולל מותר (ק״ג)<input type="number" min="1000" max="100000" step="100" value={grossWeightKg} onChange={e=>setGrossWeightKg(e.target.value)} placeholder="לפי רישיון הרכב"/></label>
        <label>משקל רכב ריק (ק״ג)<input type="number" min="500" max="100000" step="100" value={emptyWeightKg} onChange={e=>setEmptyWeightKg(e.target.value)} placeholder="ללא מטען"/></label>
        <label>מספר סרנים<input type="number" min="2" max="12" step="1" value={axleCount} onChange={e=>setAxleCount(e.target.value)} placeholder="לפי רישיון הרכב"/></label>
        <label>מספר נגררים<input type="number" min="0" max="3" step="1" value={trailerCount} onChange={e=>setTrailerCount(e.target.value)}/></label>
        <label>משקל מרבי לסרן (ק״ג)<input type="number" min="500" max="30000" step="100" value={weightPerAxleKg} onChange={e=>setWeightPerAxleKg(e.target.value)} placeholder="לפי רישיון / נתון מאומת"/></label>
        <button className="primary-btn" disabled={busy}>שמירת רכב</button>
      </form>}
      {vehicles.length===0?<div className="fleet-empty">עדיין לא הוספת כלי רכב. לחץ על "הוספת רכב" כדי להתחיל.</div>:<div className="vehicle-list">{vehicles.map(v=><div className="vehicle-row" key={v.id}><Truck size={20}/><div><b>{v.registration_number}</b><small>{[v.make,v.model,v.vehicle_type].filter(Boolean).join(" · ")}{v.assigned_driver_id ? " · נהג: "+(drivers.find(d=>d.id===v.assigned_driver_id)?.full_name||"לא נמצא") : " · ללא נהג משויך"}</small>{v.is_demo&&<small style={{color:"#9a6700",fontWeight:700}}>רכב הדגמה בלבד · אין להשתמש לניווט אמיתי</small>}{!v.is_demo&&<small style={{fontWeight:700,color:v.registration_verification_status==="verified"?"#16803c":v.registration_verification_status==="pending"?"#a15c00":"#667085"}}>אימות רישיון: {v.registration_verification_status==="verified"?"מאומת":v.registration_verification_status==="pending"?"ממתין לבדיקה":v.registration_verification_status==="rejected"?"נדחה":"טרם הועלה"}</small>}</div>{!v.is_demo&&v.registration_document_path&&["owner","fleet_manager"].includes(fleet.role)&&<button type="button" className="nav-link" disabled={registrationViewBusy===v.id} onClick={()=>viewVehicleRegistration(v)}>{registrationViewBusy===v.id?"פותח מסמך...":"צפייה ברישיון (קישור מאובטח)"}</button>}{!v.is_demo&&["owner","fleet_manager"].includes(fleet.role)&&<button type="button" className="nav-link" onClick={()=>startEditVehicle(v)}>עריכת פרטי רכב</button>}
{editingVehicleId===v.id&&<form className="vehicle-form" onSubmit={saveVehicleEdits}>
  <div style={{gridColumn:"1 / -1",fontWeight:700}}>עריכת פרטי רכב · {v.registration_number}</div>
  <label>סוג רכב<select value={vehicleType} onChange={e=>setVehicleType(e.target.value)}><option>משאית</option><option>גורר</option><option>נגרר</option><option>מסחרית</option><option>רכב אחר</option></select></label>
  <label>סיווג מרכב<select value={bodyType} onChange={e=>setBodyType(e.target.value)}><option value="rigid_truck">משאית קשיחה</option><option value="tractor_unit">ראש גורר</option><option value="semi_trailer">סמי־טריילר</option><option value="full_trailer">משאית עם גרור</option><option value="articulated_crane">משאית מנוף זרוע מפרקית</option><option value="telescopic_crane">משאית מנוף טלסקופי</option><option value="loader_crane">משאית מנוף העמסה</option><option value="heavy_lift_crane">משאית מנוף כבד</option><option value="mobile_crane">עגורן נייד</option><option value="aerial_platform">משאית סל / במת הרמה</option><option value="recovery_crane">רכב חילוץ עם מנוף</option><option value="concrete_mixer">מערבל בטון</option><option value="concrete_pump">משאבת בטון</option><option value="tipper">משאית רכינה</option><option value="tanker">מכלית</option><option value="refrigerated">משאית קירור</option><option value="car_carrier">מובילית</option><option value="low_loader">מוביל חריג / low-loader</option><option value="other_special">רכב כבד מיוחד – אחר</option></select></label>
  <label>יצרן / דגם<input value={vehicleMake} onChange={e=>setVehicleMake(e.target.value)} placeholder="לדוגמה: Volvo FH"/></label>
  <label>נהג משויך<select value={assignedDriverId} onChange={e=>setAssignedDriverId(e.target.value)}><option value="">ללא נהג משויך</option>{drivers.filter(d=>isDriverEligibleForVehicleAssignment(d)).map(d=><option key={d.id} value={d.id}>{d.full_name}</option>)}</select><small>מוצגים רק נהגים פעילים עם תאריך תוקף רישיון תקין שלא פג. יש לוודא בנפרד שדרגת הרישיון מתאימה לרכב.</small></label>
  <div style={{gridColumn:"1 / -1",borderTop:"1px solid #e5eaf1",paddingTop:12,marginTop:4}}>
    <b>נתוני משאית לניווט</b>
    <p style={{fontSize:12,color:"#718096",margin:"5px 0 10px"}}>יש להזין רק נתונים שמופיעים ברישיון או שנמדדו בפועל. שינוי נתוני ניתוב יחייב בדיקה מחדש של הרישיון.</p>
  </div>
  <label>מבנה רכב<select value={routingVehicleType} onChange={e=>setRoutingVehicleType(e.target.value)}><option value="StraightTruck">משאית קשיחה</option><option value="Tractor">גורר / ראש גורר</option></select></label>
  <label>גובה כולל (ס״מ)<input type="number" min="100" max="600" step="1" value={heightCm} onChange={e=>setHeightCm(e.target.value)} placeholder="לפי מדידה"/></label>
  <label>רוחב כולל (ס״מ)<input type="number" min="100" max="350" step="1" value={widthCm} onChange={e=>setWidthCm(e.target.value)} placeholder="לפי מדידה"/></label>
  <label>אורך כולל (ס״מ)<input type="number" min="200" max="3000" step="1" value={lengthCm} onChange={e=>setLengthCm(e.target.value)} placeholder="כולל נגרר"/></label>
  <label>משקל כולל מותר (ק״ג)<input type="number" min="1000" max="100000" step="100" value={grossWeightKg} onChange={e=>setGrossWeightKg(e.target.value)} placeholder="לפי רישיון הרכב"/></label>
  <label>משקל רכב ריק (ק״ג)<input type="number" min="500" max="100000" step="100" value={emptyWeightKg} onChange={e=>setEmptyWeightKg(e.target.value)} placeholder="לפי רישיון הרכב"/></label>
  <label>מספר סרנים<input type="number" min="2" max="12" step="1" value={axleCount} onChange={e=>setAxleCount(e.target.value)} placeholder="לפי רישיון הרכב"/></label>
  <label>מספר נגררים<input type="number" min="0" max="3" step="1" value={trailerCount} onChange={e=>setTrailerCount(e.target.value)}/></label>
  <label>משקל מרבי לסרן (ק״ג)<input type="number" min="500" max="30000" step="100" value={weightPerAxleKg} onChange={e=>setWeightPerAxleKg(e.target.value)} placeholder="לפי רישיון / נתון מאומת"/></label>
  <button className="primary-btn" disabled={busy}>{busy?"שומר...":"שמירת שינויים"}</button>
  <button type="button" className="nav-link" disabled={busy} onClick={cancelEditVehicle}>ביטול</button>
</form>}{!v.is_demo&&["owner","fleet_manager"].includes(fleet.role)&&<label className="nav-link" style={{display:"inline-flex",alignItems:"center",gap:6,cursor:registrationSchemaReady?"pointer":"not-allowed",opacity:registrationSchemaReady?1:.55}}>העלאת רישיון<input type="file" accept=".pdf,.jpg,.jpeg,.png,.webp,application/pdf,image/jpeg,image/png,image/webp" disabled={!registrationSchemaReady||registrationUploadBusy===v.id} style={{display:"none"}} onChange={e=>{const file=e.target.files?.[0];if(file){const issue=validateVehicleEvidenceFile(file);if(issue){setMessage(issue==="too_large"?"גודל הקובץ המרבי הוא 8MB.":"אפשר להעלות PDF או תמונה (JPG, PNG, WEBP) בלבד.");}else uploadVehicleRegistration(v,file);}e.target.value="";}}/></label>}{v.registration_document_path&&!v.is_demo&&v.registration_verification_status==="pending"&&["owner","fleet_manager"].includes(fleet.role)&&<div className="registration-review" style={{display:"grid",gap:8,minWidth:220,maxWidth:360}}>
  <small style={{fontWeight:700}}>בדיקת מסמך לפני אישור</small>
  <textarea aria-label="הערת בדיקת רישיון" rows={2} maxLength={1000} value={registrationReviewNotes[v.id]||""} onChange={e=>setRegistrationReviewNotes(current=>({...current,[v.id]:e.target.value}))} placeholder="רשום מה נבדק ומה נמצא (לפחות 5 תווים)" />
  <div style={{display:"flex",gap:8,flexWrap:"wrap"}}>
    <button type="button" className="primary-btn" disabled={registrationReviewBusy===v.id} onClick={()=>reviewVehicleRegistration(v,"verified")}>{registrationReviewBusy===v.id?"שומר...":"אישור רישיון"}</button>
    <button type="button" className="nav-link" disabled={registrationReviewBusy===v.id} onClick={()=>reviewVehicleRegistration(v,"rejected")}>דחיית רישיון</button>
  </div>
</div>}
{v.registration_verification_note&&<small>הערת בדיקה: {v.registration_verification_note}</small>}
{!registrationSchemaReady&&<small style={{color:"#667085"}}>העלאת מסמכים תופעל לאחר התקנת עדכון האבטחה במסד הנתונים</small>}{!v.is_demo&&String(v.make||"").toLowerCase()==="man"&&["owner","fleet_manager"].includes(fleet.role)&&<button type="button" className="nav-link" disabled={busy} onClick={()=>markVehicleAsDemo(v)}>סמן כרכב הדגמה</button>}<span>{v.status==="available"?"זמין":v.status==="assigned"?"משויך":v.status==="on_trip"?"בנסיעה":v.status==="maintenance"?"בטיפול":v.status==="inactive"?"לא פעיל":v.status}</span></div>)}</div>}
      </section>
      <p className="fleet-foot">TruckSafe Fleet V1 · מחובר למסד הנתונים · נתוני הצי מוצגים מהמערכת</p>
    </section>
  </main>;
}
