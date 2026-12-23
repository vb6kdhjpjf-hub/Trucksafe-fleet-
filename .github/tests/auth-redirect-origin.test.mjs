import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page = readFileSync(new URL("../../app/page.js", import.meta.url), "utf8");

test("signup verification returns to the active app origin", () => {
  assert.match(
    page,
    /emailRedirectTo:\s*window\.location\.origin\s*\+\s*["']\/["']/,
    "Signup verification must use the active origin rather than a hard-coded deployment URL."
  );
  assert.doesNotMatch(
    page,
    /emailRedirectTo:\s*["']https:\/\/trucksafe-fleet-v1\.vercel\.app\//,
    "Signup verification must not be pinned to an old deployment hostname."
  );
});

test("password recovery returns to the active app origin", () => {
  assert.match(
    page,
    /resetPasswordForEmail\([\s\S]*?redirectTo:\s*window\.location\.origin\s*\+\s*["']\/\?reset=1["']/,
    "Password recovery must return to the active origin."
  );
});
