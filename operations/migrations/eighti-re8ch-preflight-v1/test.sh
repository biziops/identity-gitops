#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
unset PGHOSTADDR PGSERVICEFILE PGPORT PGOPTIONS PGPASSWORD PGUSER PGSERVICE
# Start from the real same-organization Catalog installation and health fixtures.
# shellcheck source=/dev/null
source operations/migrations/eighti-health-v1/test.sh >/dev/null 2>&1
dir=operations/migrations/eighti-re8ch-preflight-v1
sql -d re8ch_identity <<'SQL'
insert into core.organizations values('re8ch','active','enterprise');
insert into auth.users values(gen_random_uuid(),null,null) returning id as buyer
\gset
insert into core.organization_members values(:'buyer','re8ch','owner','active');
insert into core.user_active_organizations values(:'buyer','re8ch');
SQL
buyer=$(sql -d re8ch_identity -Atc "select user_id from core.organization_members where tenant_ref='re8ch'")
sql -v actor="$buyer" <<'SQL'
set role re8ch_billing_owner;
create table billing.accounts(id uuid primary key default gen_random_uuid(),owner_kind text,owner_ref text,unit text);
create table billing.subscriptions(id uuid primary key default gen_random_uuid(),consumer_tenant_ref text,service_ref text,
 account_id uuid,status text,starts_at timestamptz default now(),ends_at timestamptz);
create table billing.entitlements(subscription_id uuid,service_ref text,status text,starts_at timestamptz default now(),ends_at timestamptz);
create table billing.eighti_subscription_intents(actor uuid,subscription_id uuid,account_id uuid,service_ref text,expires_at timestamptz);
insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','re8ch','CREDITS') returning id as account
\gset
update billing.services set lifecycle='published',provider_healthy=true;
insert into billing.subscriptions(consumer_tenant_ref,service_ref,account_id,status)
 select 're8ch',service_ref,:'account','active' from billing.services;
insert into billing.entitlements(subscription_id,service_ref,status) select id,service_ref,'active' from billing.subscriptions;
insert into billing.eighti_subscription_intents select :'actor',id,account_id,service_ref,now() from billing.subscriptions;
SQL
probe() { PGOPTIONS='-c default_transaction_read_only=on' sql -U supabase_admin -f "$dir/preflight.sql"; }
blocked() {
 if probe >"$PGHOST/report" 2>&1; then echo 'unexpected preflight success' >&2; exit 1; fi
 grep -F "$1" "$PGHOST/report" >/dev/null || { cat "$PGHOST/report"; exit 1; }
}
blocked '"audience_approved": false'
sql <<'SQL'
insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,requested_by_subject,
 approved_by_subject,approved_at,state)
 select 'toolaud_'||replace(gen_random_uuid()::text,'-',''),publication_ref,'re8ch','organization',
 created_by_subject,created_by_subject,now(),'active' from bifurcate.tool_publications where owner_org_ref='8iops';
SQL
probe
sql -v actor="$buyer" <<'SQL'
insert into bifurcate.tool_installations(installation_ref,audience_ref,publication_ref,installed_org_ref,
 revision_ref,installed_by_subject)
 select 'toolins_'||replace(gen_random_uuid()::text,'-',''),a.audience_ref,a.publication_ref,'re8ch',
 r.revision_ref,:'actor' from bifurcate.tool_audiences a join bifurcate.tool_revisions r using(publication_ref)
 where a.target_org_ref='re8ch' limit 1;
SQL
blocked '"not_installed": false'
sql -c "delete from bifurcate.tool_installations where installed_org_ref='re8ch'"
sql -c "update bifurcate.tool_bindings set state='failed' where owner_org_ref='8iops'"
blocked '"source_valid": false'
sql -c "update bifurcate.tool_bindings set state='ready' where owner_org_ref='8iops'"
sql -c "update bifurcate.tool_revisions set lifecycle='draft'"
blocked '"source_valid": false'
sql -c "update bifurcate.tool_revisions set lifecycle='published'"
probe
sql -c "update billing.entitlements set status='revoked' where service_ref='8iops/tool-catalog.v1'"
blocked '"subscription_valid": false'
sql -c "update billing.entitlements set status='active'"
# Rotate the authorized manager without rewriting any original contract.
sql -d re8ch_identity <<'SQL'
update core.organization_members set role='member' where tenant_ref='re8ch';
insert into auth.users values(gen_random_uuid(),null,null) returning id as successor
\gset
insert into core.organization_members values(:'successor','re8ch','admin','active');
insert into core.user_active_organizations values(:'successor','re8ch');
SQL
probe
if sql -U supabase_admin -v buyer_subject="$buyer" -f "$dir/preflight.sql" >"$PGHOST/former" 2>&1; then
 echo 'former manager accepted' >&2
 exit 1
fi
grep -F 'no rows returned' "$PGHOST/former" >/dev/null
sql -c "update billing.accounts set owner_ref='other'"
blocked '"subscription_valid": false'
sql -c "update billing.accounts set owner_ref='re8ch'"
sql -c "update billing.subscriptions set consumer_tenant_ref='other'"
blocked '"subscription_valid": false'
sql -c "update billing.subscriptions set consumer_tenant_ref='re8ch'"

sql -v actor="$buyer" <<'SQL'
insert into billing.eighti_subscription_intents select :'actor',null,account_id,service_ref,now()+interval '10 minutes' from billing.subscriptions;
SQL
blocked '"no_pending": false'
sql -c 'delete from billing.eighti_subscription_intents where subscription_id is null'
sql -c 'update billing.service_resources set healthy=false'
blocked '"source_valid": false'
sql -c 'update billing.service_resources set healthy=true'
sql -d re8ch_identity -c "update core.organization_members set role='member' where tenant_ref='8iops'"
blocked 'no rows returned'
sql -d re8ch_identity -c "update core.organization_members set role='owner' where tenant_ref='8iops'"
sql -d re8ch_identity -c "update core.user_active_organizations set tenant_ref='admin' where tenant_ref='re8ch'"
blocked 'no rows returned'
echo 'Re8ch 8i preflight checks passed'
