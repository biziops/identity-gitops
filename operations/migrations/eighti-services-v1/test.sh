#!/usr/bin/env bash
# Run from the repository root against an isolated, socket-only PostgreSQL.
set -euo pipefail
export PGHOST="$(mktemp -d /tmp/eighti.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" -A trust >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
{
  echo 'create role re8ch_billing_owner; grant create on database postgres to re8ch_billing_owner; set role re8ch_billing_owner; create schema billing;
    create table billing.accounts(id uuid primary key default gen_random_uuid(),owner_kind text,owner_ref text,unit text);'
  sed -n '/^create table billing.services (/,/^);/p' sql/055_billing*
  sed -n '/^create table billing.price_versions (/,/^);/p; /^create table billing.price_components (/,/^);/p' sql/055_billing*
  echo "create table billing.purchase_rates(currency text,credits_numerator int,minor_denominator int,effective_at timestamptz);
        insert into billing.purchase_rates values ('CNY',2,1,now());"
} | sql
register=sql/111_billing_eighti_services.sql
rate=operations/migrations/eighti-services-v1/tariff.sql
reject() {
  if sql -f "$1" 2>"$PGHOST/error"; then exit 1; fi
  grep -q "$2" "$PGHOST/error"
}
batch="$PGHOST/installer.sql"
python3 -c "import runpy;print(runpy.run_path('operations/migrations/eighti-services-v1/release.py')['render']())" > "$batch"
sql -c "create schema payment_api authorization re8ch_billing_owner; create role payment_app_rw;
 set role re8ch_billing_owner; create function billing.tenant_can_manage(text,text[]) returns boolean language sql as 'select false';"
reject "$batch" 'one minor unit'
test "$(sql -Atc 'select count(*) from billing.services')" = 0
sql -c 'update billing.purchase_rates set credits_numerator=1'
sql -f "$batch" -f "$batch"
test "$(sql -Atc "select count(*) from billing.services where lifecycle='paused' and not provider_healthy")" = 2
sql -c 'alter table billing.services add column interface_source text'
reject "$batch" 'partial or incompatible'
sql -c 'alter table billing.services drop column interface_source'
sql -f sql/109_billing_service_interfaces.sql -f "$batch"
sql -c 'truncate billing.services cascade'
sql -f "$batch" -f "$batch"
test "$(sql -Atc "select count(*) from billing.services where jsonb_array_length(interfaces)=1")" = 2
sql -c 'truncate billing.services cascade; update billing.purchase_rates set credits_numerator=2'
sql -c "insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode)
values('8iops/tool-catalog.v1','re8ch','platform','unrelated','keep','metered')"
reject "$batch" "partial 8i installation"
reject "$register" 'registration conflict'
test "$(sql -Atc "select owner_tenant_ref from billing.services")" = re8ch
sql -c "delete from billing.services where endpoint_ref='keep'"
sql -f "$register" -f "$register"
test "$(sql -Atc "select count(*) from billing.services where lifecycle='paused' and not provider_healthy and owner_tenant_ref='8iops'")" = 2
reject "$rate" 'one minor unit'
sql -c 'update billing.purchase_rates set credits_numerator=1'
sql -f "$rate" -f "$rate"
test "$(sql -Atc "select count(*) from billing.price_components where amount_minor=1 and bundle_quantity=1 and meter_code='successful_calls'")" = 2
sql -c "insert into billing.price_versions(service_ref,source_ref) values ('8iops/tool-catalog.v1','other')"
reject "$rate" 'tariff conflict'
