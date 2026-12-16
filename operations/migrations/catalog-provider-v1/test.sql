begin;
\ir ../catalog-openapi-v1/publish.sql
grant usage on schema bifurcate to re8ch_catalog_migrator;
grant execute on function bifurcate.valid_mcp_upstream_definition(jsonb), bifurcate.mcp_payload_has_no_sensitive_keys(jsonb) to re8ch_catalog_migrator;
grant select on bifurcate.ready_tool_bindings to re8ch_catalog_migrator;
grant select (revision_ref,definition,definition_sha256) on bifurcate.tool_revisions to re8ch_catalog_migrator;
grant select,insert,update on bifurcate.mcp_public_bindings to re8ch_catalog_migrator;
set local role re8ch_catalog_migrator;
do $$
declare
  srv text := 'mcpsrv_'||repeat('9',32);
  ref text := 'service://org_one/supabase-mcp';
  b text := 'toolbind_'||repeat('4',32);
  a text := 'https://demo.service.re8ch.com';
  d text := (select definition_sha256 from bifurcate.tool_revisions where revision_ref='toolrev_'||repeat('1',32));
begin
  assert not has_function_privilege('billing_commerce_runtime',
    'bifurcate.prebind_openapi_service(text,text,text,text,text,text,text,text)','EXECUTE');
  assert bifurcate.prebind_openapi_service('org_one',srv,'demo',ref,b,'binding://demo',a,d);
  assert not bifurcate.prebind_openapi_service('org_one',srv,'demo',ref,b,'binding://demo',a,d);
  begin
    perform bifurcate.prebind_openapi_service('org_two',srv,'demo',ref,b,'binding://demo',a,d);
    raise exception 'foreign tenant accepted';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.prebind_openapi_service('org_one',srv,'demo',ref,b,'binding://wrong',a,d);
    raise exception 'wrong resolver accepted';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.prebind_openapi_service('org_one',srv,'demo',ref,b,'binding://demo',a,repeat('0',64));
    raise exception 'stale revision accepted';
  exception when insufficient_privilege then null; end;
  update bifurcate.mcp_public_bindings set enabled=false where server_ref=srv;
  begin
    perform bifurcate.prebind_openapi_service('org_one',srv,'demo',ref,b,'binding://demo',a,d);
    raise exception 'binding reactivated';
  exception when raise_exception then
    if sqlerrm <> 'conflicting or disabled binding' then raise; end if;
  end;
end $$;
rollback;
