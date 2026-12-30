#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
export PGHOST="$tmp" PGDATABASE=postgres PGUSER=postgres PGPORT=55491
export TEST_KEY="$tmp/key" TEST_CERT="$tmp/cert"
initdb -D "$tmp/db" -U postgres -A trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$tmp/db" -l "$tmp/log" -o "-c listen_addresses='' -k $tmp -p $PGPORT" -w start
trap 'pg_ctl -D "$tmp/db" -m fast -w stop && rm -rf "$tmp"' EXIT
psql -Xq -v ON_ERROR_STOP=1 -c 'create role anon; create role authenticated; create role biziops_linker' -f ../../postgres/global_identity.sql
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TEST_KEY" -out "$TEST_CERT" -days 1 -subj /CN=localhost 2>/dev/null
node link.chrome.mjs
