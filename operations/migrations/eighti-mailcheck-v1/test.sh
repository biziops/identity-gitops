#!/usr/bin/env bash
# Run from the repository root against an isolated, socket-only PostgreSQL.
set -euo pipefail
unset PGHOSTADDR PGSERVICE PGSERVICEFILE PGUSER PGPORT PGOPTIONS PGPASSWORD PGPASSFILE
export PGHOST="$(mktemp -d /tmp/eighti.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" -A trust >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
[[ "$PGHOST" == /tmp/eighti.* && -f "$PGHOST/db/postmaster.pid" ]]
src=operations/migrations/eighti-mailcheck-v1/install.sql
python3 - "$src" > "$PGHOST/check.sql" <<'PY'
import hashlib, re, sys
s = open(sys.argv[1]).read()
for agent,digit in [('solaris','1'),('zenith','2')]:
    pin = hashlib.sha256(('re8ch|' + digit*36 + '|credential://stalwart/re8ch/' + digit*32 + '|test').encode()).hexdigest()
    s,n = re.subn(r"\('"+agent+r"','[a-f0-9]{64}'\)", "('"+agent+"','"+pin+"')", s)
    assert n == 1
print(s)
PY
sql <<'SQL'
CREATE SCHEMA tenant_runtime;
CREATE TABLE tenant_runtime.collaboration_connections (
ref text, tenant text, workload_subject text, provider_credential_ref text,
account_id text, state text, expires bigint, scopes text);
CREATE ROLE viewer LOGIN;
GRANT USAGE ON SCHEMA tenant_runtime TO viewer;
GRANT SELECT ON tenant_runtime.collaboration_connections TO viewer;
INSERT INTO tenant_runtime.collaboration_connections
SELECT n,'re8ch',repeat(n,36),'credential://stalwart/re8ch/'||repeat(n,32),
'test','Ready',extract(epoch FROM now())::bigint+3600,'["mail.read","mail.send"]'
FROM (VALUES ('1'),('2'),('3')) AS t(n);
CREATE TABLE baseline AS TABLE tenant_runtime.collaboration_connections;
SQL
check(){
  out=$(sql -U viewer -d postgres -f "$PGHOST/check.sql")
  [[ "$out" == "{ \"solaris\" : $1, \"zenith\" : $2 }" ]]
}
check true true
for bad in "tenant='other'" "workload_subject=''" "provider_credential_ref='other'" "account_id='wrong'" "state='Revoked'" "expires=0" "scopes='[\"mail.read\"]'"; do
  sql -c "TRUNCATE tenant_runtime.collaboration_connections; INSERT INTO tenant_runtime.collaboration_connections TABLE baseline; UPDATE tenant_runtime.collaboration_connections SET $bad WHERE ref='1'"
  check false true
done
sql -c "DELETE FROM tenant_runtime.collaboration_connections WHERE ref='2'"
check false false
