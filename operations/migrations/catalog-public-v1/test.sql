-- Disposable PostgreSQL only. Run from this directory.
begin;
\set payload `python3 -c "import json;print(json.load(open('../catalog-audience-v3/fixture.json'))['submission'].replace(chr(10),' '))"`
select set_config('test.payload',(:payload)::text,true) is not null;
insert into bifurcate.mcp_public_bindings
select 'org_one',p->>'serverRef',p->>'serviceInstanceRef',p->>'slug',p->'definition',true
from (select current_setting('test.payload')::jsonb p) t;
select coalesce(current_setting('test.own_review',true)='yes',false) as own_review \gset
\if :own_review
set local role re8ch_billing_migrator;
select bifurcate.configure_owner_review('org_one','11111111-1111-1111-1111-111111111111');
select set_config('test.own_review','yes',true);
\endif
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
 if current_setting('test.own_review',true)='yes' then
  b:=a;
 else
 begin
  perform commerce_api.mcp_catalog_action('org_one',a,'approve',r);
  raise exception 'self approval';
 exception when insufficient_privilege then null; end;
 end if;
 perform commerce_api.mcp_catalog_action('org_one',b,'approve',r);
 perform commerce_api.mcp_catalog_action('org_one',b,'publish',r);
 perform commerce_api.mcp_catalog_action('org_one',b,'activate',r);
 assert commerce_api.mcp_catalog_action('org_one',a,'status',r)->>'active'='true';
 assert exists(select from bifurcate.active_mcp_catalog where audience_org_ref='org_one');
 perform commerce_api.mcp_catalog_action('org_one',b,'withdraw',r||'{"reason":"cleanup"}');
 assert commerce_api.mcp_catalog_action('org_one',a,'status',r)->>'active'='false';
 assert not exists(select from bifurcate.active_mcp_catalog where audience_org_ref='org_one');
end $$;
rollback;
