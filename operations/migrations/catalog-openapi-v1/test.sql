begin;
\ir publish.sql
set local role billing_commerce_runtime;
do $$
declare
 a uuid:='11111111-1111-1111-1111-111111111111';
 b uuid:='22222222-2222-2222-2222-222222222222';
 r jsonb:='{"registrationRef":"mcpreg_44444444444444444444444444444444"}';
begin
 assert not exists(select from bifurcate_api.active_openapi_operations('org_one'));
 reset role;
 update bifurcate.tool_bindings set service_instance_ref='service://wrong';
 set local role billing_commerce_runtime;
 begin
  perform commerce_api.mcp_catalog_action('org_one',b,'activate',r);
  raise exception 'accepted incorrect service instance';
 exception when check_violation then null; end;
 assert not exists(select from bifurcate.active_mcp_catalog);
 reset role;
 update bifurcate.tool_bindings set service_instance_ref='service://org_one/supabase-mcp';
 set local role billing_commerce_runtime;
 perform commerce_api.mcp_catalog_action('org_one',b,'activate',r);
 assert exists(select from bifurcate_api.active_openapi_operations('org_one') where operation_id='demo_check');
 assert not exists(select from bifurcate_api.active_openapi_operations('org_two'));
 reset role;
 update bifurcate.tool_bindings set service_instance_ref='service://wrong';
 set local role billing_commerce_runtime;
 assert commerce_api.mcp_catalog_action('org_one',a,'status',r)->>'active'='false';
 reset role;
 update bifurcate.tool_bindings set service_instance_ref='service://org_one/supabase-mcp';
 update bifurcate.mcp_public_bindings set enabled=false;
 set local role billing_commerce_runtime;
 assert not exists(select from bifurcate_api.active_openapi_operations('org_one'));
 reset role;
 update bifurcate.mcp_public_bindings set enabled=true;
 set local role billing_commerce_runtime;
 assert commerce_api.mcp_catalog_action('org_one',a,'status',r)->>'active'='true';
 assert exists(select from bifurcate.active_mcp_catalog where audience_org_ref='org_one');
 perform commerce_api.mcp_catalog_action('org_one',b,'withdraw',r||'{"reason":"cleanup"}');
 assert commerce_api.mcp_catalog_action('org_one',a,'status',r)->>'active'='false';
 assert not exists(select from bifurcate.active_mcp_catalog where audience_org_ref='org_one');
 assert not exists(select from bifurcate_api.active_openapi_operations('org_one'));
end $$;
rollback;
