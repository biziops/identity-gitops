\set test_endpoint https://db-rw.re8ch.com/catalog/v1/mcp
\ir test.sql
\set test_endpoint https://db-rw.re8ch.com/catalog/v1/mcp/other
begin;
\ir publish.sql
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
