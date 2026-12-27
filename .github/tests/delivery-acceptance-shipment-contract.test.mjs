import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217062858_include_accepted_quantity_in_delivery_note_snapshot.sql", import.meta.url), "utf8");
const shipmentPage = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");

test("new delivery-note snapshots preserve the customer-accepted cargo quantity", () => {
  assert.match(migration, /complete_delivery_document\(/i);
  assert.match(migration, /accepted_quantity'',sl\.accepted_quantity/i);
  assert.match(migration, /refusing to patch an unexpected function definition/i);
});

test("existing shipment workflow submits, validates and displays accepted quantities", () => {
  assert.match(shipmentPage, /accepted_quantity:Number\(value\.accepted_quantity/);
  assert.match(shipmentPage, /accepted_quantity\+line\.returned_quantity>line\.delivered_quantity/);
  assert.match(shipmentPage, /<th>אושר<\/th>/);
  assert.match(shipmentPage, /line\.accepted_quantity/);
  assert.match(shipmentPage, /<label>אושר על ידי הלקוח/);
  assert.match(shipmentPage, /accepted_quantity\?\?0/);
});

test("shipment workflow exposes the dedicated delivery acceptance workspace", () => {
  assert.match(shipmentPage, /href="\/delivery-acceptance"/);
});

test("shipment history explicitly warns when the 100-row shipment or delivery-note query cap is reached",()=>{
 assert.match(shipmentPage,/setShipmentHistoryCapped\(\(ship\.data\|\|\[\]\)\.length===100\)/);
 assert.match(shipmentPage,/setDeliveryNotesCapped\(\(doc\.data\|\|\[\]\)\.length===100\)/);
 assert.match(shipmentPage,/נטענו 100 המשלוחים האחרונים בלבד/);
 assert.match(shipmentPage,/נטענו 100 תעודות המשלוח האחרונות בלבד/);
 assert.match(shipmentPage,/אין להשתמש במספרים המוצגים כסיכום מלא/);
});
