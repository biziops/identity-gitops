#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
pg="$("${PG_CONFIG:-pg_config}" --bindir)"
tmp=$(mktemp -d /tmp/workload-test.XXXXXXXX)
trap '"$pg/pg_ctl" -D "$tmp/db" -m fast -w stop >/dev/null; rm -rf "$tmp"' EXIT
"$pg/initdb" -D "$tmp/db" -E UTF8 --no-locale --auth-local=trust --auth-host=reject -U postgres >/dev/null
"$pg/pg_ctl" -D "$tmp/db" -l "$tmp/server.log" -o "-k $tmp -c listen_addresses=''" -w start >/dev/null
env -i "$pg/psql" -h "$tmp" -U postgres -d postgres -Xq -v ON_ERROR_STOP=1 -f test.sql
