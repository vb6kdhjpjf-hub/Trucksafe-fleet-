#!/usr/bin/env bash
set -euo pipefail
command -v psql >/dev/null || { echo "psql is required" >&2; exit 1; }
psql -v ON_ERROR_STOP=1 -f .github/tests/daily-load-operation-replay-fixture.sql
