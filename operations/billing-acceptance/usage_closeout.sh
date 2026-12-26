#!/usr/bin/env bash
# Disposable database only. No connection to a deployed payment service.
set -euo pipefail
cd "$(dirname "$0")/../.."
unset PGOPTIONS PGSERVICE PGHOSTADDR
export PGDATABASE=postgres PGUSER=postgres
PGHOST=$(mktemp -d /tmp/usage-closeout.XXXXXXXX)
export PGHOST
initdb -D "$PGHOST/db" -U postgres -A trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start >/dev/null
trap 'pg_ctl -D "$PGHOST/db" -m fast stop >/dev/null && rm -rf "$PGHOST"' EXIT
sql(){ psql -Xq -v ON_ERROR_STOP=1 "$@"; }
sql -c 'create role payment_pgrst; create role payment_app_ro; create role payment_app_rw;
        create role authenticated; create role anon;' \
    -f postgres/billing.sql -f sql/124_payment_usage_closeout.sql -f sql/126_siren_consumer_quota.sql -f sql/128_siren_usage_export.sql -f sql/133_siren_quota_proof.sql -f sql/tests/124_payment_usage_closeout.sql
createdb sandbox_payments
sql -d sandbox_payments -c 'create schema payment; create schema payment_api;' -f sql/122_payment_software_checkout.sql
export PGSERVICEFILE="$PGHOST/services" BILLING_SANDBOX_SERVICE=meter PAYMENT_SANDBOX_SERVICE=checkout
printf '[meter]\ndbname=postgres\n[checkout]\ndbname=sandbox_payments\n' > "$PGSERVICEFILE"
for quota in $(sql -Atc 'select quota_id from bifurcate_metering.siren_sandbox_export'); do
  operations/billing-acceptance/import_usage_sandbox.sh "$quota"
  operations/billing-acceptance/import_usage_sandbox.sh "$quota"
done
[[ $(sql -d sandbox_payments -Atc 'select count(*) from payment.software_sandbox_bills') == 2 ]]

# Feed only the private production export to an independent disposable database.
createdb usage_payments
sql -d usage_payments -c 'create schema payment; create schema payment_api;' \
  -f sql/123_software_access.sql -f sql/125_siren_contract_approval.sql -f sql/129_siren_usage_import.sql \
  -f sql/130_siren_paypal_offer.sql -f sql/131_siren_usage_receipts.sql -f sql/132_siren_quota_access.sql \
  -f sql/134_siren_provider_config.sql -f sql/tests/134_siren_provider_config.sql
sql -Atc "select payment_api.export_siren_usage(quota_id,provider,merchant) from bifurcate_metering.software_usage_terms where tenant in ('buyer-6','buyer-7')" |
  sql -d usage_payments -c 'create table fixture(payload jsonb); copy fixture from stdin;' -f sql/tests/129_siren_usage_import.sql

sql -Atc "select payload from fixture_active_quota" |
  sql -d usage_payments -c 'create table fixture_proof(payload jsonb); copy fixture_proof from stdin;' -f sql/tests/132_siren_quota_access.sql
