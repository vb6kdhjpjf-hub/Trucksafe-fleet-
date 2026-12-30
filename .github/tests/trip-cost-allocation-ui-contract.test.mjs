import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const root=new URL("../../",import.meta.url);
const read=async path=>readFile(new URL(path,root),"utf8");

test("shipment creation captures and sends unit weights without forcing unknown weights",async()=>{
 const page=await read("app/shipments/page.js");
 assert.match(page,/unit_weight_kg/);
 assert.match(page,/משקל ליחידה בק״ג/);
 assert.match(page,/unit_weight_kg:l\.unit_weight_kg\?Number\(l\.unit_weight_kg\):null/);
 assert.match(page,/planned_weight_kg/);
 assert.match(page,/משקל אוטומטי לפי יחידת המידה/);
});

test("trip cost workspace uses authenticated fleet resolution and controlled RPCs only",async()=>{
 const page=await read("app/trip-costs/page.js");
 assert.match(page,/resolveFleetWorkspace/);
 assert.match(page,/supabase\.rpc\(direct\?"create_direct_trip_cost_entry":"create_trip_cost_entry"/);
 assert.match(page,/supabase\.rpc\("allocate_trip_cost_by_route_distance"/);
 assert.match(page,/p_idempotency_key:idempotencyKey/);
 assert.match(page,/requestKeyRef/);
 assert.match(page,/שיוך עלות/);
 assert.match(page,/סיבה לשיוך הישיר/);
 assert.match(page,/משקל המטען המתוכנן שנותר ברכב/);
 assert.doesNotMatch(page,/\.insert\(|\.update\(|\.upsert\(/);
 assert.match(page,/בדוק את מצב ההוצאה לפני ניסיון חוזר/);
 assert.match(page,/רכישת דלק אינה בהכרח צריכת דלק/);
 assert.match(page,/מקטע החזרה מחולק בין כל לקוחות הקו לפי המשקל המתוכנן המקורי/);
 assert.match(page,/כלל חלוקה חשבונאי, ולא מדידה של המטען שנשאר בפועל ברכב/);
 assert.doesNotMatch(page,/מקטע החזרה ללא מטען מתחלק/);
});

test("finance navigation exposes trip cost allocation only to finance managers",async()=>{
 const page=await read("app/page.js");
 assert.match(page,/href="\/trip-costs"/);
 assert.match(page,/\["owner","fleet_manager"\]\.includes\(fleet\.role\)/);
});

test("trip costs include task-based trips and prevent stale tenant data after account changes",async()=>{
 const page=await read("app/trip-costs/page.js");
 assert.doesNotMatch(page,/\.not\("daily_work_plan_id","is",null\)/);
 assert.match(page,/\.in\("status",\["active","completed"\]\)/);
 assert.match(page,/authGenerationRef=useRef\(0\)/);
 assert.match(page,/loadGenerationRef=useRef\(0\)/);
 assert.match(page,/onAuthStateChange/);
 assert.match(page,/clearPrivateState/);
 assert.match(page,/if\(!isCurrent\(\)\)return/);
});

test("customer cost allocation is disabled for task trips without linked shipments",async()=>{
 const page=await read("app/trip-costs/page.js");
 assert.match(page,/trip\?\.shipments\?\.length>0/);
 assert.match(page,/אין משלוחים משויכים לנסיעה — לא ניתן לחלק ללקוחות/);
});

test("trip cost workspace loads complete fleet finance data with stable pagination and fails closed",async()=>{
 const page=await read("app/trip-costs/page.js");
 assert.match(page,/for\(let offset=0;offset<10000;offset\+=500\)/);
 assert.match(page,/\.range\(offset,Math\.min\(offset\+500,10000\)-1\)/);
 assert.match(page,/\.range\(10000,10000\)/);
 assert.match(page,/לא הוצגו נתונים חלקיים/);
 assert.match(page,/\.order\("created_at",\{ascending:false\}\)\.order\("id"\)/);
 assert.match(page,/\.order\("started_at",\{ascending:false\}\)\.order\("id"\)/);
 assert.match(page,/טעינת נתוני הרווחיות והקצאת העלויות ארכה יותר מדי/);
 assert.doesNotMatch(page,/\.limit\((250|500|2000)\)/);
});

test("allocation recovery never claims refresh succeeded when the refresh failed",async()=>{
 const page=await read("app/trip-costs/page.js");
 assert.match(page,/החלוקה נשמרה בהצלחה, אך רענון הנתונים נכשל/);
 assert.match(page,/אין לנסות לחלק את ההוצאה שוב/);
 assert.match(page,/לא ניתן לאמת אם החלוקה הושלמה/);
 assert.match(page,/if\(latest\?\.allocation_status==="allocated"\)[\s\S]*?try\{[\s\S]*?await load\(fleet\.id,actionGeneration\)[\s\S]*?catch\(refreshError\)/);
});


test("trip cost idempotency key survives refresh through actor-and-fleet-scoped session storage",async()=>{
 const page=await read("app/trip-costs/page.js");
 assert.match(page,/createRequestStorageKey\("trip-cost-entry",fleet\.id,actionUserId\)/);
 assert.match(page,/fingerprintCreateRequest\(requestPayload\)/);
 assert.match(page,/getOrCreateCreateRequestAttempt/);
 assert.match(page,/clearCreateRequestAttempt/);
 assert.match(page,/אין לשלוח הוצאה ללא מזהה קבוע/);
});
