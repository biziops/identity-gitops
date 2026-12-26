#!/usr/bin/env bash
set -euo pipefail
if [[ $0 != /* ]]; then exec bash "$PWD/$0" "$@"; fi
cd "$(dirname "$0")/../../.."
# Reuse the full #689 negative and positive suite before extending its
# private two-database fixture. The inherited EXIT trap removes the cluster.
# shellcheck source=/dev/null
source operations/migrations/eighti-re8ch-preflight-v1/test.sh >/dev/null
dir=operations/migrations/eighti-re8ch-audience-v1
python3 "$dir/render.py" rehearse >"$PGHOST/rehearse.sql"
python3 "$dir/render.py" apply >"$PGHOST/apply.sql"
identity() { sql -d re8ch_identity "$@"; }
identity <<'SQL'
alter table core.organizations add column personal_owner_id uuid;
alter table core.organization_members add column membership_source text default 'manual';
insert into core.organizations(tenant_ref,status,kind) values('admin','active','system');
select user_id as actor from core.organization_members where tenant_ref='8iops'
\gset
insert into core.organizations values('personal-'||:'actor','active','personal',:'actor');
insert into core.organization_members(user_id,tenant_ref,role,status) values
 (:'actor','personal-'||:'actor','owner','active'),(:'actor','admin','admin','active'),(:'actor','re8ch','admin','active');
update core.user_active_organizations set tenant_ref='admin' where user_id=:'actor';
create function core.can_manage_org(subject uuid,org text,owner_only boolean)
returns boolean language sql stable as $$
 select exists(select from core.organization_members where user_id=subject and tenant_ref=org
   and status='active' and role in ('owner','admin')) $$;
SQL
subject=$(identity -Atc "select encode(sha256(convert_to(user_id::text,'UTF8')),'hex') from core.organization_members where tenant_ref='8iops'")
sql -c "delete from bifurcate.tool_audiences where target_org_ref='re8ch'"
run_decision() { sql -U supabase_admin -v subject_sha256="${2:-$subject}" -f "$PGHOST/$1.sql"; }
count_target() { sql -Atc "select count(*) from bifurcate.tool_audiences where target_org_ref='re8ch'"; }
require_failure() {
 if run_decision apply "${1:-$subject}" >"$PGHOST/error" 2>&1; then echo 'unexpected approval' >&2; exit 1; fi
 grep -F 'no rows returned' "$PGHOST/error" >/dev/null || { cat "$PGHOST/error"; exit 1; }
}
snapshot() {
 sql -Atc "select md5(jsonb_build_array(
  (select jsonb_agg(to_jsonb(a) order by audience_ref) from bifurcate.tool_audiences a where target_org_ref<>'re8ch'),
  (select jsonb_agg(to_jsonb(s) order by id) from billing.subscriptions s),
  (select jsonb_agg(to_jsonb(e) order by service_ref) from billing.entitlements e),
  (select jsonb_agg(to_jsonb(b) order by binding_ref) from bifurcate.tool_bindings b),
  (select jsonb_agg(to_jsonb(i) order by installation_ref) from bifurcate.tool_installations i),
  (select jsonb_agg(to_jsonb(o) order by operation_id) from eighti.operations o))::text)"
}
before=$(snapshot)
run_decision rehearse
[[ $(count_target) == 0 ]]
require_failure invalid
identity -c "update core.user_active_organizations set tenant_ref='re8ch' where user_id in (select user_id from core.organization_members where tenant_ref='8iops')"
require_failure
identity -c "update core.user_active_organizations set tenant_ref='admin' where user_id in (select user_id from core.organization_members where tenant_ref='8iops')"

identity -c "update core.organization_members set membership_source='personal_parent' where tenant_ref='8iops'"
require_failure
identity -c "update core.organization_members set membership_source='manual' where tenant_ref='8iops'"
identity -c "update core.organizations set personal_owner_id=null where kind='personal'"
require_failure
identity -c "update core.organizations set personal_owner_id=(select user_id from core.organization_members where tenant_ref='8iops') where kind='personal'"
identity -c "create or replace function core.can_manage_org(subject uuid,org text,owner_only boolean) returns boolean language sql stable as 'select false'"
require_failure
identity -c "create or replace function core.can_manage_org(subject uuid,org text,owner_only boolean) returns boolean language sql stable as 'select true'"
sql -c "update billing.entitlements set status='revoked' where service_ref='8iops/tool-catalog.v1'"
require_failure
sql -c "update billing.entitlements set status='active'"
sql -c "update bifurcate.tool_revisions set lifecycle='draft' where definition->>'toolRef'='tool://8iops/agent-directory'"
require_failure
sql -c "update bifurcate.tool_revisions set lifecycle='published'"
[[ $(count_target) == 0 ]]
# Simulate a supplier trigger suppressing one row. Neither approval may survive.
sql <<'SQL'
create function public.skip_catalog() returns trigger language plpgsql as $$
 begin
  if exists(select from bifurcate.tool_publications where publication_ref=new.publication_ref and slug='eighti-tool-catalog')
  then return null; end if;
  return new;
 end $$;
create trigger skip_catalog before insert on bifurcate.tool_audiences for each row execute function public.skip_catalog();
SQL
require_failure
[[ $(count_target) == 0 ]]
sql -c "drop trigger skip_catalog on bifurcate.tool_audiences"
run_decision apply
[[ $(count_target) == 2 ]]
stamp() { sql -Atc "select md5(jsonb_agg(to_jsonb(a) order by audience_ref)::text) from bifurcate.tool_audiences a"; }
original=$(stamp)
run_decision apply
[[ $(stamp) == "$original" && $(snapshot) == "$before" ]]
sql -c "update bifurcate.tool_audiences set state='revoked',revoked_at=now() where target_org_ref='re8ch' and audience_ref=(select min(audience_ref) from bifurcate.tool_audiences where target_org_ref='re8ch')"
revoked=$(stamp)
require_failure
[[ $(stamp) == "$revoked" ]]
echo 'Re8ch 8i audience isolation and replay checks passed'
