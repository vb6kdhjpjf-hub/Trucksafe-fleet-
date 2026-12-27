import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page = readFileSync(new URL("../../app/page.js", import.meta.url), "utf8");
const captcha = readFileSync(new URL("../../components/TurnstileCaptcha.jsx", import.meta.url), "utf8");

test("Turnstile widget uses only a public site key and fails closed when configuration is missing", () => {
  assert.match(captcha, /NEXT_PUBLIC_TURNSTILE_SITE_KEY/);
  assert.match(captcha, /status === "missing"/);
  assert.match(captcha, /window\.turnstile\.render/);
  assert.match(captcha, /"expired-callback"/);
  assert.match(captcha, /"error-callback"/);
  assert.match(captcha, /window\.turnstile\.reset/);
  assert.doesNotMatch(captcha, /TURNSTILE_SECRET|SUPABASE_SERVICE_ROLE/);
});

test("sign-in, sign-up, and password reset pass the fresh CAPTCHA token to Supabase", () => {
  assert.match(page, /signUp\([\s\S]*?captchaToken:verifiedCaptchaToken/);
  assert.match(page, /signInWithPassword\([\s\S]*?captchaToken:verifiedCaptchaToken/);
  assert.match(page, /resetPasswordForEmail\([\s\S]*?captchaToken:verifiedCaptchaToken/);
  assert.match(page, /if\(!captchaToken\)\{setMessage/);
  assert.match(page, /<TurnstileCaptcha ref=\{captchaRef\} onToken=\{setCaptchaToken\}\s*\/>/);
  assert.match(page, /finally\s*\{\s*resetCaptcha\(\);/);
});

test("auth and workspace bootstrap requests have bounded wait times", () => {
  assert.ok(page.includes("withTimeout(supabase.auth.getSession(),12000"));
  assert.ok(page.includes("supabase.auth.getUser(persistedSession.access_token)"));
  assert.ok(page.includes("supabase.auth.signInWithPassword({email:cleanEmail,password,options:{captchaToken:verifiedCaptchaToken}}),15000"));
  assert.ok(page.includes("setWorkspaceError(error?.message||") && page.includes("setWorkspaceChecked(true)"));
});

test("dashboard bootstrap and secondary reads have bounded wait times", () => {
  assert.ok(page.includes("dashboardResults=await withTimeout("));
  assert.match(page, /טעינת נתוני לוח הבקרה נמשכה זמן רב מדי/);
  assert.match(page, /בדיקת מסמכי הרכב נמשכה זמן רב מדי/);
  assert.match(page, /rpc\("get_latest_trip_locations",\{p_fleet_id:current\.id\}\)/);
});
