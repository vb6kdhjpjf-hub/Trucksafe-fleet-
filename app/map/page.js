"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { ArrowRight, MapPin, RefreshCw, Truck, AlertTriangle } from "lucide-react";
import { getDemoRoadEvents, getVisibleDemoRoadEvents, getNearestFreshVehicleLocation } from "../../lib/road-event-demo.mjs";
import { isValidIsraelGpsPoint, pruneInactiveTripHistory } from "../../lib/map-location-safety.mjs";
function withTimeout(promise,ms,message){let timer;return Promise.race([Promise.resolve(promise),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error(message)),ms);})]).finally(()=>clearTimeout(timer));}

export default function FleetMapPage() {
  const router = useRouter();
  const mapElement = useRef(null);
  const mapInstance = useRef(null);
  const markers = useRef([]);
  const routeLines = useRef([]);
  const roadEventMarkers = useRef([]);
  const demoEventsRef = useRef(null);
  const [demoNow, setDemoNow] = useState(null);
  const demoRoadEvents = useMemo(
    () => demoNow == null ? [] : getVisibleDemoRoadEvents(demoEventsRef.current || [], demoNow),
    [demoNow]
  );
  const [session, setSession] = useState(null);
  const [fleetId, setFleetId] = useState(null);
  const [locations, setLocations] = useState([]);
  const [loading, setLoading] = useState(true);
  const [mapReady, setMapReady] = useState(false);
  const [error, setError] = useState("");
  const eventProximity = demoRoadEvents.map(event => ({ event, nearest: getNearestFreshVehicleLocation(event, locations) }));

  useEffect(() => {
    const startedAt = Date.now();
    demoEventsRef.current = getDemoRoadEvents(startedAt);
    setDemoNow(startedAt);
    const timer = setInterval(() => setDemoNow(Date.now()), 30_000);
    return () => clearInterval(timer);
  }, []);

  const loadingLocations = useRef(new Map());
  const authGenerationRef = useRef(0);
  const authUserIdRef = useRef(null);
  const locationRequestGenerationRef = useRef(0);
  const activeFleetIdRef = useRef(null);
  const historyByTrip = useRef(new Map());

  async function loadLocations(id, authGeneration = authGenerationRef.current) {
    if (!id) return;
    if (activeFleetIdRef.current !== id) {
      activeFleetIdRef.current = id;
      locationRequestGenerationRef.current += 1;
      historyByTrip.current.clear();
    }
    const requestGeneration = locationRequestGenerationRef.current;
    if (loadingLocations.current.get(id) === requestGeneration) return;
    loadingLocations.current.set(id, requestGeneration);
    try {
      const { data: trips, error: tripError } = await withTimeout(supabase.from("trips")
        .select("id,driver_id,vehicle_id,origin_address,destination_address,started_at")
        .eq("fleet_id", id).eq("status", "active"),15000,"טעינת הנסיעות הפעילות למפה ארכה יותר מדי.");
      if (tripError) throw tripError;
      const activeTripIds = new Set((trips || []).map(trip => trip.id));
      const nextHistoryByTrip = new Map(historyByTrip.current);
      pruneInactiveTripHistory(nextHistoryByTrip, activeTripIds);
      const points = await Promise.all((trips || []).map(async trip => {
        const cachedHistory = nextHistoryByTrip.get(trip.id);
        const historyQuery = cachedHistory
          ? Promise.resolve({ data: null, error: null })
          : supabase.from("trip_locations").select("latitude,longitude,recorded_at")
              .eq("trip_id", trip.id).order("recorded_at", { ascending: false }).limit(3000);
        const [latest, historyResult, driverResult, vehicleResult] = await Promise.all([
          supabase.from("trip_locations").select("id,latitude,longitude,speed_kmh,recorded_at")
            .eq("trip_id", trip.id).order("recorded_at", { ascending: false }).limit(1).maybeSingle(),
          historyQuery,
          supabase.from("drivers").select("full_name").eq("id", trip.driver_id).maybeSingle(),
          supabase.from("vehicles").select("registration_number").eq("id", trip.vehicle_id).maybeSingle()
        ]);
        const childError = latest.error || historyResult.error || driverResult.error || vehicleResult.error;
        if (childError) throw childError;
        const loc = latest.data;
        if (!loc || !isValidIsraelGpsPoint(loc)) return null;
        const history = (cachedHistory || (historyResult.data || []).reverse())
          .filter(point => isValidIsraelGpsPoint(point));
        const lastPoint = history[history.length - 1];
        if (!lastPoint || lastPoint.recorded_at !== loc.recorded_at) {
          history.push({ latitude: loc.latitude, longitude: loc.longitude, recorded_at: loc.recorded_at });
          if (history.length > 3000) history.shift();
        }
        nextHistoryByTrip.set(trip.id, history);
        return { ...trip, ...loc, history, driver: driverResult.data?.full_name || "נהג", vehicle: vehicleResult.data?.registration_number || "רכב" };
      }));
      if (authGeneration !== authGenerationRef.current || requestGeneration !== locationRequestGenerationRef.current || activeFleetIdRef.current !== id) return;
      historyByTrip.current = nextHistoryByTrip;
      setLocations(points.filter(Boolean));
      setError("");
    } catch (error) {
      if (authGeneration !== authGenerationRef.current || requestGeneration !== locationRequestGenerationRef.current || activeFleetIdRef.current !== id) return;
      setError("לא ניתן לרענן את מיקומי הנהגים: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      if (loadingLocations.current.get(id) === requestGeneration) loadingLocations.current.delete(id);
    }
  }

  useEffect(() => {
    if (!isSupabaseConfigured) { setLoading(false); return; }
    let alive = true;
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, nextSession) => {
      const nextUserId = nextSession?.user?.id || null;
      if (nextUserId && authUserIdRef.current && nextUserId !== authUserIdRef.current) {
        authGenerationRef.current += 1;
        locationRequestGenerationRef.current += 1;
        activeFleetIdRef.current = null;
        historyByTrip.current.clear();
        setSession(null);
        setFleetId(null);
        setLocations([]);
        setError("");
        authUserIdRef.current = nextUserId;
        if (typeof window !== "undefined") window.location.reload();
        return;
      }
      if (nextUserId) authUserIdRef.current = nextUserId;
      if (!nextSession) {
        authUserIdRef.current = null;
        authGenerationRef.current += 1;
        locationRequestGenerationRef.current += 1;
        activeFleetIdRef.current = null;
        historyByTrip.current.clear();
        setSession(null);
        setFleetId(null);
        setLocations([]);
        setError("");
        router.replace("/");
      }
    });
    const initialAuthGeneration = authGenerationRef.current;
    withTimeout(supabase.auth.getSession(),10000,"בדיקת ההתחברות ארכה יותר מדי.").then(async ({ data, error: sessionError }) => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (sessionError || !data.session) { router.replace("/"); return; }
      authUserIdRef.current = data.session.user.id;
      setSession(data.session);
      const { data: workspace, error: workspaceError } = await withTimeout(resolveFleetWorkspace(supabase, data.session.user.id),12000,"טעינת סביבת החברה ארכה יותר מדי.");
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (workspaceError) {
        if (workspaceError.code === "AUTH_REQUIRED" || workspaceError.code === "NO_FLEET") router.replace("/");
        else setError("לא הצלחנו לאמת את הצי: " + workspaceError.message);
        setLoading(false); return;
      }
      setFleetId(workspace.fleet.id);
      await loadLocations(workspace.fleet.id, initialAuthGeneration);
      if (alive && initialAuthGeneration === authGenerationRef.current) setLoading(false);
    }).catch(error => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      setError("לא הצלחנו לטעון את סביבת העבודה: " + (error?.message || "שגיאה לא ידועה"));
      setLoading(false);
    });
    return () => {
      alive = false;
      subscription.unsubscribe();
      authGenerationRef.current += 1;
    };
  }, [router]);

  useEffect(() => {
    if (!fleetId) return;
    const timer = setInterval(() => loadLocations(fleetId), 15000);
    return () => clearInterval(timer);
  }, [fleetId]);

  useEffect(() => {
    if (!mapElement.current || typeof window === "undefined") return;
    let cancelled = false;
    const loadMapLibrary = () => new Promise((resolve, reject) => {
      if (window.L) { resolve(window.L); return; }
      const css = document.createElement("link");
      css.rel = "stylesheet";
      css.href = "https://unpkg.com/leaflet@1.9.4/dist/leaflet.css";
      css.integrity = "sha256-p4NxAoJBhIIN+hmNHrzRCf9tD/miZyoHS5obTRR9BMY=";
      css.crossOrigin = "anonymous";
      document.head.appendChild(css);
      const script = document.createElement("script");
      script.src = "https://unpkg.com/leaflet@1.9.4/dist/leaflet.js";
      script.integrity = "sha256-20nQCchB9co0qIjJZRGuk2/Z9VM+kNiyxNV1lvTlZBo=";
      script.crossOrigin = "anonymous";
      script.onload = () => resolve(window.L);
      script.onerror = reject;
      document.body.appendChild(script);
    });
    loadMapLibrary().then(L => {
      if (cancelled || !mapElement.current || mapInstance.current) return;
      mapInstance.current = L.map(mapElement.current).setView([31.5, 34.9], 8);
      L.tileLayer("https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png", {
        attribution: '&copy; OpenStreetMap contributors', maxZoom: 19
      }).addTo(mapInstance.current);
      setMapReady(true);
    }).catch(() => setError("המפה לא נטענה. בדוק חיבור לאינטרנט ונסה שוב."));
    return () => {
      cancelled = true;
      markers.current.forEach(marker => marker.remove());
      routeLines.current.forEach(line => line.remove());
      roadEventMarkers.current.forEach(marker => marker.remove());
      roadEventMarkers.current = [];
      markers.current = [];
      routeLines.current = [];
      if (mapInstance.current) {
        mapInstance.current.remove();
        mapInstance.current = null;
      }
    };
  }, []);

  useEffect(() => {
    const map = mapInstance.current;
    const L = typeof window !== "undefined" ? window.L : null;
    if (!mapReady || !map || !L) return;
    markers.current.forEach(marker => marker.remove());
    routeLines.current.forEach(line => line.remove());
    const validLocations = locations.filter(loc => isValidIsraelGpsPoint(loc));
    markers.current = validLocations.map(loc => {
      const marker = L.marker([Number(loc.latitude), Number(loc.longitude)]).addTo(map);
      const updatedAt = new Date(loc.recorded_at);
      const validTimestamp = Number.isFinite(updatedAt.getTime());
      marker.bindPopup("<b>" + escapeHtml(loc.driver) + "</b><br/>רכב: " + escapeHtml(loc.vehicle) +
        "<br/>מהירות: " + (loc.speed_kmh == null ? "לא זמינה" : escapeHtml(Math.round(Number(loc.speed_kmh)) + " קמ״ש")) +
        "<br/>עודכן: " + (validTimestamp ? escapeHtml(updatedAt.toLocaleString("he-IL")) : "לא ידוע") + "<br/>" + (validTimestamp && Date.now() - updatedAt.getTime() > 120000 ? "אזהרה: המיקום מתעכב" : "המיקום מעודכן"));
      return marker;
    });
    const colors = ["#2563eb", "#16a34a", "#d97706", "#9333ea", "#dc2626"];
    routeLines.current = validLocations.map((loc, i) => {
      const path = (loc.history || [])
        .filter(point => isValidIsraelGpsPoint(point))
        .map(point => [Number(point.latitude), Number(point.longitude)]);
      return path.length > 1 ? L.polyline(path, { color: colors[i % colors.length], weight: 5, opacity: 0.8 }).addTo(map) : null;
    }).filter(Boolean);
    const layers = [...markers.current, ...routeLines.current];
    if (layers.length) map.fitBounds(L.featureGroup(layers).getBounds().pad(0.2));
  }, [locations, mapReady]);

  useEffect(() => {
    const map = mapInstance.current;
    const L = typeof window !== "undefined" ? window.L : null;
    if (!mapReady || !map || !L) return;
    roadEventMarkers.current.forEach(marker => marker.remove());
    roadEventMarkers.current = demoRoadEvents.map(event => {
      const color = event.severity === "high" ? "#dc2626" : event.severity === "medium" ? "#d97706" : "#2563eb";
      const marker = L.circleMarker([event.latitude, event.longitude], {
        radius: 9, color, weight: 2, fillColor: color, fillOpacity: 0.8
      }).addTo(map);
      marker.bindPopup(
        "<b>" + escapeHtml(event.event_type === "road_hazard" ? "מפגע בדרך" : "חסימת נתיב") + "</b><br/>" +
        escapeHtml(event.driver_message) + "<br/><b>" + "הדגמה בלבד · " + escapeHtml(event.source_label) + "</b>"
      );
      return marker;
    });
    return () => {
      roadEventMarkers.current.forEach(marker => marker.remove());
      roadEventMarkers.current = [];
    };
  }, [mapReady, demoRoadEvents]);

  return <main className="fleet-map-page" dir="rtl" style={{ minHeight: "100vh", padding: 24, background: "#f5f7fb", color: "#172338" }}>
    <header style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 12, flexWrap: "wrap", marginBottom: 20 }}>
      <div><h1 style={{ margin: 0 }}>מפת הנהגים</h1><p style={{ margin: "5px 0", color: "#718096" }}>מיקום הנהגים ומסלול הנסיעה שנשמר עד כה · רענון אוטומטי כל 15 שניות</p></div>
      <div style={{ display: "flex", gap: 8 }}>
        <button onClick={() => loadLocations(fleetId)} style={buttonStyle}><RefreshCw size={16}/> רענון</button>
        <button onClick={() => router.push("/")} style={buttonStyle}><ArrowRight size={16}/> חזרה ללוח הבקרה</button>
      </div>
    </header>
    {error && <p style={{ background: "#fff0f0", padding: 12, borderRadius: 10 }}>{error}</p>}
    {loading ? <p>טוען נתונים...</p> : <>
      <section style={{ background: "white", borderRadius: 16, padding: 14, marginBottom: 14, boxShadow: "0 4px 20px #17233810" }}>
        <div ref={mapElement} style={{ height: "min(65vh, 620px)", minHeight: 340, borderRadius: 12, zIndex: 0 }} />
      </section>
      <section style={{ background: "white", borderRadius: 16, padding: 16, marginBottom: 14, border: "1px solid #f1d7a7" }}>
        <h3 style={{ margin: "0 0 8px", display: "flex", alignItems: "center", gap: 8 }}><AlertTriangle size={18}/> התראות דרך — מצב הדגמה</h3>
        <p style={{ margin: "0 0 12px", color: "#8a5a12", fontSize: 13 }}>האירועים במפה הם נתונים מדומים בלבד לצורך בדיקת הממשק. הם אינם דיווחי אמת, אינם הנחיות ניווט ואינם מעידים שהדרך פנויה.</p>
        {eventProximity.map(({ event, nearest }) => <div key={event.event_id} style={{ borderTop: "1px solid #f1f1f1", padding: "9px 0", display: "flex", gap: 10, alignItems: "flex-start" }}>
          <span style={{ width: 9, height: 9, borderRadius: "50%", background: event.severity === "high" ? "#dc2626" : "#d97706", marginTop: 6, flex: "0 0 auto" }}/>
          <div><b>{event.event_type === "road_hazard" ? "מפגע בדרך" : "חסימת נתיב"} · {event.severity === "high" ? "חומרה גבוהה" : "חומרה בינונית"}</b><div style={{ fontSize: 13, color: "#64748b" }}>{event.driver_message}</div><div style={{ fontSize: 12, color: "#a16207" }}>הדגמה בלבד · {event.source_label} · פג תוקף: {new Date(event.expires_at).toLocaleTimeString("he-IL", { hour: "2-digit", minute: "2-digit" })}</div><div style={{ fontSize: 12, color: "#475569" }}>{nearest ? `מרחק מנקודת ה־GPS האחרונה של ${nearest.driver} (${nearest.vehicle}): ${nearest.distanceKm.toFixed(1)} ק״מ` : "אין כרגע מיקום GPS עדכני בקרבת האירוע"}</div></div>
        </div>)}
      </section>
      <section style={{ background: "white", borderRadius: 16, padding: 18 }}>
        <h3 style={{ marginTop: 0 }}><Truck size={18} style={{ verticalAlign: "middle" }}/> נסיעות ומסלולים עם GPS ({locations.length})</h3>
        {locations.length === 0 ? <p style={{ color: "#718096" }}>אין כרגע נקודות GPS בנסיעות הפעילות. הנהג צריך להתחיל מעקב GPS במסך משימות ונסיעות.</p> :
          locations.map(loc => <div key={loc.id} style={{ display: "flex", justifyContent: "space-between", gap: 12, padding: "12px 0", borderTop: "1px solid #edf0f5", flexWrap: "wrap" }}>
            <div><b>{loc.driver} · {loc.vehicle}</b><div style={{ color: "#718096", fontSize: 13 }}>עודכן {new Date(loc.recorded_at).toLocaleString("he-IL")} · {loc.speed_kmh == null ? "מהירות לא זמינה" : Math.round(Number(loc.speed_kmh)) + " קמ״ש"}</div><div style={{ fontSize: 13, color: Date.now() - new Date(loc.recorded_at).getTime() > 120000 ? "#b45309" : "#15803d", fontWeight: 600 }}>{Date.now() - new Date(loc.recorded_at).getTime() > 600000 ? "המיקום לא עודכן מעל 10 דקות" : Date.now() - new Date(loc.recorded_at).getTime() > 120000 ? "המיקום מתעכב — מעל 2 דקות" : "המיקום מעודכן"}</div></div>
            <a target="_blank" rel="noreferrer" href={"https://www.google.com/maps?q=" + loc.latitude + "," + loc.longitude} style={{ color: "#3867e8" }}><MapPin size={15} style={{ verticalAlign: "middle" }}/> ניווט לנקודה</a>
          </div>)}
      </section>
    </>}
  </main>;
}

const escapeHtml = value => String(value ?? "").replace(/[&<>"']/g, char => {
  const entities = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
  return entities[char];
});

const buttonStyle = { display: "inline-flex", alignItems: "center", gap: 7, border: "1px solid #e1e7f0", background: "white", padding: "10px 13px", borderRadius: 10, cursor: "pointer", color: "#172338" };
