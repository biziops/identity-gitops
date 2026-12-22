#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
export PGHOST="$tmp" PGPORT=55623 PGUSER=postgres PGDATABASE=re8ch_billing
initdb -D "$tmp/db" -U postgres -A trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$tmp/db" -l "$tmp/log" -o "-c listen_addresses='' -k $tmp -p $PGPORT" -w start
trap 'pg_ctl -D "$tmp/db" -m fast -w stop && rm -rf "$tmp"' EXIT
createdb re8ch_billing
{
cat <<'SQL'
create role supabase_admin;
create role re8ch_billing_owner;
grant re8ch_billing_owner to supabase_admin;
create role payment_app_rw;
create role dbrole_readonly;
create role dbrole_offline;
create schema billing authorization re8ch_billing_owner;
create schema payment_api authorization re8ch_billing_owner;
grant usage on schema payment_api to payment_app_rw,dbrole_readonly;
set role re8ch_billing_owner;
SQL
sed -n '/^create table billing.services (/,/^);/p;/^create table billing.price_versions (/,/^);/p;/^create table billing.price_components (/,/^);/p' sql/055_billing_marketplace_omni_ledger.sql
sed -n '/^create table billing.service_resources (/,/^);/p' sql/059_billing_catalog_marketplace.sql
echo 'reset role;'
sed -n '/^create or replace function billing.tenant_can_manage(/,/^returns boolean/p;/^create or replace function payment_api.billing_service_publish_price(/,/^end \$\$;/p' sql/055_billing_marketplace_omni_ledger.sql
sed -n '/^create or replace function payment_api.billing_service_publish(/,/^end \$\$;/p' sql/059_billing_catalog_marketplace.sql
echo 'set role supabase_admin;'
cat sql/120_billing_free_software.sql
echo 'reset role;'
cat operations/migrations/catalog-free-v1/test.sql
} | psql -Xq -v ON_ERROR_STOP=1
