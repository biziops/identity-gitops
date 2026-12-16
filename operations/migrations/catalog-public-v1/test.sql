-- Disposable PostgreSQL only. Run from this directory.
begin;
\set payload `python3 -c "import json;print(json.load(open('../catalog-audience-v3/fixture.json'))['submission'].replace(chr(10),' '))"`
select set_config('test.payload',(:payload)::text,true) is not null;
insert into bifurcate.mcp_public_bindings
select 'org_one',p->>'serverRef',p->>'serviceInstanceRef',p->>'slug',p->'definition',true
from (select current_setting('test.payload')::jsonb p) t;
insert into bifurcate.mcp_public_bindings
select 'org_one','mcpsrv_'||repeat('9',32),'service://org_one/echo','echo',p->'definition',true
from (select current_setting('test.payload')::jsonb p) t;
-- Reject the second half of registration after the new revision has been inserted.
alter table bifurcate.mcp_catalog_registrations add constraint test_failure check (operation_key <> 'simulate-failure');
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
 result jsonb;
 spec jsonb:='{"name":"supabase","operationKey":"register-demo","revisionNumber":2,"tools":[{"name":"list_tables","inputSchema":{"type":"object"}}]}';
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
 perform commerce_api.mcp_catalog_action('org_one',b,'activate',r);
 assert commerce_api.mcp_catalog_action('org_one',a,'status',r)->>'active'='true';
 assert exists(select from bifurcate.active_mcp_catalog where audience_org_ref='org_one');
 perform commerce_api.mcp_catalog_action('org_one',b,'withdraw',r||'{"reason":"cleanup"}');
 assert commerce_api.mcp_catalog_action('org_one',a,'status',r)->>'active'='false';
 assert not exists(select from bifurcate.active_mcp_catalog where audience_org_ref='org_one');
 begin
  perform commerce_api.mcp_catalog_action('org_two',a,'register',spec);
  raise exception 'foreign binding accepted';
 exception when no_data_found then null; end;
 begin
  perform commerce_api.mcp_catalog_action('org_one',a,'register',spec||'{"endpoint":"https://example.invalid"}');
  raise exception 'URL override accepted';
 exception when invalid_parameter_value then null; end;
 result:=commerce_api.mcp_catalog_action('org_one',a,'register',spec);
 assert result->>'state'='requested' and result->>'idempotentReplay'='false';
 assert commerce_api.mcp_catalog_action('org_one',a,'register',spec)=result||'{"idempotentReplay":true}';
 begin
  perform commerce_api.mcp_catalog_action('org_one',b,'register',spec);
  raise exception 'actor changed';
 exception when unique_violation then null; end;
 begin
  perform commerce_api.mcp_catalog_action('org_one',a,'register',spec||'{"revisionNumber":3}');
  raise exception 'changed payload accepted';
 exception when unique_violation then null; end;
 r:=jsonb_build_object('registrationRef',result->>'registrationRef');
 perform commerce_api.mcp_catalog_action('org_one',a,'validate',r);
 perform commerce_api.mcp_catalog_action('org_one',b,'approve',r);
 perform commerce_api.mcp_catalog_action('org_one',b,'publish',r);
 perform commerce_api.mcp_catalog_action('org_one',b,'activate',r||jsonb_build_object('expectedActiveRevisionRef',p->>'revisionRef'));
 assert exists(select from bifurcate.active_mcp_catalog where audience_org_ref='org_one' and revision_ref=result->>'revisionRef');
 perform commerce_api.mcp_catalog_action('org_one',b,'withdraw',r||'{"reason":"cleanup"}');
 assert not exists(select from bifurcate.active_mcp_catalog where audience_org_ref='org_one');
 spec:='{"name":"echo","operationKey":"simulate-failure","revisionNumber":1,"tools":[{"name":"echo","inputSchema":{"type":"object"}}]}';
 begin
  perform commerce_api.mcp_catalog_action('org_one',a,'register',spec);
  raise exception 'second write should have failed';
 exception when check_violation then null; end;
 -- Reuse the same revision number. An orphaned first write would conflict.
 result:=commerce_api.mcp_catalog_action('org_one',a,'register',spec||'{"operationKey":"first-success"}');
 assert result->>'state'='requested';
 assert result->>'serverRef'='mcpsrv_'||repeat('9',32);
end $$;
rollback;
