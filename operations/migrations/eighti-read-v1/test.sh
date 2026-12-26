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
\connect re8ch_billing
CREATE ROLE supabase_admin;
CREATE ROLE re8ch_catalog_owner;
CREATE ROLE eighti_owner;
CREATE ROLE eighti_runtime;
CREATE ROLE mcp_catalog_runtime;
GRANT eighti_runtime TO mcp_catalog_runtime;
GRANT re8ch_catalog_owner,eighti_owner TO supabase_admin WITH ADMIN TRUE, INHERIT FALSE, SET FALSE;
CREATE SCHEMA eighti AUTHORIZATION eighti_owner;
SET ROLE eighti_owner;
CREATE TABLE eighti.operations(operation_id text PRIMARY KEY);
GRANT USAGE ON SCHEMA eighti TO eighti_runtime;
RESET ROLE;
CREATE SCHEMA bifurcate_api AUTHORIZATION supabase_admin;
GRANT USAGE ON SCHEMA bifurcate_api TO re8ch_catalog_owner;
CREATE TABLE bifurcate_api.live(tenant text,owner_org_ref text,binding_ref text,tool_ref text,audience text,scopes jsonb,revision_ref text,method text,path text);
ALTER TABLE bifurcate_api.live OWNER TO re8ch_catalog_owner;
CREATE FUNCTION bifurcate_api.active_openapi_operations(org text) RETURNS SETOF bifurcate_api.live LANGUAGE sql AS 'SELECT * FROM bifurcate_api.live WHERE tenant=org';
ALTER FUNCTION bifurcate_api.active_openapi_operations(text) OWNER TO re8ch_catalog_owner;
REVOKE EXECUTE ON FUNCTION bifurcate_api.active_openapi_operations(text) FROM PUBLIC;
SET SESSION AUTHORIZATION supabase_admin;
SQL
{
 echo 'SET SESSION AUTHORIZATION supabase_admin;'
 python3 -c "import runpy;print(runpy.run_path('operations/migrations/eighti-read-v1/release.py')['render']())"
 cat <<'SQL'
RESET SESSION AUTHORIZATION;
INSERT INTO bifurcate_api.live VALUES
('8iops','8iops','1','tool://8iops/agent-directory','https://eighti.service.re8ch.com','["agents.read"]','a','get','/v1/agents'),
('8iops','8iops','2','tool://8iops/tool-catalog','https://eighti.service.re8ch.com','["catalog.read"]','b','get','/v1/catalog'),
('8iops','8iops','3','tool://8iops/tool-catalog','https://eighti.service.re8ch.com','["agents.read"]','c','get','/v1/catalog'),
('other','8iops','4','tool://8iops/tool-catalog','https://eighti.service.re8ch.com','["catalog.read"]','d','get','/v1/catalog');
SET ROLE mcp_catalog_runtime;
DO $$ BEGIN ASSERT (SELECT count(*)=2 FROM eighti.active_read_grants); END $$;
RESET ROLE;
DELETE FROM bifurcate_api.live WHERE binding_ref IN ('1','2');
SET ROLE mcp_catalog_runtime;
DO $$ BEGIN ASSERT NOT EXISTS(SELECT FROM eighti.active_read_grants); END $$;
SQL
} | sql -d re8ch_billing
