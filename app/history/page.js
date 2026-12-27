"use client";

import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { supabase, isSupabaseConfigured } from "../../lib/supabase";
import { resolveFleetWorkspace } from "../../lib/fleet-workspace.mjs";
import { ArrowRight, History, MapPin, RefreshCw } from "lucide-react";

function withTimeout(promise, ms, message) {
  let timer;
  return Promise.race([
    Promise.resolve(promise),
    new Promise((_, reject) => { timer = setTimeout(() => reject(new Error(message)), ms); })
  ]).finally(() => clearTimeout(timer));
}

function summarizeGps(points) {
  if (!Array.isArray(points) || points.length === 0) return null;
  const valid = points.map(point => ({
    latitude: Number(point.latitude),
    longitude: Number(point.longitude),
    timestamp: Date.parse(point.recorded_at)
  })).filter(point =>
    Number.isFinite(point.latitude) && point.latitude >= -90 && point.latitude <= 90 &&
    Number.isFinite(point.longitude) && point.longitude >= -180 && point.longitude <= 180 &&
    Number.isFinite(point.timestamp)
  );
  let distanceKm = 0, gaps = 0, segments = 0, outlierSegments = 0, previous = null;
  const radians = value => value * Math.PI / 180;
  for (const point of valid) {
    if (previous) {
      const minutes = (point.timestamp - previous.timestamp) / 60000;
      if (minutes <= 0 || minutes > 15) gaps += 1;
      else {
        const dLat = radians(point.latitude - previous.latitude);
        const dLon = radians(point.longitude - previous.longitude);
        const a = Math.sin(dLat / 2) ** 2 +
          Math.cos(radians(previous.latitude)) * Math.cos(radians(point.latitude)) *
          Math.sin(dLon / 2) ** 2;
        const segmentDistanceKm = 6371 * 2 * Math.asin(Math.min(1, Math.sqrt(a)));
        const impliedSpeedKmh = segmentDistanceKm / (minutes / 60);
        if (impliedSpeedKmh > 160) outlierSegments += 1;
        else {
          distanceKm += segmentDistanceKm;
          segments += 1;
        }
      }
    }
    previous = point;
  }
  return {
    pointCount: points.length,
    validPointCount: valid.length,
    distanceKm,
    durationMinutes: valid.length > 1 ? Math.max(0, (valid[valid.length - 1].timestamp - valid[0].timestamp) / 60000) : 0,
    gaps,
    segments,
    outlierSegments,
    truncated: points.length >= 3000
  };
}

