#!/usr/bin/env bash
# Run from the repository root against an isolated, socket-only PostgreSQL.
set -euo pipefail
export PGHOST="$(mktemp -d /tmp/eighti.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" -A trust >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
sql <<'SQL'
CREATE DATABASE re8ch_billing;
CREATE ROLE supabase_admin LOGIN;
CREATE ROLE eighti_owner;
CREATE ROLE eighti_runtime;
CREATE ROLE mcp_catalog_runtime NOINHERIT;
GRANT eighti_runtime TO mcp_catalog_runtime WITH INHERIT TRUE;
GRANT eighti_owner TO supabase_admin WITH ADMIN TRUE, INHERIT FALSE, SET FALSE;
\connect re8ch_billing
CREATE SCHEMA eighti AUTHORIZATION eighti_owner;
SET ROLE eighti_owner;
CREATE TABLE eighti.inbox_messages(id text);
CREATE TABLE eighti.node_tasks(id text);
GRANT USAGE ON SCHEMA eighti TO eighti_runtime;
GRANT SELECT,INSERT ON ALL TABLES IN SCHEMA eighti TO eighti_runtime;
SQL
python3 -c "import runpy;print(runpy.run_path('operations/migrations/eighti-hive-v2/release.py')['render']())" > "$PGHOST/run.sql"
sql -U supabase_admin -f "$PGHOST/run.sql"
sql -d re8ch_billing <<'SQL'
SET ROLE mcp_catalog_runtime;
BEGIN;
INSERT INTO eighti.inbox_messages VALUES ('a','A2A','source');
INSERT INTO eighti.node_tasks VALUES ('b','Plugin');
ROLLBACK;
SQL
