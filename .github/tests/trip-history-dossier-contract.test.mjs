import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const history = readFileSync(new URL("../../app/history/page.js", import.meta.url), "utf8");
const styles = readFileSync(new URL("../../app/globals.css", import.meta.url), "utf8");

test("trip history exposes a working full-dossier action separate from GPS expansion", () => {
  assert.match(history, /onClick=\{\(\) => toggleDetails\(trip\)\}/);
  assert.match(history, /onClick=\{\(\) => toggleTrip\(trip\)\}/);
  assert.match(history, /detailsExpanded/);
  assert.match(history, /expanded\[trip\.id\]/);
});

test("trip history batches driver and vehicle lookups instead of issuing per-row queries", () => {
  assert.match(history, /driverIds\.length \? supabase\.from\("drivers"\)/);
  assert.match(history, /vehicleIds\.length \? supabase\.from\("vehicles"\)/);
  assert.match(history, /driversById\.get\(trip\.driver_id\)/);
  assert.match(history, /vehiclesById\.get\(trip\.vehicle_id\)/);
  assert.doesNotMatch(history, /Promise\.all\(\(data \|\| \[\]\)\.map\(async trip/);
});

test("trip dossier follows the real daily-run to customer shipment relationship", () => {
  assert.match(history, /from\("daily_work_plans"\)/);
  assert.match(history, /from\("daily_work_stops"\)/);
  assert.match(history, /from\("daily_work_stop_shipment_stops"\)/);
  assert.match(history, /from\("shipments"\)/);
  assert.match(history, /from\("shipment_stops"\)/);
  assert.match(history, /from\("shipment_stop_lines"\)/);
  assert.match(history, /from\("customers"\)/);
  assert.ok(history.includes('from("delivery_proofs")') && history.includes('.in("stop_id", stopIds)'));
  assert.ok(history.includes('from("delivery_notes")') && history.includes('.in("stop_id", stopIds)'));
});

test("trip dossier includes delivery proof, issued notes, costs, inspections and incidents", () => {
  for (const table of ["delivery_proofs", "delivery_notes", "trip_cost_entries", "inspections", "incidents"]) {
    assert.match(history, new RegExp('from\\("' + table + '"\\)'));
  }
  assert.match(history, /document_snapshot/);
  assert.match(history, /snapshot\.cargo_lines/);
  assert.match(history, /snapshot\.pallet_exchange/);
  assert.match(history, /issuer\.business_id/);
  assert.match(history, /proof\?\.signatureUrl/);
  assert.match(history, /proof\?\.photoUrls/);
  assert.match(history, /gps_evidence_status/);
  assert.match(history, /shipmentById\.get\(cost\.direct_shipment_id\)/);
  assert.match(history, /from\("trip_cost_allocations"\)/);
  assert.match(history, /costAllocations: allocationRows/);
  assert.match(history, /פירוט חלוקת עלויות לפי לקוח ומשלוח/);
  assert.match(history, /allocation\.allocated_distance_km/);
  assert.match(history, /Number\(trip\.start_lat\)>=-90/);
  assert.match(history, /Number\(proof\.gps_latitude\)>=-90/);
});

test("private delivery proof media is exposed only through short-lived signed URLs", () => {
  assert.match(history, /createSignedUrl\([^,]+, 300\)/);
  assert.match(history, /target="_blank" rel="noreferrer"/);
  assert.doesNotMatch(history, /href=\{proof\.signature_object_path\}/);
});

test("trip dossier offers browser print and PDF export", () => {
  assert.match(history, /הדפסה \/ שמירה כ־PDF/);
  assert.match(history, /window\.print\(\)/);
  assert.match(history, /trip-history-dossier-active/);
  assert.match(styles, /article:not\(\.trip-history-dossier-active\) \{ display: none !important; \}/);
  assert.match(history, /לא קיימים משלוחים משויכים ישירות לנסיעה זו/);
  assert.match(history, /אינם מקושרים לנסיעה מסוימת/);
});

test("trip dossier includes immutable shipment, delivery-note, daily-run and cost audit history",()=>{
  assert.match(history,/from\("shipment_stop_events"\)/);
  assert.match(history,/from\("daily_work_stop_shipment_events"\)/);
  assert.match(history,/from\("daily_work_stop_status_events"\)/);
  assert.match(history,/from\("delivery_note_adjustments"\)/);
  assert.match(history,/from\("trip_cost_audit_events"\)/);
  assert.match(history,/יומן שינויים וביקורת/);
  assert.match(history,/תיקון או ביטול תעודת משלוח/);
  assert.match(history,/שינוי ביומן עלויות/);
});

test("trip dossier computes a clearly labeled approximate GPS distance and exposes tracking gaps",()=>{
  assert.match(history,/function summarizeGps\(points\)/);
  assert.match(history,/6371 \* 2 \* Math\.asin/);
  assert.match(history,/מרחק משוער/);
  assert.match(history,/פערי מעקב מעל 15 דקות/);
  assert.match(history,/הוצגו 3,000 נקודות לכל היותר/);
  assert.match(history,/\.eq\("fleet_id", fleetId\)\.eq\("trip_id", trip\.id\)/);
});

test("shipment-level cost allocations retain their source cost category and currency", () => {
  assert.match(history, /const costById=new Map\(d\.costs\.map\(x=>\[x\.id,x\]\)\)/);
  assert.match(history, /costById\.get\(allocation\.cost_entry_id\)/);
  assert.match(history, /sourceCost\?\.currency\|\|"ILS"/);
});

test("trip dossier exposes full audit payloads without flattening or discarding event details",()=>{
  assert.match(history,/event\.raw&&<details>/);
  assert.match(history,/JSON\.stringify\(event\.raw,null,2\)/);
  assert.match(history,/פרטים מלאים/);
});

test("trip history bounds auth, list, detail, GPS and signed-media requests and deduplicates detail loads",()=>{
 assert.match(history,/function withTimeout\(promise, ms, message\)/);
 assert.match(history,/withTimeout\(supabase\.auth\.getSession\(\), 10000/);
 assert.match(history,/withTimeout\(resolveFleetWorkspace\(/);
 assert.match(history,/let query = supabase\.from\("trips"\)/);
 assert.match(history,/withTimeout\(\s*query\.order\("started_at", \{ ascending: false \}\)\.order\("id", \{ ascending: false \}\)\.limit\(101\),\s*15000/);
 assert.match(history,/withTimeout\(Promise\.all\(proofs\.map/);
 assert.match(history,/withTimeout\(supabase\.from\("trip_locations"\)/);
 assert.match(history,/detailsInFlightRef\.current\.has\(trip\.id\)/);
 assert.match(history,/detailsInFlightRef\.current\.delete\(trip\.id\)/);
});

test("trip dossier includes the immutable daily load and weighbridge event history",()=>{
 assert.match(history,/from\("daily_load_events"\)/);
 assert.match(history,/dailyLoadEvents,/);
 assert.match(history,/יומן שקילות ושינויי מטען/);
 assert.match(history,/previous_gross_weight_kg/);
 assert.match(history,/resulting_gross_weight_kg/);
 assert.match(history,/measurement_reference/);
 assert.match(history,/\.order\("revision"\)\.order\("measured_at"\)\.order\("id"\)/);
});

test("trip dossier loads financial records only for owner and fleet-manager roles",()=>{
 assert.match(history,/const \[fleetRole, setFleetRole\] = useState\(null\)/);
 assert.match(history,/setFleetRole\(workspace\.fleet\.role\)/);
 assert.match(history,/\["owner","fleet_manager"\]\.includes\(fleetRole\)\s*\? read\(supabase\.from\("trip_cost_entries"\)/);
 assert.match(history,/\["owner","fleet_manager"\]\.includes\(fleetRole\)\s*\? read\(supabase\.from\("trip_cost_allocations"\)/);
 assert.match(history,/costRows\.length && \["owner","fleet_manager"\]\.includes\(fleetRole\)/);
 assert.match(history,/!canViewFinancials&&<p>נתוני עלויות והקצאת רווחים זמינים לבעלים ולמנהלי צי בלבד/);
});

test("trip history uses stable cursor pagination instead of stopping at the latest 100 trips",()=>{
 assert.match(history,/historyCursor/);
 assert.match(history,/historyHasMore/);
 assert.match(history,/historyPageInFlightRef/);
 assert.match(history,/const pageRequestToken = append \?/);
 assert.match(history,/historyPageInFlightRef\.current === pageRequestToken/);
 assert.match(history,/limit\(101\)/);
 assert.match(history,/rawRows\.length > 100/);
 assert.match(history,/rawRows\.slice\(0, 100\)/);
 assert.match(history,/started_at\.lt\.\$\{cursor\.started_at\},and\(started_at\.eq\.\$\{cursor\.started_at\},id\.lt\.\$\{cursor\.id\}\)/);
 assert.match(history,/order\("started_at", \{ ascending: false \}\)\.order\("id", \{ ascending: false \}\)/);
 assert.match(history,/טען 100 נסיעות קודמות/);
 assert.match(history,/setTrips\(old => append \? \[\.\.\.old, \.\.\.rows\] : rows\)/);
});

test("trip dossier shows elapsed trip duration separately from the GPS-derived estimate",()=>{
 assert.match(history,/const elapsedDuration = \(start,end\) =>/);
 assert.match(history,/endMs<startMs\)return "נתוני זמן לא תקינים"/);
 assert.match(history,/Math\.round\(\(endMs-startMs\)\/60000\)/);
 assert.match(history,/<b>משך נסיעה<\/b>/);
 assert.match(history,/elapsedDuration\(trip\.started_at,trip\.ended_at\)/);
 assert.match(history,/נסיעה פעילה/);
});

test("trip dossier resolves shipments referenced only by direct trip costs",()=>{
 assert.match(history,/costRows\.map\(row => row\.direct_shipment_id\)/);
 assert.match(history,/referencedShipmentIds/);
 assert.match(history,/missingReferencedShipmentIds/);
 assert.match(history,/shipmentById\.get\(cost\.direct_shipment_id\)/);
});

test("cached trip dossier renews short-lived private proof URLs when reopened",()=>{
 assert.match(history,/mediaUrlsCreatedAt: Date\.now\(\)/);
 assert.match(history,/async function refreshTripProofMedia\(trip, cachedDetails\)/);
 assert.match(history,/Date\.now\(\) - Number\(cached\.mediaUrlsCreatedAt \|\| 0\) >= 240000/);
 assert.match(history,/if \(!cached\) loadTripDetails\(trip\)/);
 assert.match(history,/refreshTripProofMedia\(trip, cached\)/);
 assert.match(history,/mediaRefreshInFlightRef\.current\.get\(trip\.id\) === requestToken/);
 assert.match(history,/mediaRefreshInFlightRef\.current\.clear\(\)/);
 assert.match(history,/קישורי התמונות והחתימות מאובטחים ותקפים לחמש דקות/);
});


test("trip dossier detail queries paginate all child records and fail closed at the safe cap",()=>{
 assert.match(history,/const read = async query => \{/);
 assert.match(history,/query\.order\("id"\)\.range\(offset, Math\.min\(offset \+ 500, 10000\) - 1\)/);
 assert.match(history,/query\.order\("id"\)\.range\(offset/);
 assert.match(history,/query\.range\(10000, 10000\)/);
 assert.match(history,/תיק הנסיעה חורג ממגבלת הטעינה הבטוחה; לא הוצגו פרטים חלקיים/);
 assert.match(history,/טעינת יומן השקילות והביקורת ארכה יותר מדי/);
 assert.match(history,/\]\), 60000, "טעינת יומן השקילות והביקורת/);
});
