#!/usr/bin/env bash
# Run from the repository root against an isolated, socket-only PostgreSQL.
set -euo pipefail
export PGHOST="$(mktemp -d /tmp/siren.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" -A trust >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
{
  echo 'create role re8ch_billing_owner; grant create on database postgres to re8ch_billing_owner; set role re8ch_billing_owner; create schema billing;
    create table billing.accounts(id uuid primary key default gen_random_uuid(),owner_kind text,owner_ref text,unit text);'
  sed -n '/^create table billing.services (/,/^);/p' sql/055_billing*
  sed -n '/^create table billing.service_resources (/,/^);/p' sql/059_billing*
  sed -n '/^create schema bifurcate_metering;/,/^);/p' sql/077_bifurcate*
  sed -n '/^create function bifurcate_metering.check_service_binding/,/^create trigger check_service_quota/{ /^create trigger check_service_quota/!p; }' sql/087_service*
  sed -n '/^create function billing.service_interfaces_valid/,/^create function payment_api/{ /^create function payment_api/!p; }' sql/109_billing*
} | sql
register=sql/110_billing_siren_observer.sql
rate=operations/migrations/siren-observer-v1/tariff.sql
sql -f "$register" -f "$register"
sql -c "insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','siren-observer','CREDITS')"
if sql -f "$rate" 2>"$PGHOST/error"; then exit 1; fi
grep 'no rows' "$PGHOST/error"
sql -c "update billing.services set owner_tenant_ref='other'"
if sql -f "$register" 2>"$PGHOST/error"; then exit 1; fi
grep 'registration conflict' "$PGHOST/error"
sql -c "update billing.services set owner_tenant_ref='siren-observer',lifecycle='published',provider_healthy=true;
insert into billing.service_resources(service_ref,provider_kind,provider_ref,resource_class,healthy,verified_at)
select service_ref,'bifurcate','fixture','fixture',true,now() from billing.services"
sql -f "$rate" -f "$rate"
test "$(sql -Atc 'select count(*) from bifurcate_metering.models where price_atoms=1 and bundle_quantity=1')" = 1
