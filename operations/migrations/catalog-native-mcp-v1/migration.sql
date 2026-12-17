-- Resolve the upstream exclusively from a published, installed native MCP.
begin;
set local role re8ch_billing_migrator;
create or replace function bifurcate.prebind_native_mcp(
  tenant text, server_id text, service_slug text, ready_binding text,
  resolver_ref text, revision_digest text
) returns boolean language plpgsql security invoker
set search_path = pg_catalog, pg_temp as $$
declare
  upstream jsonb;
  service_ref text := 'service://'||tenant||'/'||service_slug;
begin
  select jsonb_build_object(
    'class','integration.mcp.managed.v1','protocol','streamable-http',
    'endpoint',b.provider_audience||'/mcp',
    'upstreamRevision',r.definition->>'upstreamRevision',
    'authMode','binding-reference','bindingRef',b.service_binding_ref,
    'health','ready','meters',jsonb_build_object('requests','request'),'shared',false)
  into strict upstream
  from bifurcate.ready_tool_bindings b
  join bifurcate.tool_revisions r using(revision_ref)
  where b.active_org_ref=tenant and b.owner_org_ref=tenant and tenant<>'admin'
    and b.provider_kind='mcp' and b.binding_ref=ready_binding
    and b.tool_ref='tool://'||tenant||'/'||service_slug
    and b.service_instance_ref=service_ref and b.service_binding_ref=resolver_ref
    and starts_with(resolver_ref,'binding://'||tenant||'/')
    and b.provider_audience ~ '^https://[a-z0-9][a-z0-9-]*[.]apps[.]re8ch[.]com$'
    and starts_with(b.provider_audience,'https://'||tenant||'-')
    and r.definition->>'endpoint'=b.provider_audience||'/mcp'
    and r.definition->>'protocol'='streamable-http'
    and r.definition->>'upstreamRevision' ~ '^sha256:[a-f0-9]{64}$'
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
  raise exception 'requires one ready native MCP binding' using errcode='42501';
end $$;
revoke all on function bifurcate.prebind_native_mcp(text,text,text,text,text,text)
  from public,billing_commerce_runtime;
grant execute on function bifurcate.prebind_native_mcp(text,text,text,text,text,text)
  to re8ch_catalog_migrator;
commit;
