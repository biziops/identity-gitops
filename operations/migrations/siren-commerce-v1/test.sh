#!/usr/bin/env bash
# Private Unix sockets only. No host credentials or service file.
set -euo pipefail
cd "$(dirname "$0")/../../.."
release=operations/migrations/siren-commerce-v1/release.py
unset PGHOSTADDR PGSERVICE PGOPTIONS PGPASSWORD
export PGDATABASE=postgres PGUSER=postgres
sql(){ psql -Xq -v ON_ERROR_STOP=1 "$@"; }
rehearse() (
  payment=$1
  PGHOST=$(mktemp -d /tmp/siren-release.XXXXXXXX)
  export PGHOST PGPASSFILE="$PGHOST/no-password-file"
  initdb -D "$PGHOST/db" -U postgres -A trust --no-locale -E UTF8 >/dev/null
  pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start >/dev/null
  trap 'pg_ctl -D "$PGHOST/db" -m fast stop >/dev/null && rm -rf "$PGHOST"' EXIT
  sql -c 'create role supabase_admin createrole; create role authenticated; create role anon;
    create role fixture_rw login noinherit; create role fixture_ro login noinherit;'
  createdb -O supabase_admin re8ch_billing
  if [[ $payment != re8ch_billing ]]; then createdb -O supabase_admin "$payment"; fi
  sql -d re8ch_billing -c 'set role supabase_admin' -f postgres/billing.sql
  sql -d "$payment" -f sql/021_re8ch_payment_registry.sql -c '
    alter schema payment owner to supabase_admin;
    alter schema payment_api owner to supabase_admin;
    grant payment_pgrst to fixture_rw;
    grant payment_app_ro to fixture_ro;'
  sql -d re8ch_billing -c 'grant usage on schema payment_api to payment_app_ro,payment_app_rw'
  proposal=installations/siren-commerce-v1
  python3 -c 'import sys,yaml;print(next(yaml.safe_load_all(open(sys.argv[1])))["data"]["preflight.sql"])' \
    "$proposal/preflight.yaml" > "$PGHOST/preflight.sql"
  preflight(){
    PGOPTIONS='-c default_transaction_read_only=on' sql -At -d re8ch_billing \
      -c 'set role supabase_admin' -f "$PGHOST/preflight.sql" > "$PGHOST/facts" || exit 1
    python3 "$proposal/verify.py" --rw fixture_rw --ro fixture_ro < "$PGHOST/facts"
  }
  if [[ $payment == re8ch_billing ]]; then
    preflight
  elif preflight; then
    echo 'split database accepted as shared' >&2; exit 1
  fi
  python3 "$release" billing --database re8ch_billing > "$PGHOST/billing.sql"
  python3 "$release" payment --database "$payment" --rw fixture_rw --ro fixture_ro > "$PGHOST/payment.sql"
  apply(){ sql -d "$1" -c 'set role supabase_admin' -f "$PGHOST/$2.sql"; }
  if apply postgres billing 2>"$PGHOST/error"; then exit 1; fi
  grep -q 'unexpected Siren migration target' "$PGHOST/error"
  apply re8ch_billing billing
  apply re8ch_billing billing
  # A read-only authenticator must not be able to assume the writer role.
  sql -c 'grant payment_app_rw to fixture_ro with inherit false, set true'
  if apply "$payment" payment 2>"$PGHOST/error"; then exit 1; fi
  grep -q 'unverified payment target' "$PGHOST/error"
  sql -c 'revoke payment_app_rw from fixture_ro'
  # A late error must roll back both cluster-wide role creation and local DDL.
  sql -d "$payment" -c 'create table payment.siren_usage_events(dummy int)'
  if apply "$payment" payment 2>"$PGHOST/error"; then exit 1; fi
  grep -q 'siren_usage_events.*already exists' "$PGHOST/error"
  [[ $(sql -d "$payment" -Atc "select to_regrole('software_event_writer') is null and to_regclass('payment.software_sandbox_bills') is null") == t ]]
  sql -d "$payment" -c 'drop table payment.siren_usage_events'
  apply "$payment" payment
  apply "$payment" payment
  if [[ $payment == re8ch_billing ]]; then
    python3 "$release" provider-config --database re8ch_billing > "$PGHOST/provider.sql"
    sql -d "$payment" -c 'begin; set local role supabase_admin' -f "$PGHOST/provider.sql" -c 'rollback'
    [[ $(sql -d "$payment" -Atc "select to_regclass('payment.siren_provider_config') is null") == t ]]
    apply "$payment" provider
    apply "$payment" provider
    sql -d "$payment" -f sql/tests/134_siren_provider_config.sql
  fi
  if preflight; then echo 'existing installation accepted as fresh' >&2; exit 1; fi
  # Legacy fixtures claim the same immutable revisions. Clone before they do.
  if [[ $payment == re8ch_billing ]]; then
    createdb -O supabase_admin -T re8ch_billing cash_fixture
  fi
  sql -d re8ch_billing -f sql/tests/124_payment_usage_closeout.sql
  sql -d "$payment" -f sql/tests/122_* -f sql/tests/123_* -f sql/tests/125_* -f sql/tests/127_* -f sql/tests/130_*
  sql -d re8ch_billing -Atc "select payment_api.export_siren_usage(quota_id,provider,merchant)
    from bifurcate_metering.software_usage_terms where tenant in ('buyer-6','buyer-7')" |
    sql -d "$payment" -c 'create table fixture(payload jsonb); copy fixture from stdin;' -f sql/tests/129_*
  sql -d re8ch_billing -Atc "select payload from fixture_active_quota" |
    sql -d "$payment" -c 'create table fixture_proof(payload jsonb); copy fixture_proof from stdin;' -f sql/tests/132_siren_quota_access.sql
  if [[ $payment == re8ch_billing ]]; then
    python3 "$release" settlement --database re8ch_billing > "$PGHOST/settlement.sql"
    sql -d "$payment" -c 'begin; set local role supabase_admin' -f "$PGHOST/settlement.sql" -c 'rollback'
    [[ $(sql -d "$payment" -Atc "select to_regclass('payment.siren_accounts') is null") == t ]]
    apply "$payment" settlement
    apply "$payment" settlement
    sql -c 'alter database re8ch_billing rename to legacy_fixture'
    sql -c 'alter database cash_fixture rename to re8ch_billing'
    apply "$payment" settlement
    # Rehearse with the deployed Catalog publication and resource guards.
    sed -n '/^create function bifurcate_metering.check_service_binding()/,/^create index service_quota_model/{ /^alter function/d; /^create index/d; p; }' \
      sql/087_service_metering.sql | sql -d "$payment" -c 'set role supabase_admin' -f -
    python3 "$release" self-checkout --database re8ch_billing > "$PGHOST/self-checkout.sql"
    sql -d "$payment" -c 'begin; set local role supabase_admin' -f "$PGHOST/self-checkout.sql" -c 'rollback'
    [[ $(sql -d "$payment" -Atc "select to_regclass('payment.siren_self_orders') is null and
      has_function_privilege('software_event_writer','payment_api.software_access_claim(uuid,text,text,text,text,text,text)','execute')") == t ]]
    apply "$payment" self-checkout
    apply "$payment" self-checkout
    sql -d "$payment" -c "begin; set local role supabase_admin;
      set local siren.stripe_account='acct_1RiefVIKuwqUGLEp';
      set local siren.paypal_merchant='23456789ABCDE'; set local siren.paypal_app='APP-EXAMPLE';" \
      -f operations/migrations/siren-commerce-v1/merchant-enable.sql \
      -c 'do $$begin assert (select count(*)=2 from bifurcate_metering.siren_merchants where enabled); end$$; rollback'
    sql -d "$payment" -f sql/tests/136_siren_periods.sql
    sql -d "$payment" -f sql/tests/141_siren_self_checkout.sql
    python3 "$release" prepaid-discovery --database re8ch_billing > "$PGHOST/prepaid-discovery.sql"
    sql -d "$payment" -c 'begin; set local role supabase_admin' -f "$PGHOST/prepaid-discovery.sql" -c 'rollback'
    [[ $(sql -d "$payment" -Atc "select to_regprocedure('payment.siren_wallet_request(text,text,text,jsonb)') is null and
      has_function_privilege('payment_pgrst','payment_api.siren_wallet_request(text,text,text,jsonb)','execute')") == t ]]
    apply "$payment" prepaid-discovery
    apply "$payment" prepaid-discovery
    sql -d "$payment" -f sql/tests/136_siren_periods.sql
    # Preserve the existing 141 fixture and test its refunded wallets in the same transaction.
    sed '$d' sql/tests/141_siren_self_checkout.sql > "$PGHOST/refunded.sql"
    sql -d "$payment" -f "$PGHOST/refunded.sql" -f sql/tests/142_siren_prepaid_discovery.sql
  fi
  sql -d "$payment" -c "update payment.siren_schema_revisions set sha256=repeat('0',64)"
  if apply "$payment" payment 2>"$PGHOST/error"; then exit 1; fi
  grep -q 'revision conflict' "$PGHOST/error"
  if [[ $payment == re8ch_billing ]]; then
    if apply "$payment" provider 2>"$PGHOST/error"; then exit 1; fi
    grep -q 'unverified Siren payment prerequisites' "$PGHOST/error"
  fi
  echo "Siren migration rehearsal passed: $payment"
)
rehearse re8ch_payment_fixture
rehearse re8ch_billing
