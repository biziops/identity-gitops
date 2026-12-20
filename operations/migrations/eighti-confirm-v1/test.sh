#!/usr/bin/env bash
# Reuse the isolated paired databases and exact supplier drafts.
source operations/migrations/eighti-resolver-v1/test.sh
sql <<'SQL'
create role supabase_admin login;
create role eighti_owner;
grant eighti_owner to supabase_admin with admin true, inherit false, set false;
grant re8ch_billing_migrator to supabase_admin;
grant billing_commerce_runtime to re8ch_billing_migrator with admin option;
create schema commerce_api authorization re8ch_billing_migrator;
grant usage on schema commerce_api to billing_commerce_runtime;
create schema eighti authorization eighti_owner;
set role eighti_owner;
create table eighti.operations(tenant text,subject text,method text,path text,state text,status int,finished_at timestamptz,response jsonb,operation_id text);
reset role;
SQL
sql -d re8ch_identity -c 'grant usage on schema core,auth to supabase_admin; grant select on all tables in schema core,auth to supabase_admin'
for migration in audience-v3 notifications-v1 public-v1 openapi-v1 provider-v1 native-mcp-v1 approval-v1; do
 sql -f "operations/migrations/catalog-$migration/migration.sql"
done
python3 -c "import runpy;print(runpy.run_path('operations/migrations/eighti-confirm-v1/release.py')['render']())" > "$PGHOST/confirm.sql"
confirm() { sql -U supabase_admin -f "$PGHOST/confirm.sql"; }
if confirm; then exit 1; fi
sql <<'SQL'
insert into eighti.operations
 select '8iops',created_by_subject::text,'GET',case slug when 'eighti-directory' then '/v1/agents' else '/v1/catalog' end,
 'Completed',200,now(),jsonb_build_object('operationId',slug,'result',jsonb_build_object('organizationRef','8iops')),slug
 from bifurcate.tool_publications;
SQL
confirm
test "$(sql -Atc "select count(*) from bifurcate.mcp_public_bindings where enabled")" = 2
test "$(sql -Atc "select count(*) from billing.service_resources where healthy")" = 0
if confirm; then exit 1; fi

# Exercise both exact submissions, withdrawal, then replacement with the previous revision precondition.
for batch in input restore; do
sql -Atf "operations/migrations/eighti-confirm-v1/commerce-$batch.sql" > "$PGHOST/inputs"
sql -v inputs="$(cat "$PGHOST/inputs")" <<'SQL'
select set_config('test.inputs',:'inputs',false) is not null;
select set_config('test.manager',configured_by::text,false) is not null from bifurcate.catalog_owner_review;
set role billing_commerce_runtime;
do $$
declare a uuid:=current_setting('test.manager')::uuid; action text; p jsonb; result jsonb;
begin
 for p in select value from jsonb_each(current_setting('test.inputs')::jsonb)
 loop
 foreach action in array (case when p#>>'{submit,revisionNumber}'='1'
  then array['submit','request','validate','approve','publish','activate','status','withdraw','status']
  else array['submit','request','validate','approve','publish','activate','status'] end)
 loop
 result:=commerce_api.mcp_catalog_action('8iops',a,action,p->action);
 if action='status' then
   assert (result->>'active')::boolean is not distinct from (result->>'state'='published');
 end if;
 end loop;
 end loop;
end $$;
SQL

 count="$(sql -Atc "select count(*) from bifurcate_api.active_openapi_operations('8iops')")"
 if [ "$batch" = input ]; then test "$count" = 0; else test "$count" = 2; fi
 test "$(sql -Atc "select count(*) from bifurcate_api.active_openapi_operations('other')")" = 0
done
