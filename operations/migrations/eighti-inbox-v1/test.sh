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
CREATE DATABASE re8ch_identity;
CREATE ROLE supabase_admin LOGIN;
CREATE ROLE eighti_owner;
CREATE ROLE eighti_runtime;
CREATE ROLE mcp_catalog_runtime NOINHERIT;
GRANT eighti_runtime TO mcp_catalog_runtime WITH INHERIT TRUE;
GRANT eighti_owner TO supabase_admin WITH ADMIN TRUE, INHERIT FALSE, SET FALSE;
\connect re8ch_billing
CREATE SCHEMA eighti AUTHORIZATION eighti_owner;
GRANT USAGE ON SCHEMA eighti TO eighti_runtime;
\connect re8ch_identity
CREATE SCHEMA core AUTHORIZATION supabase_admin;
CREATE SCHEMA auth AUTHORIZATION supabase_admin;
SET ROLE supabase_admin;
CREATE TABLE core.managed_admin_agent_targets(user_id uuid,email text,runtime_uid uuid,provider_sandbox_id text);
CREATE TABLE core.organization_members(user_id uuid,tenant_ref text,status text);
CREATE TABLE core.organizations(tenant_ref text,status text);
CREATE TABLE auth.users(id uuid,email text,deleted_at timestamptz,banned_until timestamptz);
SQL
sed -n '19,29p' sql/073_identity_managed_admin_agent_authorization.sql | sql -d re8ch_identity
sql -d re8ch_identity <<'SQL'
INSERT INTO core.organizations VALUES ('re8ch','active');
INSERT INTO auth.users SELECT user_id,email,NULL,NULL FROM core.managed_admin_agent_targets;
INSERT INTO core.organization_members SELECT id,'re8ch','active' FROM auth.users;
UPDATE core.organization_members SET status='inactive' WHERE user_id=(SELECT id FROM auth.users WHERE email='eclipse@re8ch.com');
SQL
python3 -c "import runpy;print(runpy.run_path('operations/migrations/eighti-inbox-v1/release.py')['render']())" > "$PGHOST/run.sql"
if sql -U supabase_admin -f "$PGHOST/run.sql" 2>/dev/null; then exit 1; fi
sql -d re8ch_identity -c "UPDATE core.organization_members SET status='active'"
sql -U supabase_admin -f "$PGHOST/run.sql"
if sql -U supabase_admin -f "$PGHOST/run.sql" 2>/dev/null; then exit 1; fi
sql -d re8ch_billing <<'SQL'
SET ROLE mcp_catalog_runtime;
DO $$
BEGIN
 ASSERT (SELECT count(*)=10 AND bool_and(expires_at BETWEEN now()+interval '167 hours' AND now()+interval '168 hours') FROM eighti.inbox_routes);
 ASSERT (SELECT count(*)=2 AND bool_and(r.agent_ref IN ('centurion-aurora','centurion-eclipse') AND
 s.agent_ref IN ('centurion-aurora','centurion-eclipse') AND s.recipient<>r.recipient AND g.expires_at=r.expires_at)
 FROM eighti.inbox_grants g JOIN eighti.inbox_routes r USING(tenant,route_ref)
 JOIN eighti.inbox_routes s ON s.recipient=g.sender);
 ASSERT NOT EXISTS(SELECT FROM eighti.inbox_messages);
 ASSERT NOT has_column_privilege('eighti.inbox_messages','body','UPDATE');
END $$;
SQL
# The peer grant migration must preserve the existing trial and reject stale identities.
source operations/migrations/eighti-peer-v1/test.sh
source operations/migrations/eighti-renew-v1/test.sh
source operations/migrations/eighti-mesh-v1/test.sh
