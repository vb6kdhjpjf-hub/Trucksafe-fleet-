import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

const workflow = await readFile(".github/workflows/product-branch-tests.yml", "utf8");

test("product branch CI runs without production or database credentials", () => {
  assert.match(workflow, /product\/profit-os-blueprint-2026-12/);
  assert.match(workflow, /feature\/enterprise-business-core-design-2026-12/);
  assert.match(workflow, /feature\/multi-customer-route-foundation-2026-12/);
  assert.match(workflow, /feature\/trip-cost-allocation-profit-foundation-2026-12/);
  assert.match(workflow, /feature\/customer-pricing-profit-foundation-2026-12/);
  const pullRequestBranches = workflow.split("  pull_request:")[1].split("permissions:")[0];
  assert.match(pullRequestBranches, /feature\/customer-pricing-profit-foundation-2026-12/);
  assert.match(workflow, /npm ci --no-audit --no-fund/);
  assert.match(workflow, /npm audit --omit=dev --audit-level=high/);
  assert.match(workflow, /npm run test:ci/);
  assert.match(workflow, /permissions:\s+contents: read/);
  assert.doesNotMatch(workflow, /SUPABASE_.*KEY|DATABASE_URL|VERCEL_TOKEN|service.role/i);
  assert.doesNotMatch(workflow, /vercel deploy|supabase db push|apply_migration/i);
});
