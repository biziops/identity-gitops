#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 compose.py
python3 - <<'CHECK'
from hashlib import sha256
from pathlib import Path
files = ('session.sql', 'identity.sql', 'billing.sql', 'self_service.sql')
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
export PGOPTIONS='-c role=installer'
sql -f identity.sql
sql -f billing.sql
if sql -f billing.sql 2>/dev/null; then exit 1; fi
unset PGOPTIONS
sql -f tests/check.sql
PGOPTIONS="-c role=installer" sql -f self_service.sql
sql -f tests/self_service.sql
sql -f tests/member.sql
pg_dump -Fc -f "$tmp/db.dump"
createdb recovered
pg_restore --exit-on-error -d recovered "$tmp/db.dump"
sql -d recovered -f tests/recovered.sql
sql -d recovered -f tests/self_service.sql
sql -f tests/managed.sql
