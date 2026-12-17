import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page = readFileSync(new URL("../../app/page.js", import.meta.url), "utf8");

test("every Lucide component used by the home dashboard is imported", () => {
  const lucideImport = page.match(/import\s*\{([^}]+)\}\s*from\s*["']lucide-react["']/s);
  assert.ok(lucideImport, "home dashboard must declare its Lucide imports");
  const imported = new Set(lucideImport[1].split(",").map((name) => name.trim()).filter(Boolean));
  const localComponents = new Set(["Home", "TurnstileCaptcha"]);
  const used = new Set([...page.matchAll(/<([A-Z][A-Za-z0-9]*)\b/g)].map((match) => match[1]));
  const missing = [...used].filter((name) => !imported.has(name) && !localComponents.has(name));
  assert.deepEqual(missing, [], "dashboard JSX contains an unimported component");
});
