-- Supplier release only. No grants to Commerce or tenant roles.
begin;
set local role re8ch_billing_migrator;
create or replace function bifurcate.prebind_openapi_service(
  tenant text, server_id text, service_slug text, service_ref text,
  ready_binding text, resolver_ref text, expected_audience text, revision_digest text
) returns boolean language plpgsql security invoker
set search_path = pg_catalog, pg_temp as $$
declare
  upstream jsonb;
begin
  -- Resolve the exact current provider binding, never a caller-selected endpoint.
  select jsonb_build_object(
    'class','integration.mcp.managed.v1','protocol','streamable-http',
    'endpoint','https://tools.service.re8ch.com/tenant-plugin/mcp',
    'upstreamRevision','sha256:'||r.definition_sha256,
    'authMode','binding-reference','bindingRef',b.service_binding_ref,
    'health','ready','meters',jsonb_build_object('requests','request'),'shared',false)
  into strict upstream
  from bifurcate.ready_tool_bindings b
  join bifurcate.tool_revisions r using(revision_ref)
  where b.active_org_ref=tenant and b.binding_ref=ready_binding
    and b.provider_kind='openapi' and b.service_instance_ref=service_ref
    and b.service_binding_ref=resolver_ref and resolver_ref like 'binding://%'
    and b.provider_audience=expected_audience
    and expected_audience ~ '^https://[a-z0-9][a-z0-9-]*[.]service[.]re8ch[.]com$'
    and r.definition#>'{openapi,servers}'=jsonb_build_array(jsonb_build_object('url',expected_audience))
    and r.definition_sha256=revision_digest
    and revision_digest=encode(sha256(convert_to(r.definition::text,'UTF8')),'hex');

  insert into bifurcate.mcp_public_bindings
    (owner_org_ref,server_ref,service_instance_ref,slug,definition,enabled)
  values(tenant,server_id,service_ref,service_slug,upstream,true)
  on conflict do nothing;
  if found then return true; end if;
  perform from bifurcate.mcp_public_bindings
    where server_ref=server_id and owner_org_ref=tenant and service_instance_ref=service_ref
      and slug=service_slug and definition=upstream and enabled for share;
  if not found then raise exception 'conflicting or disabled binding'; end if;
  return false;
exception when no_data_found or too_many_rows then
  raise exception 'requires a unique reviewed ready binding' using errcode='42501';
end $$;
revoke all on function bifurcate.prebind_openapi_service(text,text,text,text,text,text,text,text)
  from public,billing_commerce_runtime;
grant execute on function bifurcate.prebind_openapi_service(text,text,text,text,text,text,text,text)
  to re8ch_catalog_migrator;
commit;
