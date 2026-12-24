import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page = readFileSync(new URL("../../app/page.js", import.meta.url), "utf8");
const captcha = readFileSync(new URL("../../components/TurnstileCaptcha.jsx", import.meta.url), "utf8");

test("Turnstile widget uses only a public site key, reports loader failures, and fails closed", () => {
  assert.match(captcha, /NEXT_PUBLIC_TURNSTILE_SITE_KEY/);
  assert.match(captcha, /status === "missing"/);
  assert.match(captcha, /window\.turnstile\.render/);
  assert.match(captcha, /"expired-callback"/);
  assert.match(captcha, /"error-callback"/);
  assert.match(captcha, /script-timeout/);
  assert.match(captcha, /setErrorCode\(String\(code\)\)/);
  assert.match(captcha, /Turnstile: \{errorCode\}/);
  assert.match(captcha, /function retry\(\)/);
  assert.match(captcha, /onClick=\{retry\}/);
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
