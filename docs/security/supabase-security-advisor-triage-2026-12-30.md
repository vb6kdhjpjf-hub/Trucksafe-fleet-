# Supabase security-advisor triage — 30 December 2026

**Status:** Read-only security review; no database changes  
**Environment:** TruckSafe Supabase Test  
**Purpose:** Separate actionable exposure from intentional RLS and SECURITY DEFINER patterns before enterprise rollout.

## Executive summary

The Supabase Security Advisor currently reports:

- 6 INFO findings: RLS enabled with no policies.
- 44 WARN findings: authenticated users can execute SECURITY DEFINER functions.
- 1 WARN: leaked-password protection is disabled.

The 6 no-policy findings are not currently direct table-access exposures: inspection confirms that `anon` and `authenticated` have no direct SELECT/INSERT/UPDATE/DELETE privileges on the six flagged tables. The three public-schema tables have no direct table privileges for either role; the three private-schema tables also have no direct table privileges. The private schema is not usable by anon; authenticated has schema USAGE but still has no table privileges. Do not add permissive RLS policies just to silence the INFO notices.

All 44 authenticated-executable public SECURITY DEFINER functions inspected have:
- a fixed `search_path` configuration;
- an `auth.uid()` reference;
- a fleet membership/role guard reference;
- no anon EXECUTE privilege.

This is a strong structural baseline, but it is not a substitute for function-by-function authorization and business-logic review. The advisor warning is expected for RPCs that intentionally encapsulate writes after direct table writes have been restricted. Do not revoke EXECUTE globally: doing so would break required application workflows. Review each RPC's exact allowed roles, target-row fleet scoping, validation, idempotency, and audit behavior before changing grants.

## 1. Six RLS-without-policy findings

| Table | Schema | Direct anon/authenticated table grants | Assessment |
|---|---|---|---|
| `create_request_idempotency` | private | None | Private internal table; no direct client access |
| `customer_write_idempotency` | private | None | Private internal table; no direct client access |
| `file_scan_jobs` | private | None | Worker/service-role access only; no direct client access |
| `enterprise_import_staging` | public | None | RLS enabled; no direct client access |
| `shipment_customer_request_bindings` | public | None | RLS enabled and forced; no direct client access |
| `work_order_request_bindings` | public | None | RLS enabled and forced; no direct client access |

Recommendation: retain the current restrictive posture. Add a policy only if a real user-facing access path is intentionally introduced, and accompany it with explicit grants and cross-fleet tests. The INFO findings are not a reason to expose internal tables.

## 2. SECURITY DEFINER function warning

Read-only catalog inspection found 44 public SECURITY DEFINER functions executable by `authenticated`. All 44 had a fixed search path, an `auth.uid()` reference and a fleet membership/role guard reference. None were executable by `anon`.

Recommendation:
- Keep required RPCs callable only where the application needs them.
- Preserve explicit fleet/role checks and fully qualified object references.
- Review function-specific role allowlists and row ownership checks, especially financial, compliance, document, shipment and operational RPCs.
- Keep helper functions in non-exposed schemas and revoke client EXECUTE where not needed.
- Add automated catalog assertions for fixed search_path, no anon EXECUTE, and required auth/fleet guards.
- Do not blanket-revoke authenticated EXECUTE.

## 3. Actionable data-retention risk: direct driver/vehicle DELETE

The current Test catalog still grants authenticated DELETE on `public.drivers` and `public.vehicles`, and both tables have manager DELETE RLS policies. Vehicle deletion can cascade into dependent maintenance/equipment history. Driver deletion can affect historical operational associations.

The proposed least-privilege fix is already prepared in draft PR #105: revoke direct DELETE table privileges from authenticated while retaining SELECT/INSERT/UPDATE and service-role/database-owner maintenance access. The PR includes a disposable PostgreSQL regression test. It has not been merged and its migration has not been applied to hosted Test or Production.

This is a confirmed current Test exposure for authorized manager accounts, not merely an advisor warning. Keep PR #105 gated until reviewed and explicitly approved for merge/application. Do not remove RLS policies as a substitute; the table privilege is the direct SQL gate.

## 4. Other reviewed operational tables

- `daily_work_plans`: authenticated has SELECT only; RLS scopes managers/dispatchers/safety managers and assigned drivers.
- `trips`: authenticated table privileges include writes, but there are no client write policies in the inspected policy set; direct RLS writes therefore remain denied. Use the authorized operational RPCs.
- `trailers`: authenticated has SELECT only; manager INSERT/UPDATE policies; no DELETE policy.
- `fleet_compliance_documents`: authenticated has SELECT/INSERT/UPDATE, no DELETE grant. RLS restricts reads and writes to compliance reviewers / assigned drivers as defined by policy. A separate active-trip revocation lifecycle gap is documented in PR #107.

## 5. Leaked-password protection

The advisor reports leaked-password protection is disabled. This is an authentication hardening setting, not a table policy issue. Enable it through the Supabase Auth security settings after confirming the expected user sign-in/reset experience and rollout plan. Do not change Production settings as part of this Test review.

## 6. Validation and boundaries

- Read-only catalog and advisor queries were run against Supabase Test on 30 December 2026.
- No data, grants, policies, functions, triggers, migrations, or settings were changed.
- No hosted Test or Production migration was applied.
- No Production deployment or paid infrastructure was provisioned.
- PR #105 and PR #107 remain separate draft workstreams.

## 7. Next security gates

1. Review and authorize the PR #105 driver/vehicle DELETE restriction.
2. Implement and test the active-trip compliance revocation guard from PR #107.
3. Add catalog-level CI assertions for public SECURITY DEFINER functions and sensitive table grants.
4. Review each business RPC's actual function body, allowed role set, and cross-fleet behavior.
5. Enable leaked-password protection in Test after a controlled authentication smoke plan; handle Production separately.
6. Re-run Supabase Security Advisor and verify that no new exposure is introduced.

## Read-only advisor recheck (30 December 2026)

The current Supabase Test `get_issues` security check completed successfully and still reports the same three categories:
- `authenticated_security_definer_function_executable`: 44 public SECURITY DEFINER RPCs callable by authenticated users.
- `rls_enabled_no_policy`: 6 tables with RLS enabled and no policies.
- `auth_leaked_password_protection`: warning remains present.

This is consistent with the previous catalog review: the RPC warning is not by itself proof of a vulnerability; each function must be checked for caller identity, fleet authorization, pinned search_path, and least-privilege grants. The six no-policy tables must remain inaccessible through direct grants/RLS, rather than receiving permissive policies merely to silence the linter. Leaked-password protection remains a separate Auth hardening item and has not been changed.

The latest performance advisor check completed with 50 unindexed-FK notices and 47 unused-index notices. These are investigation candidates, not automatic migration instructions: index additions/removals require representative query plans, workload/selectivity and write-amplification review. No index changes were made.

No hosted database, Auth setting, function, policy, grant, trigger, data, or migration was modified during this recheck.
