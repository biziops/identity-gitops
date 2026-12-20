#!/usr/bin/env bash
source operations/migrations/eighti-confirm-v1/test.sh
python3 -c "import runpy;print(runpy.run_path('operations/migrations/eighti-health-v1/release.py')['render']())" > "$PGHOST/health.sql"
sql <<'SQL'
alter table eighti.operations add primary key (operation_id);
set role eighti_owner;
\i operations/migrations/eighti-read-v1/007_delegated_reads.sql
reset role;
update eighti.operations set finished_at=clock_timestamp();
insert into eighti.delegated_read_usage(operation_id,issuer,request_id,tenant,owner_org,binding_ref,revision_ref,service_ref)
select p.slug,'test',gen_random_uuid(),'8iops','8iops',b.binding_ref,b.revision_ref,
 case p.slug when 'eighti-directory' then '8iops/agent-runtime.v1' else '8iops/tool-catalog.v1' end
 from bifurcate.ready_tool_bindings b join bifurcate.tool_publications p using(publication_ref);
update eighti.operations set status=403 where path='/v1/catalog';
SQL
health() { sql -U supabase_admin -f "$PGHOST/health.sql"; }
if health; then exit 1; fi
test "$(sql -Atc 'select count(*) from billing.service_resources where healthy')" = 0
sql -c "update eighti.operations set status=200 where path='/v1/catalog'"
health
test "$(sql -Atc 'select count(*) from billing.service_resources where healthy and verified_at is not null')" = 2
test "$(sql -Atc "select count(*) from billing.services where lifecycle='paused' and not provider_healthy")" = 2
if health; then exit 1; fi
