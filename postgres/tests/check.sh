#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
(cd .. && python3 -c 'from formal.billing.check import verify; verify()')
python3 compose.py
python3 - <<'CHECK'
from hashlib import sha256
from pathlib import Path
files = ('session.sql', 'identity.sql', 'billing.sql', 'self_service.sql', 'hosted/identity.sql', 'global_identity.sql')
expected = ''.join(f'{sha256(Path(f).read_bytes()).hexdigest()}  {f}\n' for f in files)
if Path('SHA256SUMS').read_text() != expected:
    raise SystemExit('SQL release checksums differ')
CHECK
tmp=$(mktemp -d)
export PGHOST="$tmp" PGPORT=55489 PGDATABASE=postgres PGUSER=postgres
initdb -D "$tmp/db" -U postgres -A trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$tmp/db" -l "$tmp/log" -o "-c listen_addresses='' -k $tmp -p $PGPORT" -w start
trap 'pg_ctl -D "$tmp/db" -m fast -w stop && rm -rf "$tmp"' EXIT
sql(){ psql -Xq -v ON_ERROR_STOP=1 "$@"; }
sql <<'SQL'
create role anon;
create role authenticated;
create role installer;
grant create on database postgres to installer;
create schema auth;
create table auth.users(id uuid primary key);
create table auth.sessions(id uuid primary key,user_id uuid,not_after timestamptz);
alter table auth.sessions enable row level security;

SQL
sql -v installer=installer -f session.sql
createdb hosted_identity
sql -d hosted_identity -f tests/hosted_fixture.sql
if PGOPTIONS='-c role=installer' sql -d hosted_identity -f hosted/identity.sql 2>"$tmp/denied"; then
    echo "accepted installer unable to read Auth under RLS" >&2
    exit 1
fi
grep -q 'row-level security' "$tmp/denied"
# Reuse the same database to verify that the rejected install rolled back.
sql -d hosted_identity -f tests/hosted.sql
sql -d hosted_identity -f tests/global_identity.sql
export PGOPTIONS='-c role=installer'
sql -f identity.sql
sql -f billing.sql
PGOPTIONS= createdb -T postgres probe_test
sql -d probe_test -f tests/credit_probe.sql
if sql -f billing.sql 2>/dev/null; then exit 1; fi
unset PGOPTIONS
sql -f tests/service_loops.sql
sql -f tests/check.sql
# Marketplace sandbox contracts are installed only in this disposable socket-only cluster.
PGOPTIONS="-c role=installer" sql -f self_service.sql
sql -f tests/self_service.sql
sql -f tests/member.sql
pg_dump -Fc -f "$tmp/db.dump"
createdb recovered
pg_restore --exit-on-error -d recovered "$tmp/db.dump"
sql -d recovered -f tests/recovered.sql
sql -d recovered -f tests/self_service.sql
sql -f tests/managed.sql

# Separate databases; the test cluster listens only on its private socket.
sql -c 'create role biziops_ledger_writer login'
PGOPTIONS="-c role=installer" sql -f ../sql/093_billing_split.sql
createdb native_identity
sql -d native_identity -v socket="$PGHOST" -v port="$PGPORT" <<'SQL'
create extension postgres_fdw;
create server biziops_ledger_writer foreign data wrapper postgres_fdw
 options(host :'socket',port :'port',dbname 'postgres');
create user mapping for installer server biziops_ledger_writer
 options(user 'biziops_ledger_writer',password_required 'false');
grant usage on foreign server biziops_ledger_writer to installer;
create schema auth;
create table auth.users(id uuid,deleted_at timestamptz,banned_until timestamptz);
create table auth.sessions(id uuid,user_id uuid,not_after timestamptz);
insert into auth.users(id) values ('00000000-0000-4000-8000-000000000001'),('00000000-0000-4000-8000-000000000002');
insert into auth.sessions select overlay(id::text placing '1' from 1 for 1)::uuid,id,null from auth.users;
grant usage on schema auth to installer;
create role supabase_auth_admin;
grant usage on schema auth to supabase_auth_admin;
alter table auth.users owner to supabase_auth_admin;
alter table auth.sessions owner to supabase_auth_admin;
alter table auth.sessions enable row level security;
alter table auth.users enable row level security;
grant create on database native_identity to installer;
set role installer;
create schema api;
grant usage on schema api to authenticated;
create function api.current_user_id() returns uuid language sql as $$
 select (current_setting('request.jwt.claims')::jsonb->>'sub')::uuid
$$;
\ir ../sql/094_identity_split.sql
reset role;
SQL
buyer=$(sql -Atc "select id from billing.accounts where owner_ref='00000000-0000-4000-8000-000000000001' and unit='CREDITS'")
seller=$(sql -Atc "select id from billing.accounts where owner_ref='00000000-0000-4000-8000-000000000002' and unit='CREDITS'")
PGOPTIONS="-c role=installer" sql -f ../sql/095_billing_native_books.sql
sql -d native_identity <<'SQL'
set role installer;
create schema core;
create table core.organizations(tenant_ref text primary key,status text,display_name text);
create table core.organization_members(user_id uuid,tenant_ref text,status text,role text);
create table core.user_active_organizations(user_id uuid,tenant_ref text);
create function core.can_access_tenant_resources(uid uuid,org text) returns boolean language sql as $$
 select exists(select from core.user_active_organizations where user_id=uid and tenant_ref=org)
$$;
\ir ../sql/096_identity_native_books.sql
SQL
org_wallet=$(sql -Atc "select id from billing.accounts where owner_kind='organization' and owner_ref='a' and unit='CREDITS'")
sql -d native_identity -v org_wallet="$org_wallet" -v buyer_wallet="$buyer" -v seller_wallet="$seller" -f tests/split.sql
PGOPTIONS="-c role=installer" sql -f ../sql/116_billing_book_read.sql
sql -d native_identity <<'SQL'
set role installer;
\ir ../sql/117_identity_book_read.sql
SQL
sql -c "create table pre118 as select id,billing.gnc_balance(id) balance from billing.accounts; create table pre118_counts as select count(*) splits from gnucash.splits"
PGOPTIONS="-c role=installer" sql -f ../sql/118_billing_chart_roles.sql
sql -f tests/chart_roles.sql
sql -d native_identity -v buyer_wallet="$buyer" -v seller_wallet="$seller" -f tests/book.sql
sql -d native_identity <<'SQL'
set role installer;
\ir ../sql/119_identity_native_ledger_errors.sql
SQL
sql -d native_identity <<'SQL'
set role installer;
alter table core.organizations add column kind text not null default 'enterprise',add column parent_ref text;
create function core.require_admin_step_up() returns void language plpgsql as $$
begin
 if coalesce(current_setting('request.jwt.claims',true)::jsonb->>'aal','')<>'aal2' then
  raise exception 'verify your authenticator' using errcode='42501';
 end if;
end$$;
\ir ../sql/140_identity_resource_tree.sql
SQL
sql -d native_identity -f tests/resource_tree.sql
if [ -n "${NATIVE_LEDGER_LIVE:-}" ]; then bash tests/native_ledger_live.sh; fi

PGOPTIONS="-c role=installer -c marketplace.disposable_test=on" sql -f marketplace.sql
PGOPTIONS="-c role=installer" sql -f marketplace_cancel.sql
PGOPTIONS="-c role=installer" sql -f tests/marketplace.sql
PGOPTIONS="-c role=installer" sql -f tests/marketplace_cancel.sql