export default function TripHistoryPage() {
  const router = useRouter();
  const [loading, setLoading] = useState(true);
  const [fleetId, setFleetId] = useState(null);
  const [fleetRole, setFleetRole] = useState(null);
  const [trips, setTrips] = useState([]);
  const [historyCursor, setHistoryCursor] = useState(null);
  const [historyHasMore, setHistoryHasMore] = useState(false);
  const [loadingMoreTrips, setLoadingMoreTrips] = useState(false);
  const [expanded, setExpanded] = useState({});
  const [pointsByTrip, setPointsByTrip] = useState({});
  const [pointsLoading, setPointsLoading] = useState({});
  const [detailsExpanded, setDetailsExpanded] = useState({});
  const [detailsByTrip, setDetailsByTrip] = useState({});
  const [detailsLoading, setDetailsLoading] = useState({});
  const [detailsError, setDetailsError] = useState({});
  const [error, setError] = useState("");
  const authGenerationRef = useRef(0);
  const authUserIdRef = useRef(null);
  const historyRequestGenerationRef = useRef(0);
  const historyPageInFlightRef = useRef(null);
  const gpsRequestGenerationRef = useRef(new Map());
  const detailsInFlightRef = useRef(new Set());
  const mediaRefreshInFlightRef = useRef(new Map());

  async function loadHistory(id, authGeneration = authGenerationRef.current, { append = false } = {}) {
    if (!id || (append && historyPageInFlightRef.current)) return;
    const requestGeneration = append ? historyRequestGenerationRef.current : ++historyRequestGenerationRef.current;
    const isCurrent = () => authGeneration === authGenerationRef.current && requestGeneration === historyRequestGenerationRef.current;
    const cursor = append ? historyCursor : null;
    const pageRequestToken = append ? `${authGeneration}:${requestGeneration}:${cursor?.id || "start"}` : null;
    if (append) {
      historyPageInFlightRef.current = pageRequestToken;
      setLoadingMoreTrips(true);
    } else {
      setLoadingMoreTrips(false);
    }
    try {
      let query = supabase.from("trips")
        .select("id,status,origin_address,destination_address,started_at,ended_at,driver_id,vehicle_id,task_id,daily_work_plan_id,start_lat,start_lng,end_lat,end_lng")
        .eq("fleet_id", id)
        .not("started_at", "is", null);
      if (cursor) {
        query = query.or(`started_at.lt.${cursor.started_at},and(started_at.eq.${cursor.started_at},id.lt.${cursor.id})`);
      }
      const { data, error: tripError } = await withTimeout(
        query.order("started_at", { ascending: false }).order("id", { ascending: false }).limit(101),
        15000,
        "טעינת היסטוריית הנסיעות ארכה יותר מדי."
      );
      if (!isCurrent()) return;
      if (tripError) { setError("לא ניתן לטעון היסטוריית נסיעות: " + tripError.message); return; }
      const rawRows = data || [];
      const hasMore = rawRows.length > 100;
      const tripRows = rawRows.slice(0, 100);
      const driverIds = [...new Set(tripRows.map(trip => trip.driver_id).filter(Boolean))];
      const vehicleIds = [...new Set(tripRows.map(trip => trip.vehicle_id).filter(Boolean))];
      const [driversResult, vehiclesResult] = await withTimeout(Promise.all([
        driverIds.length ? supabase.from("drivers").select("id,full_name").eq("fleet_id", id).in("id", driverIds) : Promise.resolve({ data: [], error: null }),
        vehicleIds.length ? supabase.from("vehicles").select("id,registration_number").eq("fleet_id", id).in("id", vehicleIds) : Promise.resolve({ data: [], error: null })
      ]), 15000, "טעינת שמות הנהגים והרכבים ארכה יותר מדי.");
      if (driversResult.error || vehiclesResult.error) throw driversResult.error || vehiclesResult.error;
      const driversById = new Map((driversResult.data || []).map(driver => [driver.id, driver]));
      const vehiclesById = new Map((vehiclesResult.data || []).map(vehicle => [vehicle.id, vehicle]));
      const rows = tripRows.map(trip => ({
        ...trip,
        driverName: driversById.get(trip.driver_id)?.full_name || "לא צוין",
        vehicleName: vehiclesById.get(trip.vehicle_id)?.registration_number || "לא צוין"
      }));
      if (!isCurrent()) return;
      setTrips(old => append ? [...old, ...rows] : rows);
      if (tripRows.length) {
        const last = tripRows[tripRows.length - 1];
        setHistoryCursor({ started_at: last.started_at, id: last.id });
      }
      setHistoryHasMore(hasMore);
      setError("");
    } catch (error) {
      if (isCurrent()) setError("שגיאה בטעינת היסטוריית הנסיעות: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      if (append && historyPageInFlightRef.current === pageRequestToken) {
        historyPageInFlightRef.current = null;
        if (isCurrent()) setLoadingMoreTrips(false);
      }
    }
  }

  useEffect(() => {
    if (!isSupabaseConfigured) { setError("החיבור למסד הנתונים אינו מוגדר."); setLoading(false); return; }
    let alive = true;
    const clearPrivateState = () => {
      authGenerationRef.current += 1;
      historyRequestGenerationRef.current += 1;
      historyPageInFlightRef.current = false;
      setHistoryCursor(null); setHistoryHasMore(false); setLoadingMoreTrips(false);
      gpsRequestGenerationRef.current.clear();
      detailsInFlightRef.current.clear();
      mediaRefreshInFlightRef.current.clear();
      setFleetId(null); setFleetRole(null); setTrips([]); setExpanded({}); setPointsByTrip({}); setPointsLoading({}); setDetailsExpanded({}); setDetailsByTrip({}); setDetailsLoading({}); setDetailsError({}); setError("");
    };
    const initialAuthGeneration = authGenerationRef.current;
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, nextSession) => {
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
    withTimeout(supabase.auth.getSession(), 10000, "בדיקת ההתחברות ארכה יותר מדי.").then(async ({ data, error: sessionError }) => {
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (sessionError || !data.session) { router.replace("/"); return; }
      authUserIdRef.current = data.session.user.id;
      const { data: workspace, error: workspaceError } = await withTimeout(resolveFleetWorkspace(supabase, data.session.user.id), 12000, "טעינת סביבת החברה ארכה יותר מדי.");
      if (!alive || initialAuthGeneration !== authGenerationRef.current) return;
      if (workspaceError) {
        if (workspaceError.code === "AUTH_REQUIRED" || workspaceError.code === "NO_FLEET") router.replace("/");
        else setError("לא הצלחנו לאמת את הצי: " + workspaceError.message);
        setLoading(false); return;
      }
      setFleetId(workspace.fleet.id);
      setFleetRole(workspace.fleet.role);
      await loadHistory(workspace.fleet.id, initialAuthGeneration);
      if (alive && initialAuthGeneration === authGenerationRef.current) setLoading(false);
    }).catch(error => {
      if (alive && initialAuthGeneration === authGenerationRef.current) { setError("שגיאה בטעינת ההיסטוריה: " + error.message); setLoading(false); }
    });
    return () => { alive = false; authGenerationRef.current += 1; historyRequestGenerationRef.current += 1; historyPageInFlightRef.current = false; gpsRequestGenerationRef.current.clear(); detailsInFlightRef.current.clear(); mediaRefreshInFlightRef.current.clear(); subscription.unsubscribe(); };
  }, [router]);

  async function loadTripDetails(trip) {
    if (Object.prototype.hasOwnProperty.call(detailsByTrip, trip.id) || detailsInFlightRef.current.has(trip.id)) return;
    detailsInFlightRef.current.add(trip.id);
    const authGeneration = authGenerationRef.current;
    const userId = authUserIdRef.current;
    const isCurrent = () => authGeneration === authGenerationRef.current && userId === authUserIdRef.current;
    setDetailsLoading(old => ({ ...old, [trip.id]: true }));
    setDetailsError(old => ({ ...old, [trip.id]: "" }));
    const read = async query => {
      const rows = [];
      for (let offset = 0; offset < 10000; offset += 500) {
        const { data, error } = await withTimeout(
          query.order("id").range(offset, Math.min(offset + 500, 10000) - 1),
          12000,
          "טעינת פרטי הנסיעה ארכה יותר מדי. בדוק את החיבור ונסה שוב."
        );
        if (error) throw error;
        const page = data || [];
        rows.push(...page);
        if (page.length < 500) return rows;
      }
      const { data, error } = await withTimeout(query.range(10000, 10000), 12000, "בדיקת שלמות תיק הנסיעה ארכה יותר מדי.");
      if (error) throw error;
      if ((data || []).length) throw new Error("תיק הנסיעה חורג ממגבלת הטעינה הבטוחה; לא הוצגו פרטים חלקיים.");
      return rows;
    };
    try {
      const [taskRows, planRows, costRows, allocationRows, inspectionRows, incidentRows] = await Promise.all([
        trip.task_id
          ? read(supabase.from("tasks").select("id,reference_code,title,description,pickup_address,delivery_address,scheduled_at,status").eq("fleet_id", fleetId).eq("id", trip.task_id).limit(1))
          : Promise.resolve([]),
        trip.daily_work_plan_id
          ? read(supabase.from("daily_work_plans").select("id,work_date,status,tare_weight_kg,registered_gross_limit_kg,registered_axle_limit_kg,current_gross_weight_kg,current_heaviest_axle_kg,measurement_at,measurement_source,measurement_reference").eq("fleet_id", fleetId).eq("id", trip.daily_work_plan_id).limit(1))
          : Promise.resolve([]),
        ["owner","fleet_manager"].includes(fleetRole)
          ? read(supabase.from("trip_cost_entries").select("id,category,amount,currency,description,allocation_status,created_at,direct_shipment_id").eq("fleet_id", fleetId).eq("trip_id", trip.id).order("created_at"))
          : Promise.resolve([]),
        ["owner","fleet_manager"].includes(fleetRole)
          ? read(supabase.from("trip_cost_allocations").select("id,cost_entry_id,customer_id,shipment_id,amount,allocated_distance_km,allocation_method,details,created_at").eq("fleet_id", fleetId).eq("trip_id", trip.id).order("created_at"))
          : Promise.resolve([]),
        read(supabase.from("inspections").select("id,inspection_type,checklist,defects,passed,inspected_at").eq("fleet_id", fleetId).eq("trip_id", trip.id).order("inspected_at")),
        read(supabase.from("incidents").select("id,severity,incident_type,description,location_text,status,reported_at,resolved_at,resolution_notes").eq("fleet_id", fleetId).eq("trip_id", trip.id).order("reported_at"))
      ]);
      if (!isCurrent()) return;
      const plan = planRows[0] || null;
      let stops = [], assignments = [], shipments = [], shipmentStops = [], shipmentLines = [], stopLines = [], proofs = [], notes = [], customers = [], dailyLoadEvents = [];
      if (plan) {
        stops = await read(supabase.from("daily_work_stops")
          .select("id,sequence_no,operation_kind,address,planned_quantity_kg,status,actual_quantity_kg,completed_at,skipped_reason,skipped_at")
          .eq("fleet_id", fleetId).eq("plan_id", plan.id).order("sequence_no"));
        if (!isCurrent()) return;
        if (stops.length) {
          assignments = await read(supabase.from("daily_work_stop_shipment_stops")
            .select("daily_work_stop_id,shipment_id,shipment_stop_id")
            .eq("fleet_id", fleetId).in("daily_work_stop_id", stops.map(row => row.id)));
        }
        if (!isCurrent()) return;
        const shipmentIds = [...new Set(assignments.map(row => row.shipment_id))];
        const stopIds = [...new Set(assignments.map(row => row.shipment_stop_id))];
        if (shipmentIds.length) {
          [shipments, shipmentStops, shipmentLines, proofs, notes] = await Promise.all([
            read(supabase.from("shipments").select("id,customer_name,customer_reference,delivery_reference,status,scheduled_at,notes,customer_id").eq("fleet_id", fleetId).in("id", shipmentIds)),
            stopIds.length
              ? read(supabase.from("shipment_stops").select("id,shipment_id,sequence_no,stop_type,address,scheduled_at,status,completed_at,exception_reason").eq("fleet_id", fleetId).in("id", stopIds))
              : Promise.resolve([]),
            read(supabase.from("shipment_lines").select("id,shipment_id,line_no,item_code,description,unit,planned_quantity,unit_weight_kg").eq("fleet_id", fleetId).in("shipment_id", shipmentIds)),
            read(supabase.from("delivery_proofs").select("id,shipment_id,stop_id,proof_status,recipient_name,signature_object_path,photo_object_paths,recipient_note,exception_reason,pallets_delivered,pallets_received,pallets_damaged,created_at,gps_latitude,gps_longitude,gps_fix_at,gps_accuracy_m,gps_received_at,gps_evidence_status,gps_evidence_reason").eq("fleet_id", fleetId).in("shipment_id", shipmentIds).in("stop_id", stopIds)),
            read(supabase.from("delivery_notes").select("id,shipment_id,stop_id,proof_id,note_number,document_snapshot,issued_at").eq("fleet_id", fleetId).in("shipment_id", shipmentIds).in("stop_id", stopIds))
          ]);
          if (!isCurrent()) return;
          if (stopIds.length) stopLines = await read(supabase.from("shipment_stop_lines").select("id,shipment_id,stop_id,shipment_line_id,planned_quantity,delivered_quantity,accepted_quantity,damaged_quantity,rejected_quantity,returned_quantity,planned_weight_kg").eq("fleet_id", fleetId).in("shipment_id", shipmentIds).in("stop_id", stopIds));
        }
      }
      if (!isCurrent()) return;
      const referencedShipmentIds = [...new Set([
        ...allocationRows.map(row => row.shipment_id),
        ...costRows.map(row => row.direct_shipment_id)
      ].filter(Boolean))];
      const missingReferencedShipmentIds = referencedShipmentIds.filter(id => !shipments.some(row => row.id === id));
      if (missingReferencedShipmentIds.length) {
        const extraShipments = await read(supabase.from("shipments").select("id,customer_name,customer_reference,delivery_reference,status,scheduled_at,notes,customer_id").eq("fleet_id", fleetId).in("id", missingReferencedShipmentIds));
        shipments = [...shipments, ...extraShipments];
      }
      if (!isCurrent()) return;
      const customerIds = [...new Set([...shipments.map(row => row.customer_id), ...allocationRows.map(row => row.customer_id)].filter(Boolean))];
      if (customerIds.length) customers = await read(supabase.from("customers").select("id,display_name,legal_name,customer_code").eq("fleet_id", fleetId).in("id", customerIds));
      if (!isCurrent()) return;
      const [costAuditEvents, shipmentStopEvents, runShipmentEvents, runStatusEvents, noteAdjustments, dailyLoadEventsResult] = await withTimeout(Promise.all([
        costRows.length && ["owner","fleet_manager"].includes(fleetRole)
          ? read(supabase.from("trip_cost_audit_events").select("id,cost_entry_id,event_type,details,created_at").eq("fleet_id", fleetId).in("cost_entry_id", costRows.map(row => row.id)).order("created_at"))
          : Promise.resolve([]),
        shipmentStops.length
          ? read(supabase.from("shipment_stop_events").select("id,shipment_id,stop_id,event_type,payload,created_at").eq("fleet_id", fleetId).in("stop_id", shipmentStops.map(row => row.id)).order("created_at"))
          : Promise.resolve([]),
        stops.length
          ? read(supabase.from("daily_work_stop_shipment_events").select("id,daily_work_stop_id,shipment_id,shipment_stop_id,event_type,reason,details,created_at").eq("fleet_id", fleetId).in("daily_work_stop_id", stops.map(row => row.id)).order("created_at"))
          : Promise.resolve([]),
        plan
          ? read(supabase.from("daily_work_stop_status_events").select("id,stop_id,event_type,reason,actor_id,created_at").eq("fleet_id", fleetId).eq("plan_id", plan.id).order("created_at"))
          : Promise.resolve([]),
        notes.length
          ? read(supabase.from("delivery_note_adjustments").select("id,delivery_note_id,adjustment_type,reason,payload,created_at").eq("fleet_id", fleetId).in("delivery_note_id", notes.map(row => row.id)).order("created_at"))
          : Promise.resolve([]),
        plan
          ? read(supabase.from("daily_load_events").select("id,stop_id,operation_kind,quantity_kg,previous_gross_weight_kg,resulting_gross_weight_kg,resulting_heaviest_axle_kg,measured_at,measurement_source,measurement_reference,revision,performed_by").eq("fleet_id", fleetId).eq("plan_id", plan.id).order("revision").order("measured_at").order("id"))
          : Promise.resolve([])
      ]), 60000, "טעינת יומן השקילות והביקורת ארכה יותר מדי.");
      dailyLoadEvents = dailyLoadEventsResult;
      if (!isCurrent()) return;
      const proofsWithMedia = await withTimeout(Promise.all(proofs.map(async proof => {
        const storage = supabase.storage.from("delivery-proof-private");
        const signaturePromise = proof.signature_object_path
          ? storage.createSignedUrl(proof.signature_object_path, 300)
          : Promise.resolve({ data: null, error: null });
        const photoPaths = Array.isArray(proof.photo_object_paths) ? proof.photo_object_paths : [];
        const photoPromises = photoPaths.map(path => storage.createSignedUrl(path, 300));
        const [signature, ...photos] = await Promise.all([signaturePromise, ...photoPromises]);
        return {
          ...proof,
          signatureUrl: signature.error ? null : signature.data?.signedUrl || null,
          photoUrls: photos.filter(result => !result.error && result.data?.signedUrl).map(result => result.data.signedUrl),
          mediaUnavailable: Boolean(signature.error || photos.some(result => result.error))
        };
      })), 15000, "פתיחת קובצי הוכחות המסירה ארכה יותר מדי.");
      if (!isCurrent()) return;
      setDetailsByTrip(old => ({
        ...old,
        [trip.id]: { task: taskRows[0] || null, plan, stops, assignments, shipments, shipmentStops, shipmentLines, stopLines, proofs: proofsWithMedia, mediaUrlsCreatedAt: Date.now(), notes, customers, costs: costRows, costAllocations: allocationRows, costAuditEvents, shipmentStopEvents, runShipmentEvents, runStatusEvents, noteAdjustments, dailyLoadEvents, inspections: inspectionRows, incidents: incidentRows }
      }));
    } catch (error) {
      if (isCurrent()) setDetailsError(old => ({ ...old, [trip.id]: error?.message || "לא ניתן לטעון את תיק הנסיעה." }));
    } finally {
      detailsInFlightRef.current.delete(trip.id);
      if (isCurrent()) setDetailsLoading(old => ({ ...old, [trip.id]: false }));
    }
  }

  async function refreshTripProofMedia(trip, cachedDetails) {
    if (!cachedDetails || !Array.isArray(cachedDetails.proofs) || !cachedDetails.proofs.length) return;
    if (mediaRefreshInFlightRef.current.has(trip.id)) return;
    const requestToken = {};
    mediaRefreshInFlightRef.current.set(trip.id, requestToken);
    const authGeneration = authGenerationRef.current;
    const userId = authUserIdRef.current;
    const currentFleetId = fleetId;
    const isCurrent = () => authGeneration === authGenerationRef.current
      && userId === authUserIdRef.current
      && currentFleetId === fleetId;
    try {
      const refreshedProofs = await withTimeout(Promise.all(cachedDetails.proofs.map(async proof => {
        const storage = supabase.storage.from("delivery-proof-private");
        const signaturePromise = proof.signature_object_path
          ? storage.createSignedUrl(proof.signature_object_path, 300)
          : Promise.resolve({ data: null, error: null });
        const photoPaths = Array.isArray(proof.photo_object_paths) ? proof.photo_object_paths : [];
        const photoPromises = photoPaths.map(path => storage.createSignedUrl(path, 300));
        const [signature, ...photos] = await Promise.all([signaturePromise, ...photoPromises]);
        return {
          ...proof,
          signatureUrl: signature.error ? null : signature.data?.signedUrl || null,
          photoUrls: photos.filter(result => !result.error && result.data?.signedUrl).map(result => result.data.signedUrl),
          mediaUnavailable: Boolean(signature.error || photos.some(result => result.error))
        };
      })), 15000, "חידוש קישורי קובצי הוכחות המסירה ארך יותר מדי.");
      if (!isCurrent()) return;
      setDetailsByTrip(old => {
        const current = old[trip.id];
        if (!current) return old;
        return { ...old, [trip.id]: { ...current, proofs: refreshedProofs, mediaUrlsCreatedAt: Date.now() } };
      });
    } catch {
      if (isCurrent()) setDetailsByTrip(old => {
        const current = old[trip.id];
        if (!current) return old;
        return { ...old, [trip.id]: { ...current, proofs: current.proofs.map(proof => ({ ...proof, mediaUnavailable: true })), mediaUrlsCreatedAt: 0 } };
      });
    } finally {
      if (mediaRefreshInFlightRef.current.get(trip.id) === requestToken) mediaRefreshInFlightRef.current.delete(trip.id);
    }
  }

  function toggleDetails(trip) {
    const opening = !detailsExpanded[trip.id];
    setDetailsExpanded(opening ? { [trip.id]: true } : {});
    if (opening) {
      const cached = detailsByTrip[trip.id];
      if (!cached) loadTripDetails(trip);
      else if (Array.isArray(cached.proofs) && cached.proofs.length && Date.now() - Number(cached.mediaUrlsCreatedAt || 0) >= 240000) refreshTripProofMedia(trip, cached);
    }
  }

  async function toggleTrip(trip) {
    const authGeneration = authGenerationRef.current;
    const opening = !expanded[trip.id];
    setExpanded(old => ({ ...old, [trip.id]: opening }));
    const requestGeneration = (gpsRequestGenerationRef.current.get(trip.id) || 0) + 1;
    gpsRequestGenerationRef.current.set(trip.id, requestGeneration);
    if (!opening) {
      setPointsLoading(old => ({ ...old, [trip.id]: false }));
      return;
    }
    if (Object.prototype.hasOwnProperty.call(pointsByTrip, trip.id)) return;
    setPointsLoading(old => ({ ...old, [trip.id]: true }));
    const isCurrent = () => authGeneration === authGenerationRef.current && gpsRequestGenerationRef.current.get(trip.id) === requestGeneration;
    try {
      const { data, error: pointsError } = await withTimeout(supabase.from("trip_locations")
        .select("latitude,longitude,speed_kmh,recorded_at").eq("fleet_id", fleetId).eq("trip_id", trip.id)
        .order("recorded_at", { ascending: true }).order("id").limit(3000), 15000, "טעינת נקודות ה־GPS ארכה יותר מדי.");
      if (!isCurrent()) return;
      if (pointsError) setError("לא ניתן לטעון נקודות GPS לנסיעה: " + pointsError.message);
      else setPointsByTrip(old => ({ ...old, [trip.id]: data || [] }));
    } catch (error) {
      if (isCurrent()) setError("שגיאה בטעינת נקודות GPS: " + (error?.message || "שגיאה לא ידועה"));
    } finally {
      if (isCurrent()) setPointsLoading(old => ({ ...old, [trip.id]: false }));
    }
  }

  const canViewFinancials = ["owner","fleet_manager"].includes(fleetRole);
  const date = value => value ? new Date(value).toLocaleString("he-IL", { timeZone: "Asia/Jerusalem" }) : "—";
  const elapsedDuration = (start,end) => {
    const startMs=Date.parse(start),endMs=Date.parse(end);
    if(!Number.isFinite(startMs)||!Number.isFinite(endMs)||endMs<startMs)return "נתוני זמן לא תקינים";
    const minutes=Math.round((endMs-startMs)/60000);
    return `${Math.floor(minutes/60)} שעות ו־${minutes%60} דקות`;
  };
  return <main className="trip-history-page" dir="rtl" style={{ minHeight: "100vh", padding: 24, background: "#f5f7fb", color: "#172338" }}>
    <header style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 12, flexWrap: "wrap", marginBottom: 20 }}>
      <div><h1 style={{ margin: 0 }}>היסטוריית נסיעות</h1><p style={{ color: "#718096" }}>היסטוריית נסיעות מלאה בטעינה מדורגת · עד 100 נסיעות בכל טעינה</p></div>
      <div style={{ display: "flex", gap: 8 }}>
        <button className="trip-history-action" onClick={() => loadHistory(fleetId)} style={btn}><RefreshCw size={16}/> רענון</button>
        <button className="trip-history-action" onClick={() => router.push("/")} style={btn}><ArrowRight size={16}/> לוח הבקרה</button>
      </div>
    </header>
    {error && <p style={{ background: "#fff0f0", padding: 12, borderRadius: 10 }}>{error}</p>}
    {loading ? <p>טוען היסטוריה...</p> : trips.length === 0 ? <p>עדיין לא נרשמו נסיעות בצי.</p> : trips.map(trip =>
      <article key={trip.id} className={detailsExpanded[trip.id] ? "trip-history-dossier-active" : ""} style={{ background: "white", borderRadius: 14, padding: 18, marginBottom: 12, boxShadow: "0 4px 20px #17233810" }}>
        <div style={{ display: "flex", justifyContent: "space-between", gap: 12, flexWrap: "wrap" }}>
          <div><b>{trip.driverName}</b> · {trip.vehicleName}<div style={{ color: "#718096", fontSize: 13 }}>{date(trip.started_at)} · {trip.status === "active" ? "נסיעה פעילה" : trip.status === "completed" ? "הסתיימה" : trip.status}</div></div>
          <span style={{ background: trip.status === "active" ? "#e8f1ff" : "#edf7ef", padding: "5px 10px", borderRadius: 20, height: "fit-content" }}>{trip.status === "active" ? "פעילה" : trip.status === "completed" ? "הושלמה" : trip.status}</span>
        </div>
        <p style={{ marginBottom: 8 }}>{trip.origin_address || "מוצא לא צוין"} ← {trip.destination_address || "יעד לא צוין"}</p>
        <div style={{ color: "#718096", fontSize: 13 }}>סיום: {date(trip.ended_at)} · נקודות GPS: {Object.prototype.hasOwnProperty.call(pointsByTrip, trip.id) ? pointsByTrip[trip.id].length : "ייטענו בעת פתיחת הנסיעה"}</div>
        <div style={{ display: "flex", gap: 8, flexWrap: "wrap", marginTop: 12 }}>
          <button className="trip-history-action" onClick={() => toggleDetails(trip)} style={btn}><History size={16}/>{detailsExpanded[trip.id] ? "הסתר תיק נסיעה" : "פתח תיק נסיעה מלא"}</button>
          <button className="trip-history-action" onClick={() => toggleTrip(trip)} style={btn}><MapPin size={16}/>{pointsLoading[trip.id] ? "טוען GPS..." : expanded[trip.id] && Object.prototype.hasOwnProperty.call(pointsByTrip, trip.id) ? "הסתר נקודות GPS" : "הצג נקודות GPS"}</button>
        </div>
        {detailsExpanded[trip.id] && <section style={{ marginTop: 14, borderTop: "1px solid #edf0f5", paddingTop: 14 }}>
          {detailsLoading[trip.id] ? <p>טוען את כל פרטי הנסיעה...</p> : detailsError[trip.id] ? <p role="alert" style={{ color: "#a33" }}>לא ניתן לטעון את תיק הנסיעה: {detailsError[trip.id]} <button onClick={() => { setDetailsByTrip(old => { const next={...old}; delete next[trip.id]; return next; }); loadTripDetails(trip); }} style={btn}>נסה שוב</button></p> : detailsByTrip[trip.id] && (() => {
            const d=detailsByTrip[trip.id];
            const gpsSummary=summarizeGps(pointsByTrip[trip.id]||[]);
            const customerById=new Map(d.customers.map(x=>[x.id,x]));
            const costById=new Map(d.costs.map(x=>[x.id,x]));
            const shipmentById=new Map(d.shipments.map(x=>[x.id,x]));
            const stopById=new Map(d.shipmentStops.map(x=>[x.id,x]));
            const lineById=new Map(d.shipmentLines.map(x=>[x.id,x]));
            return <div>
              <h3>סיכום נסיעה</h3>
              <div style={detailGrid}>
                <div><b>נהג</b><div>{trip.driverName}</div></div><div><b>רכב</b><div>{trip.vehicleName}</div></div>
                <div><b>תחילת נסיעה</b><div>{date(trip.started_at)}</div></div><div><b>סיום נסיעה</b><div>{date(trip.ended_at)}</div></div><div><b>משך נסיעה</b><div>{trip.ended_at?elapsedDuration(trip.started_at,trip.ended_at):"נסיעה פעילה"}</div></div>
                <div><b>מוצא</b><div>{trip.origin_address||"—"}</div></div><div><b>יעד</b><div>{trip.destination_address||"—"}</div></div>
                <div><b>סטטוס</b><div>{trip.status}</div></div><div><b>נקודות GPS</b><div>{Object.prototype.hasOwnProperty.call(pointsByTrip,trip.id)?pointsByTrip[trip.id].length:"לא נטענו עדיין"}</div></div>
                <div><b>קואורדינטות התחלה</b><div>{trip.start_lat!=null&&trip.start_lng!=null&&Number.isFinite(Number(trip.start_lat))&&Number.isFinite(Number(trip.start_lng))&&Number(trip.start_lat)>=-90&&Number(trip.start_lat)<=90&&Number(trip.start_lng)>=-180&&Number(trip.start_lng)<=180?<a href={"https://www.google.com/maps?q="+trip.start_lat+","+trip.start_lng} target="_blank" rel="noreferrer">פתח מפה</a>:"לא נשמרו"}</div></div>
                <div><b>קואורדינטות סיום</b><div>{trip.end_lat!=null&&trip.end_lng!=null&&Number.isFinite(Number(trip.end_lat))&&Number.isFinite(Number(trip.end_lng))&&Number(trip.end_lat)>=-90&&Number(trip.end_lat)<=90&&Number(trip.end_lng)>=-180&&Number(trip.end_lng)<=180?<a href={"https://www.google.com/maps?q="+trip.end_lat+","+trip.end_lng} target="_blank" rel="noreferrer">פתח מפה</a>:"לא נשמרו"}</div></div>
              </div>
              {gpsSummary&&<div style={detailCard}><h3 style={{marginTop:0}}>סיכום GPS — מרחק משוער</h3><div>נקודות שנשמרו: {gpsSummary.pointCount} · נקודות תקינות: {gpsSummary.validPointCount}</div><div>מרחק משוער: {gpsSummary.distanceKm.toFixed(2)} ק״מ · משך בין נקודה ראשונה לאחרונה: {Math.floor(gpsSummary.durationMinutes/60)} שעות ו־{Math.round(gpsSummary.durationMinutes%60)} דקות</div><small>המרחק מחושב מנקודות GPS בלבד ואינו מד אוץ או מרחק מסלול מאושר.{gpsSummary.gaps>0 ? " נמצאו "+gpsSummary.gaps+" פערי מעקב מעל 15 דקות, ולכן המרחק עשוי להיות חלקי." : ""}{gpsSummary.outlierSegments>0 ? " הושמטו "+gpsSummary.outlierSegments+" מקטעים שמהירותם המחושבת מעל 160 קמ״ש בגלל חשד לקפיצת GPS." : ""}{gpsSummary.truncated ? " הוצגו 3,000 נקודות לכל היותר; ייתכנו נקודות נוספות." : ""}</small></div>}
              {d.task&&<><h3>משימה מקורית</h3><p><b>{d.task.reference_code||d.task.title}</b> · {d.task.description||"—"}</p><p>{d.task.pickup_address||"—"} ← {d.task.delivery_address||"—"} · {d.task.status} · מועד מתוכנן: {date(d.task.scheduled_at)}</p></>}
              {d.plan&&<><h3>תוכנית חלוקה ומשקל</h3><p>תאריך: {d.plan.work_date} · סטטוס: {d.plan.status} · משקל נוכחי: {d.plan.current_gross_weight_kg??"—"} ק״ג · מגבלת משקל כולל: {d.plan.registered_gross_limit_kg??"—"} ק״ג · מגבלת סרן: {d.plan.registered_axle_limit_kg??"—"} ק״ג</p><p>משקל טרה: {d.plan.tare_weight_kg??"—"} ק״ג · עומס סרן מרבי נמדד: {d.plan.current_heaviest_axle_kg??"—"} ק״ג</p><p>אסמכתת שקילה: {d.plan.measurement_reference||"—"} · מקור: {d.plan.measurement_source||"—"} · נמדד: {date(d.plan.measurement_at)}</p></>}
              {d.dailyLoadEvents.length>0&&<><h3>יומן שקילות ושינויי מטען</h3>{d.dailyLoadEvents.map(event=><div key={event.id} style={detailCard}><b>{event.operation_kind==="load"?"העמסה":"פריקה"} · {event.quantity_kg} ק״ג · גרסה {event.revision}</b><div>משקל כולל קודם: {event.previous_gross_weight_kg} ק״ג · לאחר הפעולה: {event.resulting_gross_weight_kg} ק״ג · עומס סרן מרבי: {event.resulting_heaviest_axle_kg} ק״ג</div><small>{date(event.measured_at)} · {event.measurement_source} · אסמכתה: {event.measurement_reference}</small></div>)}</>}
              {d.stops.length>0&&<><h3>תחנות מסלול העבודה</h3>{d.stops.map(stop=><div key={stop.id} style={detailCard}><b>תחנה {stop.sequence_no} · {stop.operation_kind==="unload"?"פריקה":"איסוף"}</b><div>{stop.address}</div><small>סטטוס: {stop.status} · מתוכנן: {stop.planned_quantity_kg??"—"} ק״ג · בפועל: {stop.actual_quantity_kg??"—"} ק״ג · הושלם: {date(stop.completed_at)}</small>{stop.skipped_reason&&<p>סיבת דילוג: {stop.skipped_reason} · מועד דילוג: {date(stop.skipped_at)}</p>}</div>)}</>}
              {d.shipments.length>0&&<><h3>משלוחים ולקוחות ששויכו לנסיעה</h3>{d.shipments.map(shipment=>{const customer=customerById.get(shipment.customer_id);const linked=d.assignments.filter(a=>a.shipment_id===shipment.id);return <div key={shipment.id} style={detailCard}><b>{customer?.display_name||shipment.customer_name||"לקוח לא צוין"}</b><div>משלוח: {shipment.delivery_reference||shipment.customer_reference||"—"} · סטטוס: {shipment.status}</div>{shipment.notes&&<p>{shipment.notes}</p>}{linked.map(link=>{const stop=stopById.get(link.shipment_stop_id);const rows=d.stopLines.filter(x=>x.stop_id===link.shipment_stop_id);return <div key={link.shipment_stop_id} style={{marginTop:8,paddingTop:8,borderTop:"1px solid #edf0f5"}}><b>תחנת משלוח {stop?.sequence_no??"—"} · {stop?.address||"כתובת לא צוינה"}</b><div>סטטוס: {stop?.status||"—"} · {stop?.exception_reason||""}</div>{rows.map(row=>{const line=lineById.get(row.shipment_line_id);return <div key={row.id} style={{fontSize:13,marginTop:4}}>{line?.description||line?.item_code||"פריט"} · מתוכנן {row.planned_quantity??"—"} · נמסר {row.delivered_quantity??"—"} · אושר {row.accepted_quantity??"לא תועד"} · פגום {row.damaged_quantity??"—"} · נדחה {row.rejected_quantity??"—"} · הוחזר {row.returned_quantity??"—"}</div>})}</div>})}</div>})}</>}
              {d.shipments.length===0&&d.plan&&<p>לא נמצאו משלוחים מקושרים לתוכנית זו.</p>}
              {d.shipments.length===0&&!d.plan&&<p>לא קיימים משלוחים משויכים ישירות לנסיעה זו. המערכת אינה משייכת משלוחים לפי התאמת נהג או רכב בלבד, כדי למנוע הצגת נתוני לקוח שגויים.</p>}
              {d.proofs.length>0&&<><h3>אישורי מסירה והוכחות</h3><small>קישורי התמונות והחתימות מאובטחים ותקפים לחמש דקות. אם קישור פג, סגור ופתח מחדש את תיק הנסיעה כדי לחדש אותו.</small>{d.proofs.map(proof=><div key={proof.id} style={detailCard}><b>{proof.recipient_name||"מקבל לא צוין"} · {proof.proof_status}</b><div>תאריך: {date(proof.created_at)} · משטחים: נמסרו {proof.pallets_delivered??"—"}, התקבלו {proof.pallets_received??"—"}, פגומים {proof.pallets_damaged??"—"}</div>{proof.recipient_note&&<p>הערה: {proof.recipient_note}</p>}{proof.exception_reason&&<p>חריגה: {proof.exception_reason}</p>}{proof.signatureUrl&&<p><a href={proof.signatureUrl} target="_blank" rel="noreferrer">צפה בחתימה</a></p>}{proof.photoUrls.map((url,index)=><a key={index} href={url} target="_blank" rel="noreferrer" style={{marginInlineEnd:10}}>תמונת מסירה {index+1}</a>)}{proof.mediaUnavailable&&<small>חלק מקובצי ההוכחה לא זמינים כרגע לצפייה.</small>}<div>GPS מסירה: {proof.gps_evidence_status||"לא תועד"} · דיוק: {proof.gps_accuracy_m??"—"} מ׳ · זמן תיקון: {date(proof.gps_fix_at)} · זמן קליטה: {date(proof.gps_received_at)} · סיבה: {proof.gps_evidence_reason||"—"}</div>{proof.gps_latitude!=null&&proof.gps_longitude!=null&&Number.isFinite(Number(proof.gps_latitude))&&Number.isFinite(Number(proof.gps_longitude))&&Number(proof.gps_latitude)>=-90&&Number(proof.gps_latitude)<=90&&Number(proof.gps_longitude)>=-180&&Number(proof.gps_longitude)<=180&&<a href={"https://www.google.com/maps?q="+proof.gps_latitude+","+proof.gps_longitude} target="_blank" rel="noreferrer">מיקום המסירה במפה</a>}</div>)}</>}
              {d.notes.length>0&&<><h3>תעודות משלוח – צילום המסמך שהונפק</h3>{d.notes.map(note=>{const snapshot=note.document_snapshot||{};const issuer=snapshot.issuer||{};const customer=snapshot.customer||{};const stop=snapshot.stop||{};const exchange=snapshot.pallet_exchange||{};const proof=d.proofs.find(item=>item.id===note.proof_id);return <div key={note.id} style={detailCard}>
                <b>תעודת משלוח {snapshot.note_number||note.note_number}</b><div>הופקה: {date(snapshot.issued_at||note.issued_at)} · {snapshot.legal_notice||"תעודת משלוח"}</div>
                <h4>פרטי המנפיק</h4><div>{issuer.name||snapshot.fleet_name||"—"} · ח.פ./ע.מ.: {issuer.business_id||"—"}</div><div>{issuer.address||"—"} · {issuer.phone||"—"} · {issuer.email||"—"}</div>
                <h4>פרטי הלקוח והמשלוח</h4><div>לקוח: {customer.name||"—"} · אסמכתת לקוח: {customer.reference||"—"} · אסמכתת משלוח: {customer.delivery_reference||"—"}</div><div>תאריך מתוכנן: {date(snapshot.shipment?.scheduled_at)} · תחנה {stop.sequence_no??"—"} ({stop.type||"—"}) · {stop.address||"—"}</div><div>סטטוס תחנה: {stop.status||"—"} · הושלמה: {date(stop.completed_at)} · חריגה: {stop.exception_reason||"—"}</div>
                <h4>פריטי המטען כפי שנרשמו בתעודה</h4>{Array.isArray(snapshot.cargo_lines)&&snapshot.cargo_lines.length>0?<div style={{overflowX:"auto"}}><table style={{width:"100%",borderCollapse:"collapse",fontSize:12}}><thead><tr>{["פריט","יחידה","מתוכנן","נמסר","אושר","פגום","נדחה","הוחזר"].map(label=><th key={label} style={{borderBottom:"1px solid #dce3ec",padding:6,textAlign:"right"}}>{label}</th>)}</tr></thead><tbody>{snapshot.cargo_lines.map((line,index)=><tr key={index}>{[line.description||line.item_code||"—",line.unit||"—",line.planned_quantity??"—",line.delivered_quantity??"—",line.accepted_quantity??"—",line.damaged_quantity??"—",line.rejected_quantity??"—",line.returned_quantity??"—"].map((value,i)=><td key={i} style={{borderBottom:"1px solid #edf0f5",padding:6}}>{value}</td>)}</tr>)}</tbody></table></div>:<p>אין פריטי מטען בצילום התעודה.</p>}
                <h4>החלפת משטחים</h4><div>נמסרו: {exchange.delivered??"—"} · התקבלו: {exchange.received??"—"} · פגומים: {exchange.damaged??"—"} · יתרה: {exchange.outstanding??"—"} {exchange.unit||"משטחים"}</div>
                <h4>אישור מסירה</h4><div>סטטוס: {snapshot.proof?.status||proof?.proof_status||"—"} · מקבל: {snapshot.proof?.recipient_name||proof?.recipient_name||"—"}</div><div>הערת מקבל: {snapshot.proof?.recipient_note||proof?.recipient_note||"—"} · חריגה: {snapshot.proof?.exception_reason||proof?.exception_reason||"—"}</div><div>GPS: {snapshot.proof?.gps_evidence_status||proof?.gps_evidence_status||"—"} · דיוק: {snapshot.proof?.gps_accuracy_m??proof?.gps_accuracy_m??"—"} מ׳ · זמן קליטה: {date(snapshot.proof?.gps_received_at||proof?.gps_received_at)}</div>
                {proof?.signatureUrl&&<div style={{marginTop:8}}><b>חתימת מקבל</b><div><img src={proof.signatureUrl} alt="חתימת מקבל הסחורה" style={{maxWidth:260,maxHeight:100,objectFit:"contain",background:"#fff",border:"1px solid #dce3ec"}}/></div></div>}
                {proof?.photoUrls?.length>0&&<div style={{display:"flex",flexWrap:"wrap",gap:8,marginTop:8}}>{proof.photoUrls.map((url,index)=><figure key={index} style={{margin:0}}><img src={url} alt={"תמונת מסירה "+(index+1)} style={{maxWidth:180,maxHeight:140,objectFit:"contain",background:"#fff",border:"1px solid #dce3ec"}}/><figcaption style={{fontSize:11}}>תמונת מסירה {index+1}</figcaption></figure>)}</div>}
                {proof?.mediaUnavailable&&<small>חלק מקובצי ההוכחה אינם זמינים כרגע לצפייה.</small>}
              </div>})}</>}
              {canViewFinancials&&(d.costs.length>0||d.costAllocations.length>0)&&<><h3>הוצאות והקצאת עלויות לנסיעה</h3>{d.costs.map(cost=><div key={cost.id} style={detailCard}>{cost.category} · {cost.amount} {cost.currency} · {cost.description||"—"} · סטטוס הקצאה: {cost.allocation_status}{cost.direct_shipment_id&&<span> · משלוח ישיר: {shipmentById.get(cost.direct_shipment_id)?.delivery_reference||shipmentById.get(cost.direct_shipment_id)?.customer_reference||"משלוח מקושר"}</span>}</div>)}{d.costAllocations.length>0&&<><h4>פירוט חלוקת עלויות לפי לקוח ומשלוח</h4>{d.costAllocations.map(allocation=>{const customer=customerById.get(allocation.customer_id);const shipment=shipmentById.get(allocation.shipment_id);const sourceCost=costById.get(allocation.cost_entry_id);return <div key={allocation.id} style={detailCard}><b>{customer?.display_name||customer?.legal_name||"לקוח"}</b><div>משלוח: {shipment?.delivery_reference||shipment?.customer_reference||"—"} · {sourceCost?.category||"עלות"} שהוקצתה: {allocation.amount} {sourceCost?.currency||"ILS"} · מרחק מיוחס: {allocation.allocated_distance_km} ק״מ</div><small>שיטת הקצאה: {allocation.allocation_method}</small></div>})}</>}</>}
              {!canViewFinancials&&<p>נתוני עלויות והקצאת רווחים זמינים לבעלים ולמנהלי צי בלבד.</p>}
              {(() => {
                const auditEvents = [
                  ...d.shipmentStopEvents.map(event => ({id:"shipment-"+event.id,created_at:event.created_at,label:"תוצאת תחנת משלוח",description:[event.event_type,event.payload?.status,event.payload?.exception_reason].filter(Boolean).join(" · "),raw:event.payload})),
                  ...d.runShipmentEvents.map(event => ({id:"run-shipment-"+event.id,created_at:event.created_at,label:"שינוי שיוך משלוח למסלול",description:[event.event_type,event.reason].filter(Boolean).join(" · "),raw:event.details})),
                  ...d.runStatusEvents.map(event => ({id:"run-status-"+event.id,created_at:event.created_at,label:"שינוי מצב תחנה במסלול",description:[event.event_type,event.reason].filter(Boolean).join(" · "),raw:{reason:event.reason,actor_id:event.actor_id,stop_id:event.stop_id}})),
                  ...d.noteAdjustments.map(event => ({id:"note-"+event.id,created_at:event.created_at,label:"תיקון או ביטול תעודת משלוח",description:[event.adjustment_type,event.reason].filter(Boolean).join(" · "),raw:event.payload})),
                  ...d.costAuditEvents.map(event => ({id:"cost-"+event.id,created_at:event.created_at,label:"שינוי ביומן עלויות",description:[event.event_type,event.details?.reason].filter(Boolean).join(" · "),raw:event.details}))
                ].sort((a,b)=>new Date(b.created_at)-new Date(a.created_at));
                return auditEvents.length>0?<><h3>יומן שינויים וביקורת</h3>{auditEvents.map(event=><div key={event.id} style={detailCard}><b>{event.label}</b><div>{event.description||"פרטי אירוע נוספים נשמרו ביומן."}</div><small>{date(event.created_at)}</small>{event.raw&&<details><summary>פרטים מלאים</summary><pre style={{whiteSpace:"pre-wrap",wordBreak:"break-word",fontSize:12,margin:0}}>{JSON.stringify(event.raw,null,2)}</pre></details>}</div>)}</>:null;
              })()}
              <h3>דלק ואנרגיה</h3><p>רישומי הדלק נשמרים כרגע בספר הדלק לפי רכב ומד אוץ ואינם מקושרים לנסיעה מסוימת. לכן הם אינם מוצגים כאן כדי למנוע שיוך שגוי.</p>
              {d.inspections.length>0&&<><h3>בדיקות רכב לפני נסיעה</h3>{d.inspections.map(item=><div key={item.id} style={detailCard}> {date(item.inspected_at)} · {item.passed?"עבר":"נכשל"} · {item.defects||"לא דווחו ליקויים"}<details><summary>רשימת בדיקה</summary><pre style={{whiteSpace:"pre-wrap"}}>{JSON.stringify(item.checklist,null,2)}</pre></details></div>)}</>}
              {d.incidents.length>0&&<><h3>אירועי בטיחות בנסיעה</h3>{d.incidents.map(item=><div key={item.id} style={detailCard}>{item.severity} · {item.incident_type} · {item.status}<p>{item.description}</p><small>{date(item.reported_at)} · {item.location_text||"מיקום לא צוין"} · טופל: {date(item.resolved_at)} · סיכום טיפול: {item.resolution_notes||"—"}</small></div>)}</>}
              <button className="trip-history-action" onClick={()=>window.print()} style={{...btn,marginTop:12}}>הדפסה / שמירה כ־PDF</button>
            </div>;
          })()}
          {pointsLoading[trip.id] ? <p>טוען נקודות GPS...</p> : (pointsByTrip[trip.id] || []).length === 0 ? <p>לא נשמרו נקודות GPS בנסיעה זו.</p> : (pointsByTrip[trip.id] || []).map((point, index) =>
            <div key={index} style={{ display: "flex", justifyContent: "space-between", gap: 10, padding: "7px 0", fontSize: 13, borderBottom: "1px solid #f0f2f6" }}>
              <span>{date(point.recorded_at)}</span>
              {Number.isFinite(Number(point.latitude)) && Number.isFinite(Number(point.longitude)) && Number(point.latitude) >= -90 && Number(point.latitude) <= 90 && Number(point.longitude) >= -180 && Number(point.longitude) <= 180 ? <a target="_blank" rel="noreferrer" href={"https://www.google.com/maps?q=" + Number(point.latitude) + "," + Number(point.longitude)} style={{ color: "#3867e8" }}><MapPin size={14} style={{ verticalAlign: "middle" }}/> {Number(point.latitude).toFixed(5)}, {Number(point.longitude).toFixed(5)}</a> : <span>נקודת GPS לא תקינה</span>}
            </div>)}
        </section>}

      </article>)}
    {!loading && historyHasMore && <div style={{display:"flex",justifyContent:"center",padding:16}}>
      <button className="trip-history-action" disabled={loadingMoreTrips} onClick={()=>loadHistory(fleetId,authGenerationRef.current,{append:true})} style={{...btn,opacity:loadingMoreTrips?0.6:1}}>
        {loadingMoreTrips?"טוען נסיעות קודמות...":"טען 100 נסיעות קודמות"}
      </button>
    </div>}
  </main>;
}
const detailGrid = { display:"grid", gridTemplateColumns:"repeat(auto-fit,minmax(180px,1fr))", gap:10, background:"#f7f9fc", borderRadius:10, padding:12 };
const detailCard = { background:"#f8fafc", border:"1px solid #e8edf4", borderRadius:10, padding:12, marginBottom:8, overflowWrap:"anywhere" };
const btn = { display: "inline-flex", alignItems: "center", gap: 7, border: "1px solid #e1e7f0", background: "white", padding: "9px 12px", borderRadius: 10, cursor: "pointer", color: "#172338" };
