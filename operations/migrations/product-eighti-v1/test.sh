#!/usr/bin/env bash
# No external connection. All roles and fixtures live inside this socket-only cluster.
set -euo pipefail
cd "$(dirname "$0")/../../.."
dir=operations/migrations/product-eighti-v1
unset PGHOSTADDR PGSERVICE PGSERVICEFILE PGOPTIONS PGPASSWORD PGPORT PGDATABASE PGUSER
umask 077
PGHOST=$(mktemp -d /tmp/product-eighti.XXXXXXXX)
export PGHOST PGUSER=postgres PGDATABASE=re8ch_billing PGPASSFILE="$PGHOST/unused"
cleanup() {
  if [[ -f "$PGHOST/data/postmaster.pid" ]]; then
    pg_ctl -D "$PGHOST/data" -m fast -w stop >/dev/null || return 1
  fi
  rm -rf -- "$PGHOST"
}
trap cleanup EXIT
initdb -D "$PGHOST/data" -U postgres -A trust -E UTF8 --no-locale >/dev/null
pg_ctl -D "$PGHOST/data" -o "-k $PGHOST -c listen_addresses='' -c unix_socket_permissions=0700" \
  -l "$PGHOST/log" -w start >/dev/null
createdb re8ch_billing
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
sql <<'SQL'
create role supabase_admin createrole;
create role eighti_owner;
create role eighti_runtime;
create role anon;
create role authenticated;
create role payment_pgrst;
create role payment_app_ro;
create role payment_app_rw;
create role software_event_writer;
create role software_contract_approver;
grant payment_app_rw to payment_pgrst;
grant eighti_owner to supabase_admin with admin true,inherit false,set false;
create schema eighti authorization eighti_owner;
create schema bifurcate_api authorization supabase_admin;
create schema payment authorization supabase_admin;
create schema payment_api authorization supabase_admin;
create schema billing;
create schema bifurcate_metering;
grant usage on schema billing,bifurcate_metering to supabase_admin;
create table bifurcate_metering.siren_merchants(provider text,merchant text,primary key(provider,merchant));
grant references on bifurcate_metering.siren_merchants to supabase_admin;
create table billing.accounts(id uuid primary key default gen_random_uuid(),owner_kind text,owner_ref text,unit text,
 unique(owner_kind,owner_ref,unit));
create table billing.subscriptions(consumer_tenant_ref text,service_ref text,status text,account_id uuid);
grant select on billing.accounts,billing.subscriptions to supabase_admin;
set role eighti_owner;
create table eighti.fixture_grants(tenant text,owner_org text,binding_ref text,tool_ref text,
 audience text,scope text,revision_ref text);
create table eighti.operations(operation_id text primary key,tenant text,method text,path text,
 state text,status integer,response jsonb,finished_at timestamptz);
grant usage on schema eighti to eighti_runtime;
\i operations/migrations/eighti-read-v1/007_delegated_reads.sql
grant insert on eighti.delegated_read_usage to eighti_runtime;
reset role;
create function bifurcate_api.eighti_read_grants()
returns table (tenant text,owner_org text,binding_ref text,tool_ref text,audience text,scope text,revision_ref text)
language sql stable security definer set search_path=pg_catalog as $$ select * from eighti.fixture_grants $$;
revoke all on function bifurcate_api.eighti_read_grants() from public;
grant execute on function bifurcate_api.eighti_read_grants() to supabase_admin;
SQL
sed -n '/^create table billing.services (/,/^);/p; /^create table billing.usage_events (/,/^);/p' \
  sql/055_billing_marketplace_omni_ledger.sql | sql
sql <<'SQL'
grant select on billing.services to supabase_admin;
grant select,update,trigger on billing.usage_events to supabase_admin;
set session authorization supabase_admin;
create table payment.siren_schema_revisions(source text primary key,sha256 text not null,
 installed_at timestamptz not null default now());
SQL
# Read pins and execute the real wallet migration.
python3 - <<'PY' | sql
from pathlib import Path
from hashlib import sha256
digest, path = Path("operations/migrations/product-wallet-v1/sources.sha256").read_text().split()
assert path == "sql/143_product_wallet.sql"
assert digest == sha256(Path(path).read_bytes()).hexdigest()
print("set session authorization supabase_admin;")
print(Path(path).read_text())
print(f"insert into payment.siren_schema_revisions(source,sha256) values('{path}','{digest}');")
PY
install_meter() { sql -c 'set session authorization supabase_admin' -f "$dir/meter.sql"; }
# Force a late creation failure. The role edge and temporary grants must roll back.
sql -c 'revoke trigger on billing.usage_events from supabase_admin'
if install_meter >"$PGHOST/rejection" 2>&1; then
  echo 'Unexpected success without the trigger privilege' >&2
  exit 1
fi
grep -q 'permission denied for table usage_events' "$PGHOST/rejection"
sql <<'SQL'
do $$begin
 assert not pg_has_role('supabase_admin','eighti_owner','SET');
 assert not has_schema_privilege('eighti_owner','payment','USAGE,CREATE');
 assert to_regclass('payment.product_eighti_sales') is null;
 assert to_regprocedure('payment.product_receipt_matches(text,text,text,timestamptz)') is null;
end $$;
grant trigger on billing.usage_events to supabase_admin;
SQL
install_meter
sql -f "$dir/test.sql"
sql -f "$dir/test.sql"
[[ $(sql -Atc "select count(*)=0 from payment.product_eighti_sales") == t ]]
echo '8i metering isolation and replay checks passed'
