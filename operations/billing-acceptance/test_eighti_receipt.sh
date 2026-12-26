#!/usr/bin/env bash
# Run from the repository root against an isolated, socket-only PostgreSQL.
set -euo pipefail
export PGHOST="$(mktemp -d /tmp/eighti.XXXXXXXX)" PGDATABASE=postgres
trap 'pg_ctl -D "$PGHOST/db" -m immediate stop >/dev/null && rm -rf "$PGHOST"' EXIT
initdb -D "$PGHOST/db" -A trust >/dev/null
pg_ctl -D "$PGHOST/db" -o "-k $PGHOST -c listen_addresses=''" -l "$PGHOST/log" start
sql() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
sql -c 'CREATE DATABASE re8ch_billing'
export PGDATABASE=re8ch_billing
sql <<'SQL'
CREATE SCHEMA eighti;
CREATE SCHEMA billing;
CREATE TABLE eighti.operations AS SELECT 'op' operation_id,'8iops' tenant,'Completed' state,200 status,'GET' method,'/v1/agents' path,now() created_at,now() finished_at;
CREATE TABLE eighti.delegated_read_usage AS SELECT 'op' operation_id,'request' request_id,'https://tools.service.re8ch.com/invocation' issuer,'8iops' tenant,
 '8iops' owner_org,'binding' binding_ref,'revision' revision_ref,'8iops/agent-runtime.v1' service_ref,'successful_calls' meter_code,1 quantity,now() observed_at;
CREATE TABLE eighti.active_read_grants AS SELECT tenant,owner_org,binding_ref,revision_ref,'https://eighti.service.re8ch.com' audience,
 'tool://8iops/agent-directory' tool_ref,'agents.read' scope FROM eighti.delegated_read_usage;
CREATE TABLE billing.services AS SELECT service_ref,owner_org owner_tenant_ref,'published' lifecycle,true provider_healthy FROM eighti.delegated_read_usage;
CREATE TABLE billing.accounts AS SELECT 'wallet' id,'organization' owner_kind,'re8ch' owner_ref,'CREDITS' unit;
CREATE TABLE billing.subscriptions AS SELECT '11111111-1111-1111-1111-111111111111'::uuid id,'re8ch' consumer_tenant_ref,'wallet' account_id,
 service_ref,'active' status,now()-interval '1 day' starts_at,NULL::timestamptz ends_at FROM billing.services;
CREATE TABLE billing.entitlements AS SELECT id subscription_id,service_ref,status,starts_at,ends_at FROM billing.subscriptions;
CREATE TABLE billing.price_versions AS SELECT 'price' id,service_ref,'CNY' currency,NULL::int fixed_amount_minor,
 'catalog/'||service_ref||'/successful-call-v1' source_ref,starts_at effective_at FROM billing.subscriptions;
CREATE TABLE billing.price_components AS SELECT 'price' price_version_id,'successful_calls' meter_code,1 amount_minor,1 bundle_quantity;
CREATE TABLE billing.purchase_rates AS SELECT 'rate' id,'CNY' currency,1 credits_numerator,1 minor_denominator,now()-interval '1 day' effective_at;
INSERT INTO eighti.operations SELECT 'op2',tenant,state,status,method,'/v1/catalog',created_at,finished_at FROM eighti.operations;
INSERT INTO eighti.delegated_read_usage SELECT 'op2','request2',issuer,tenant,owner_org,'binding2','revision2','8iops/tool-catalog.v1',meter_code,quantity,observed_at FROM eighti.delegated_read_usage;
INSERT INTO eighti.active_read_grants SELECT tenant,owner_org,'binding2','revision2',audience,'tool://8iops/tool-catalog','catalog.read' FROM eighti.active_read_grants;
INSERT INTO billing.services SELECT '8iops/tool-catalog.v1',owner_tenant_ref,lifecycle,provider_healthy FROM billing.services;
INSERT INTO billing.subscriptions SELECT '22222222-2222-2222-2222-222222222222',consumer_tenant_ref,account_id,'8iops/tool-catalog.v1',status,starts_at,ends_at FROM billing.subscriptions;
INSERT INTO billing.entitlements SELECT id,service_ref,status,starts_at,ends_at FROM billing.subscriptions WHERE service_ref='8iops/tool-catalog.v1';
INSERT INTO billing.price_versions SELECT 'price2','8iops/tool-catalog.v1',currency,fixed_amount_minor,'catalog/8iops/tool-catalog.v1/successful-call-v1',effective_at FROM billing.price_versions;
INSERT INTO billing.price_components SELECT 'price2',meter_code,amount_minor,bundle_quantity FROM billing.price_components;
SQL
cd operations/billing-acceptance
python3 - <<'PY'
import subprocess
from eighti_receipt import snapshot

def read():
    return snapshot()[0]

assert read()['wallet'] == 'wallet'
for table, column, bad, good in [
 ('billing.accounts','owner_ref','8iops','re8ch'),
 ('billing.subscriptions','status','suspended','active'),
 ('billing.entitlements','status','revoked','active'),
 ('billing.price_components','amount_minor','2','1'),
 ('eighti.operations','state','Rejected','Completed'),
 ('eighti.delegated_read_usage','issuer','wrong','https://tools.service.re8ch.com/invocation')]:
    def update(value):
        subprocess.run(['psql','-Xq','-c',f"UPDATE {table} SET {column}='{value}'"],check=True)
    update(bad)
    try:
        read()
    except ValueError:
        pass
    else:
        raise AssertionError(table)
    update(good)
    assert read()['wallet'] == 'wallet'
subprocess.run(['psql','-Xq','-c','INSERT INTO eighti.delegated_read_usage SELECT * FROM eighti.delegated_read_usage LIMIT 1'],check=True)
try:
    read()
except ValueError:
    pass
else:
    raise AssertionError('ambiguous delegated receipt')
PY
