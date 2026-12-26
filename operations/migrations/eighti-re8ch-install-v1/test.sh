#!/usr/bin/env bash
set -euo pipefail
if [[ $0 != /* ]]; then exec bash "$PWD/$0" "$@"; fi
cd "$(dirname "$0")/../../.."
# shellcheck source=/dev/null
source operations/migrations/eighti-re8ch-audience-v1/test.sh >/dev/null 2>&1
dir=operations/migrations/eighti-re8ch-install-v1
# Restore the original approval after the inherited local revocation test.
sql -c "update bifurcate.tool_audiences set state='active',revoked_at=null where target_org_ref='re8ch'"
python3 "$dir/release.py" pending > "$PGHOST/pending.sql"
: "${subject:?missing authenticated local fixture actor}"
stage() { sql -U supabase_admin -v subject_sha256="$subject" -f "$PGHOST/pending.sql"; }
contracts() {
 sql -Atc "select jsonb_agg(to_jsonb(s) order by id) from billing.subscriptions s;
 select jsonb_agg(to_jsonb(e) order by subscription_id) from billing.entitlements e;
 select jsonb_agg(to_jsonb(i) order by subscription_id) from billing.eighti_subscription_intents i;"
}
contracts > "$PGHOST/before"
deny() {
 if "$@" >"$PGHOST/rejection" 2>&1; then echo 'unexpected success' >&2; exit 1; fi
}
deny sql -U supabase_admin -v subject_sha256='' -f "$PGHOST/pending.sql"
deny sql -U supabase_admin -v subject_sha256='00000000-0000-0000-0000-000000000000' -f "$PGHOST/pending.sql"
sql -c "update bifurcate.tool_audiences set revoked_at=now() where target_org_ref='re8ch'"
deny stage
sql -c "update bifurcate.tool_audiences set revoked_at=null where target_org_ref='re8ch'"
sql -c "update billing.subscriptions set status='suspended' where service_ref='8iops/tool-catalog.v1'"
deny stage
test "$(sql -Atc "select count(*) from bifurcate.tool_installations where installed_org_ref='re8ch'")" = 0
sql -c "update billing.subscriptions set status='active'"
stage
deny stage
test "$(sql -Atc "select count(*) from bifurcate.tool_bindings where owner_org_ref='re8ch' and state='pending' and ready_at is null")" = 2
sql -f operations/migrations/catalog-invocation-v1/migration.sql
sql <<'SQL'
create role re8ch_catalog_owner;
create role eighti_runtime;
create role mcp_catalog_runtime;
grant eighti_runtime to mcp_catalog_runtime;
grant re8ch_catalog_owner to supabase_admin with admin true, inherit true, set false;
grant create,usage on schema bifurcate_api to supabase_admin with grant option;
grant usage on schema bifurcate_api,bifurcate to re8ch_catalog_owner;
grant select on all tables in schema bifurcate to re8ch_catalog_owner;
alter function bifurcate_api.active_openapi_operations(text) owner to re8ch_catalog_owner;
alter function bifurcate_api.openapi_revision_ready(text,text) owner to re8ch_catalog_owner;
grant execute on function bifurcate_api.active_openapi_operations(text) to mcp_catalog_runtime,re8ch_billing_migrator;
grant execute on function bifurcate_api.openapi_revision_ready(text,text) to re8ch_billing_migrator;
grant usage on schema bifurcate_api,eighti to eighti_runtime;
SQL
python3 -c "import runpy; print(runpy.run_path('operations/migrations/catalog-direct-v1/release.py')['render']())" > "$PGHOST/direct.sql"
sql -U supabase_admin -f "$PGHOST/direct.sql"
sed -n '/^CREATE FUNCTION bifurcate_api.eighti_read_grants()/,/^GRANT EXECUTE ON FUNCTION/p' operations/migrations/eighti-read-v1/install.sql | sql
sql <<'SQL'
alter function bifurcate_api.eighti_read_grants() owner to re8ch_catalog_owner;
create or replace view eighti.active_read_grants as select * from bifurcate_api.eighti_read_grants();
grant select on eighti.active_read_grants to eighti_runtime;
SQL
python3 "$dir/release.py" projection > "$PGHOST/projection.sql"
sql -U supabase_admin -f "$PGHOST/projection.sql"
deny sql -U supabase_admin -f "$PGHOST/projection.sql"
contracts > "$PGHOST/after"
cmp "$PGHOST/before" "$PGHOST/after"
check() {
  local n="$1"
  test "$(sql -Atc "set role mcp_catalog_runtime; select count(*) from eighti.active_read_grants where tenant='8iops'")" = 2
  test "$(sql -Atc "set role mcp_catalog_runtime; select count(*) from eighti.active_read_grants where tenant='re8ch'")" = "$n"
  test "$(sql -Atc "set role mcp_catalog_runtime; select count(*) from bifurcate_api.active_openapi_operations('re8ch')")" = "$n"
  test "$(sql -Atc "select count(*) from bifurcate.tool_bindings b cross join lateral bifurcate_api.resolve_tool_invocation(b.binding_ref,'re8ch') where b.owner_org_ref='re8ch'")" = "$n"
}
check 0
# Disposable cluster only. No runtime confirmation statement ships in the release.
sql -c "update bifurcate.tool_installations set state='installed',installed_at=now() where installed_org_ref='re8ch'"
check 0
sql -c "update bifurcate.tool_bindings set state='ready',ready_at=now() where owner_org_ref='re8ch'"
check 2
sql <<'SQL'
set role billing_commerce_runtime;
do $$begin
 assert not exists(select from invocation_api.resolve_tool_invocation('toolbind_5c8165ce441662f4e7a778eba1351790','re8ch'));
end$$;
set request.jwt.claims='{"iss":"tenant-invocation-credential-rotator"}';
do $$begin
 assert (select count(*)=1 from invocation_api.resolve_tool_invocation('toolbind_5c8165ce441662f4e7a778eba1351790','re8ch')
   where active_org_ref='re8ch' and owner_org_ref='8iops' and tool_ref='tool://8iops/agent-directory'
     and provider_audience='https://eighti.service.re8ch.com' and allowed_scopes='["agents.read"]'::jsonb);
 assert (select count(*)=1 from invocation_api.resolve_tool_invocation('toolbind_fd25a6809000bfe232debf434f9a7653','re8ch')
   where tool_ref='tool://8iops/tool-catalog' and allowed_scopes='["catalog.read"]'::jsonb);
 assert not exists(select from invocation_api.resolve_tool_invocation('toolbind_fd25a6809000bfe232debf434f9a7653','8iops'));
 assert not exists(select from bifurcate_api.active_openapi_operations('other'));
end$$;
SQL
sql -c "update billing.subscriptions set status='suspended' where service_ref='8iops/tool-catalog.v1'"
check 1
sql -c "update billing.subscriptions set status='active'"
sql -c "update billing.entitlements set ends_at=now()"
check 0
sql -c "update billing.entitlements set ends_at=null"
sql -c "update billing.accounts set owner_ref='other'"
check 0
sql -c "update billing.accounts set owner_ref='re8ch'"
sql -c "update bifurcate.tool_audiences set revoked_at=now() where target_org_ref='re8ch'"
check 0
sql -c "update bifurcate.tool_audiences set revoked_at=null where target_org_ref='re8ch'"
sql -c "update bifurcate.tool_bindings set revoked_at=now() where owner_org_ref='re8ch'"
check 0
sql -c "update bifurcate.tool_bindings set revoked_at=null where owner_org_ref='re8ch'"
sql -c "update billing.service_resources set healthy=false"
check 0
sql -c "update billing.service_resources set healthy=true"
check 2
sql -c "update bifurcate.tool_bindings set service_binding_ref='binding://other/bad' where owner_org_ref='re8ch'"
check 0
echo 'Paired pending installation, live projections, entitlement and invocation checks passed'
