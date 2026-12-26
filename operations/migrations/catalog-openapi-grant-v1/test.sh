#!/usr/bin/env bash
# Run from the repository root against an isolated, socket-only PostgreSQL.
set -euo pipefail
export PGHOST="$(mktemp -d /tmp/eighti.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" -A trust >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
createdb re8ch_billing
export PGDATABASE=re8ch_billing
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
# Test only the privilege boundary without invoking the supplier function body.
{
 cat <<'SQL'
create role supabase_admin;
create role re8ch_catalog_owner;
create role mcp_catalog_runtime;
create role unrelated;
grant re8ch_catalog_owner to supabase_admin with inherit true, set false;
create schema bifurcate authorization re8ch_catalog_owner;
create schema bifurcate_api authorization re8ch_catalog_owner;
set role re8ch_catalog_owner;
grant usage on schema bifurcate,bifurcate_api to mcp_catalog_runtime;
create view bifurcate.active_mcp_catalog as select 1 as n;
grant select on bifurcate.active_mcp_catalog to mcp_catalog_runtime;
set check_function_bodies=off;
SQL
 sed -n '/^create or replace function bifurcate_api.active_openapi_operations/,/^revoke all on function bifurcate_api.active_openapi_operations/p' operations/migrations/catalog-openapi-v1/migration.sql
} | sql
batch="$PGHOST/grant.sql"
echo 'set session authorization supabase_admin;' > "$batch"
python3 -c "import yaml; print(next(yaml.safe_load_all(open('clusters/re8ch/catalog-openapi-grant.yaml')))['data']['migration.sql'])" >> "$batch"
privilege() { sql -Atc "select has_function_privilege('$1','bifurcate_api.active_openapi_operations(text)','EXECUTE')"; }
test "$(privilege mcp_catalog_runtime)" = f
sql -f "$batch"
sql -f "$batch"
test "$(privilege mcp_catalog_runtime)" = t
test "$(privilege unrelated)" = f
sql -c "alter function bifurcate_api.active_openapi_operations(text) security invoker"
if sql -f "$batch" 2>"$PGHOST/error"; then exit 1; fi
grep -q "unexpected Catalog authority" "$PGHOST/error"
