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
src=operations/migrations/eighti-maildiag-v1/install.sql
python3 - "$src" > "$PGHOST/check.sql" <<'PY'
import hashlib, re, sys
s = open(sys.argv[1]).read()
for agent,digit in [('solaris','1'),('zenith','2')]:
    pins = [hashlib.sha256(('re8ch|' + v).encode()).hexdigest() for v in (digit,'ref'+digit,digit+'|acct')]
    s,n = re.subn(r"\('"+agent+r"'(?:,'[a-f0-9]{64}'){3}\)", "('"+agent+"','"+ "','".join(pins)+"')", s)
    assert n == 1
print(s)
PY
sql <<'SQL'
CREATE SCHEMA tenant_runtime;
CREATE SCHEMA eighti;
CREATE TABLE tenant_runtime.collaboration_connections (
subject text, tenant text, workload_subject text, provider_credential_ref text,
account_id text, state text, expires bigint, scopes text);
CREATE UNIQUE INDEX collaboration_workload_owner ON tenant_runtime.collaboration_connections(tenant,workload_subject)
  WHERE workload_subject<>'' AND state<>'Revoked';
CREATE TABLE eighti.collaboration_connections (tenant text,subject text,provider_credential_ref text,
account_id text,state text,expires_at timestamptz,scopes jsonb);
CREATE ROLE viewer LOGIN;
CREATE ROLE mcp_catalog_runtime;
GRANT USAGE ON SCHEMA tenant_runtime TO mcp_catalog_runtime;
GRANT SELECT ON tenant_runtime.collaboration_connections TO mcp_catalog_runtime;
GRANT USAGE ON SCHEMA tenant_runtime,eighti TO viewer;
GRANT SELECT ON tenant_runtime.collaboration_connections,eighti.collaboration_connections TO viewer;
INSERT INTO tenant_runtime.collaboration_connections
SELECT n,'re8ch',n,'ref'||n,'acct','Ready',extract(epoch FROM now())::bigint+3600,'["mail.read","mail.send"]'
FROM (VALUES ('1'),('2'),('3')) AS t(n);
INSERT INTO eighti.collaboration_connections SELECT tenant,subject,provider_credential_ref,account_id,state,to_timestamp(expires),scopes::jsonb FROM tenant_runtime.collaboration_connections WHERE subject<>'1';
CREATE TABLE baseline AS TABLE tenant_runtime.collaboration_connections;
SQL
check(){
 sql -U viewer -d postgres -f "$PGHOST/check.sql" | python3 -c '
import sys,json
v=json.load(sys.stdin)
assert v["primary"] and v["indexed"]
assert v["runtimeRole"] and v["schemaUsage"] and v["canSelect"] and not v["canInsert"] and not v["canUpdate"]
assert v["providerColumn"] and v["workloadColumn"] and not v["rowSecurity"]
a=v["agents"]
assert set(a)=={"solaris","zenith"} and all(type(v)==bool for f in a.values() for v in f.values())
assert a["zenith"]["qualifies"] and a["zenith"]["productReady"]
assert not a["solaris"]["productRecord"]
assert {k for k,v in a["solaris"].items() if v}==set(sys.argv[1:]),a["solaris"]' "$@"
}
mutate(){
 sql -c "TRUNCATE tenant_runtime.collaboration_connections; INSERT INTO tenant_runtime.collaboration_connections TABLE baseline; UPDATE tenant_runtime.collaboration_connections SET $1 WHERE subject='1'"
}
check qualifies occupied
mutate "tenant='other'"; check noWorkload
mutate "workload_subject=''"; check noWorkload ownerOnly
mutate "provider_credential_ref='wrong'"; check occupied providerMismatch
mutate "account_id='other'"; check occupied accountMismatch
mutate "subject='other'"; check occupied otherOwner qualifies
mutate "state='Revoked'"; check revoked
mutate "state='Starting'"; check occupied notReady
mutate "expires=0"; check occupied readyExpired
mutate "scopes='[\"mail.read\"]'"; check occupied scopeMissing
