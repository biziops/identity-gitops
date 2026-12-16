#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
PGHOST="$(mktemp -d /tmp/biziops-harbor.XXXXXXXX)"
export PGHOST PGPORT=55491 PGUSER=postgres PGDATABASE=postgres
initdb -D "$PGHOST/db" -U postgres -A trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$PGHOST/db" -l "$PGHOST/log" -o "-c listen_addresses='' -k $PGHOST -p $PGPORT" -w start
trap 'pg_ctl -D "$PGHOST/db" -m fast -w stop && rm -rf "$PGHOST"' EXIT
psql -Xq -v ON_ERROR_STOP=1 -f sql/tests/104_identity_harbor_membership.sql
if [[ "${1:-}" == "--integration" ]]; then
  HARBOR_TEST_PRIVATE_CLUSTER=yes python3 -m pytest -q operations/harbor-delegation/test_dispatch.py
fi
