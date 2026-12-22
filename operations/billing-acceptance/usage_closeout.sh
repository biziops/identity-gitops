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
psql -Xq -v ON_ERROR_STOP=1 \
  -c 'create role payment_pgrst; create role payment_app_ro; create role payment_app_rw;
      create role authenticated; create role anon; create schema payment;' \
  -f postgres/billing.sql -f sql/122_payment_software_checkout.sql \
  -f sql/124_payment_usage_closeout.sql -f sql/tests/124_payment_usage_closeout.sql
