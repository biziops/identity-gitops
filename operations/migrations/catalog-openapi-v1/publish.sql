\if :{?test_endpoint}
\else
\set test_endpoint https://tools.service.re8ch.com/tenant-plugin/mcp
\endif
-- Disposable PostgreSQL only. Run from this directory.
insert into bifurcate.tool_publications(publication_ref,owner_org_ref,slug,display_name,lifecycle,created_by_subject)
values ('toolpub_demo0001','publisher','demo','Demo','published',gen_random_uuid());

with spec as (select '{
  "toolRef":"tool://publisher/demo",
  "providerAudience":"https://demo.service.re8ch.com",
  "allowedScopes":["demo.read","demo.write"],
  "openapi":{"openapi":"3.1.0","servers":[{"url":"https://demo.service.re8ch.com"}],
    "paths":{"/v1/check":{"post":{"operationId":"demo_check","summary":"Run a check","x-re8ch-scopes":["demo.read"],
       "requestBody":{"content":{"application/json":{"schema":{"type":"object","additionalProperties":false,"required":["value"],"properties":{"value":{"type":"string"}}}}}},
       "responses":{"200":{"description":"OK"}}}}}}
}'::jsonb as doc)
insert into bifurcate.tool_revisions(revision_ref,publication_ref,revision_number,definition,definition_sha256,lifecycle,created_by_subject)
select 'toolrev_'||repeat('1',32),'toolpub_demo0001',1,doc,encode(sha256(convert_to(doc::text,'UTF8')),'hex'),'published',gen_random_uuid() from spec;
insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,state,requested_by_subject,approved_by_subject,approved_at)
values ('toolaud_'||repeat('2',32),'toolpub_demo0001','org_one','organization','active',gen_random_uuid(),gen_random_uuid(),now());
insert into bifurcate.tool_installations(installation_ref,audience_ref,publication_ref,installed_org_ref,revision_ref,state,installed_by_subject,installed_at)
values ('toolins_'||repeat('3',32),'toolaud_'||repeat('2',32),'toolpub_demo0001','org_one','toolrev_'||repeat('1',32),'installed',gen_random_uuid(),now());
insert into bifurcate.tool_bindings(binding_ref,installation_ref,owner_org_ref,service_instance_ref,service_binding_ref,provider_kind,state,ready_at)
values ('toolbind_'||repeat('4',32),'toolins_'||repeat('3',32),'org_one','service://org_one/supabase-mcp','binding://demo','openapi','ready',now());

\set payload `python3 -c "import json;print(json.load(open('../catalog-audience-v3/fixture.json'))['submission'].replace(chr(10),' '))"`
with spec as (select definition#>'{openapi,paths,/v1/check,post,requestBody,content,application/json,schema}' as schema,
 jsonb_set(jsonb_set((:payload)->'definition','{endpoint}',to_jsonb(:'test_endpoint'::text)),
 '{upstreamRevision}',to_jsonb('sha256:'||definition_sha256)) d from bifurcate.tool_revisions)
select set_config('test.payload',((:payload)||jsonb_build_object('definition',d,
 'definitionSha256',bifurcate.mcp_json_sha256(d),'tools',jsonb_build_array(
 ((:payload)#>'{tools,0}')||jsonb_build_object('name','oas_demo_check','inputSchema',schema,
 'schemaSha256',bifurcate.mcp_json_sha256(schema)))))::text,true) is not null from spec;
insert into bifurcate.mcp_public_bindings
select 'org_one',p->>'serverRef',p->>'serviceInstanceRef',p->>'slug',p->'definition',true
from (select current_setting('test.payload')::jsonb p) t;
set local role billing_commerce_runtime;
do $$
declare
 p jsonb:=current_setting('test.payload')::jsonb;
 a uuid:='11111111-1111-1111-1111-111111111111';
 b uuid:='22222222-2222-2222-2222-222222222222';
 r jsonb:='{"registrationRef":"mcpreg_44444444444444444444444444444444"}';
 q jsonb:=r||jsonb_build_object('serverRef',p->>'serverRef','revisionRef',p->>'revisionRef',
 'operationKey','catalog-test-create','requestSha256',repeat('a',64),'oauthClientRef',p#>>'{definition,bindingRef}');
 bad jsonb;
begin
 foreach bad in array array[jsonb_set(p,'{audienceOrgRefs}','["org_two"]'),
     jsonb_set(p,'{definition,endpoint}','"https://example.invalid/mcp"')] loop
  begin
   perform commerce_api.mcp_catalog_action('org_one',a,'submit',bad);
   raise exception 'accepted foreign payload';
  exception when insufficient_privilege then null; end;
 end loop;
 perform commerce_api.mcp_catalog_action('org_one',a,'submit',p);
 perform commerce_api.mcp_catalog_action('org_one',a,'request',q);
 assert commerce_api.mcp_catalog_action('org_one',a,'request',q)->>'idempotentReplay'='true';
 begin
  perform commerce_api.mcp_catalog_action('org_two',a,'status',r);
  raise exception 'foreign access';
 exception when insufficient_privilege then null; end;
 perform commerce_api.mcp_catalog_action('org_one',a,'validate',r);
 begin
  perform commerce_api.mcp_catalog_action('org_one',a,'approve',r);
  raise exception 'self approval';
 exception when insufficient_privilege then null; end;
 perform commerce_api.mcp_catalog_action('org_one',b,'approve',r);
 perform commerce_api.mcp_catalog_action('org_one',b,'publish',r);
end $$;
reset role;
