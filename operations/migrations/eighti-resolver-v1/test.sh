#!/usr/bin/env bash
set -euo pipefail
unset PGUSER PGSERVICE PGOPTIONS PGPASSWORD
export PGHOST="$(mktemp -d /tmp/eighti.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" --no-locale -E UTF8 --auth-local=trust --auth-host=reject >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
sql -c 'create database re8ch_identity' -c 'create database re8ch_billing'
sql -d re8ch_identity <<'SQL'
create schema core; create schema auth;
create table core.organizations(tenant_ref text,status text,kind text);
create table core.organization_members(user_id uuid,tenant_ref text,role text,status text);
create table core.user_active_organizations(user_id uuid,tenant_ref text);
create table auth.users(id uuid,deleted_at timestamptz,banned_until timestamptz);
insert into auth.users values(gen_random_uuid(),null,null);
insert into core.organizations values('8iops','active','enterprise');
insert into core.organization_members select id,'8iops','admin','active' from auth.users;
SQL
export PGDATABASE=re8ch_billing
python3 - "$PGHOST" <<'PY'
import runpy,sys,yaml,pathlib
root=pathlib.Path(sys.argv[1])
path=pathlib.Path('operations/releases/legacy-installation/inputs/billing-runtime-authority-migrations.yaml')
authority,=[d['data']['migration.sql'] for d in yaml.safe_load_all(path.read_text()) if 'bifurcate.tool_publications' in d.get('data',{}).get('migration.sql','')]
(root/'authority.sql').write_text(authority)
(root/'stage.sql').write_text(runpy.run_path('operations/migrations/eighti-resolver-v1/release.py')['render']())
PY
sql <<'SQL'
create role re8ch_billing_owner; create role re8ch_billing_migrator;
create role re8ch_catalog_migrator; create role billing_commerce_runtime;
grant re8ch_billing_owner to re8ch_billing_migrator;
alter database re8ch_billing owner to re8ch_billing_owner;
create extension pgcrypto;
SQL
sql -f "$PGHOST/authority.sql" -f operations/migrations/catalog-publication-v1/migration.sql
{
  echo 'set role re8ch_billing_owner;create schema billing;'
  sed -n '/^create table billing.services (/,/^);/p' sql/055_billing*
  sed -n '/^create table billing.service_resources (/,/^);/p' sql/059_billing*
} | sql
sql -c "insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode,lifecycle) values('8iops/agent-runtime.v1','8iops','software','Agents','https://eighti.service.re8ch.com/v1/agents','metered','paused')"
reject() { if sql -f "$PGHOST/stage.sql" 2>"$PGHOST/error"; then exit 1; fi; }
reject
sql -d re8ch_identity -c "insert into core.user_active_organizations select id,'8iops' from auth.users"
reject
test "$(sql -Atc 'select count(*) from billing.service_resources')" = 0
sql -c "insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode,lifecycle) values('8iops/tool-catalog.v1','8iops','software','Tools','https://eighti.service.re8ch.com/v1/catalog','metered','paused')"
sql -f "$PGHOST/stage.sql" -f "$PGHOST/stage.sql"
test "$(sql -Atc "select count(distinct service_binding_ref) from bifurcate.tool_bindings where state='pending'")" = 2
test "$(sql -Atc 'select count(*) from billing.service_resources where not healthy and verified_at is null')" = 2
test "$(sql -Atc "select count(*) from bifurcate.tool_audiences where state='pending_approval'")" = 2
# The Commerce submission RPC accepts a single lowercase slug beneath the organization.
test "$(sql -Atc "select count(distinct service_instance_ref) from bifurcate.tool_bindings where service_instance_ref ~ '^service://8iops/[a-z][a-z0-9-]{0,127}$'")" = 2
