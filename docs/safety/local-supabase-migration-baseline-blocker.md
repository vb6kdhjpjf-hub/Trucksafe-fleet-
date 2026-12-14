# Local Supabase migration baseline — historical blocker resolved for disposable CI

Last reviewed: 6 December 2026.

## Historical issue

On 23 November 2026, a fresh local Supabase stack could not replay the tracked migrations because the repository migration directory assumed a pre-existing core schema that was not created by the tracked migration chain. The dedicated Test project's hosted migration history also differed from the branch's migration files. The original investigation correctly prohibited synthesizing a baseline or repairing hosted migration history as a shortcut.

## Current verified local-only resolution

The candidate now has a repository-pinned Supabase CLI (supabase devDependency 3.3.0), a checked-in supabase/config.toml with the local-only project identifier `trucksafe-fleet-local`, and a GitHub Actions workflow that refuses to run if a linked `.supabase/project-ref` exists. The workflow verifies a schema-only baseline ZIP by SHA-256, rejects top-level COPY/INSERT data statements, restores that baseline into a disposable local PostgreSQL/Supabase stack, replays exactly 72 tracked migrations, checks the resulting migration history/schema, and tears down the local stack.

This complete local replay and the persisted Chromium trip lifecycle passed in [run 47645874787](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/47645874787). The workflow uses local credentials only and does not connect to the hosted Test or Production database.

## Boundaries that remain

- This resolves the local disposable-CI baseline blocker only. It does not reconcile the hosted Test or Production migration ledgers.
- Do not run `supabase db push`, restore the schema baseline to any hosted project, repair hosted migration history, or replay the complete candidate migration directory against Production.
- The Production project remains untouched. Any Production rollout requires a separate live-catalog comparison, provenance reconciliation, reviewed migration units, backup/PITR point, preflight data checks, rollback/forward-fix plan, and explicit approval.
- Keep local-only project reference and workflow checks. Do not introduce a linked hosted project reference into the CI job.

**Status: local CI baseline resolved; hosted Test/Production migration provenance remains a separate open release gate.**
