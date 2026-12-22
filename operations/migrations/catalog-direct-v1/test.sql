\set test_endpoint https://db-rw.re8ch.com/catalog/v1/mcp
\ir ../catalog-openapi-v1/test.sql
\set test_endpoint https://db-rw.re8ch.com/catalog/v1/mcp/other
begin;
\ir ../catalog-openapi-v1/publish.sql
set local role billing_commerce_runtime;
do $$
begin
 begin
  perform commerce_api.mcp_catalog_action('org_one','22222222-2222-2222-2222-222222222222','activate',
      '{"registrationRef":"mcpreg_44444444444444444444444444444444"}'::jsonb);
  raise exception 'accepted unreviewed endpoint';
 exception when check_violation then null; end;
 assert not exists(select from bifurcate_api.active_openapi_operations('org_one'));
end $$;
rollback;
\unset test_endpoint
begin;
\ir ../catalog-openapi-v1/publish.sql
do $$
declare
  srv text := 'mcpsrv_'||repeat('9',32);
  d text := (select definition_sha256 from bifurcate.tool_revisions where revision_ref='toolrev_'||repeat('1',32));
begin
  assert bifurcate.prebind_openapi_service('org_one',srv,'demo','service://org_one/supabase-mcp',
    'toolbind_'||repeat('4',32),'binding://demo','https://demo.service.re8ch.com',d);
  assert exists(select from bifurcate.mcp_public_bindings where server_ref=srv and
    definition->>'endpoint'='https://db-rw.re8ch.com/catalog/v1/mcp');
  update bifurcate.mcp_public_bindings set definition=jsonb_set(definition,'{endpoint}',
    '"https://tools.service.re8ch.com/tenant-plugin/mcp"') where server_ref=srv;
  assert not bifurcate.prebind_openapi_service('org_one',srv,'demo','service://org_one/supabase-mcp',
    'toolbind_'||repeat('4',32),'binding://demo','https://demo.service.re8ch.com',d);
end $$;
rollback;
