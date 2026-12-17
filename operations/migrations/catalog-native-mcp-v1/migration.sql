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

-- The supplier verifies the operator, managed exposure, digest and resolver.
-- A plan does not reserve a name. Applying it cannot make a tool callable.
create or replace function bifurcate.stage_native_mcp(
  tenant text, manager uuid, service_slug text, origin text,
  image_digest text, required_scope text, resolver_ref text,
  expected_plan text default null
) returns jsonb language plpgsql security invoker
set search_path = pg_catalog, pg_temp as $$
declare
  service_ref text := 'service://'||tenant||'/'||service_slug;
  doc jsonb;
  digest text;
  plan jsonb;
  seal text;
  id text;
begin
  if current_user <> 're8ch_billing_migrator' or manager is null
     or manager='00000000-0000-0000-0000-000000000000'
     or coalesce(tenant,'') !~ '^[a-z0-9][a-z0-9-]{0,62}$' or tenant='admin'
     or coalesce(service_slug,'') !~ '^[a-z][a-z0-9-]{0,62}$'
     or coalesce(origin,'') !~ '^https://[a-z0-9][a-z0-9-]{0,62}[.]apps[.]re8ch[.]com$'
     or not starts_with(origin,'https://'||tenant||'-')
     or coalesce(image_digest,'') !~ '^sha256:[a-f0-9]{64}$'
     or coalesce(required_scope,'') !~ '^[a-z][a-z0-9_.:-]{0,95}$'
     or coalesce(resolver_ref,'') !~ '^binding://[a-z0-9-]+/[a-zA-Z0-9][a-zA-Z0-9_/.-]{0,191}$'
     or not starts_with(resolver_ref,'binding://'||tenant||'/') then
    raise exception 'invalid native MCP plan' using errcode='42501';
  end if;
  doc:=jsonb_build_object('toolRef','tool://'||tenant||'/'||service_slug,
    'providerAudience',origin,'endpoint',origin||'/mcp',
    'protocol','streamable-http','upstreamRevision',image_digest,
    'allowedScopes',jsonb_build_array(required_scope));
  digest:=encode(sha256(convert_to(doc::text,'UTF8')),'hex');
  plan:=jsonb_build_object('owner',tenant,'service',service_ref,'resolver',resolver_ref,
    'definition',doc,'definitionSha256',digest,'expected','absent');
  seal:=encode(sha256(convert_to((plan||jsonb_build_object('actor',manager))::text,'UTF8')),'hex');
  id:=left(seal,32);
  plan:=plan||jsonb_build_object('planSha256',seal,'publicationRef','toolpub_'||id,
    'bindingRef','toolbind_'||id);
  if expected_plan is null then
    if exists(select from bifurcate.tool_publications where owner_org_ref=tenant and slug=service_slug) then
      raise exception 'publication already exists' using errcode='23505';
    end if;
    return plan;
  end if;
  if expected_plan<>seal then
    raise exception 'stale native MCP plan' using errcode='42501';
  end if;

  insert into bifurcate.tool_publications(publication_ref,owner_org_ref,slug,display_name,created_by_subject)
    values('toolpub_'||id,tenant,service_slug,service_slug,manager)
    on conflict (owner_org_ref,slug) do nothing;
  if found then
    insert into bifurcate.tool_revisions(revision_ref,publication_ref,revision_number,definition,definition_sha256,created_by_subject)
      values('toolrev_'||id,'toolpub_'||id,1,doc,digest,manager);
    insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,requested_by_subject)
      values('toolaud_'||id,'toolpub_'||id,tenant,'organization',manager);
    insert into bifurcate.tool_installations(installation_ref,audience_ref,publication_ref,installed_org_ref,revision_ref,installed_by_subject)
      values('toolins_'||id,'toolaud_'||id,'toolpub_'||id,tenant,'toolrev_'||id,manager);
    insert into bifurcate.tool_bindings(binding_ref,installation_ref,owner_org_ref,service_instance_ref,service_binding_ref,provider_kind)
      values('toolbind_'||id,'toolins_'||id,tenant,service_ref,resolver_ref,'mcp');
  end if;
  perform from bifurcate.tool_publications p
    join bifurcate.tool_revisions r using(publication_ref)
    join bifurcate.tool_audiences a using(publication_ref)
    join bifurcate.tool_installations i using(publication_ref,revision_ref,audience_ref)
    join bifurcate.tool_bindings b using(installation_ref)
    where p.owner_org_ref=tenant and p.slug=service_slug and p.publication_ref='toolpub_'||id
      and p.created_by_subject=manager and p.lifecycle='draft'
      and r.revision_ref='toolrev_'||id and r.definition=doc and r.definition_sha256=digest
      and r.created_by_subject=manager and r.lifecycle='draft' and r.revision_number=1
      and a.audience_ref='toolaud_'||id and a.target_org_ref=tenant and a.state='pending_approval'
      and a.audience_kind='organization' and a.requested_by_subject=manager
      and i.installation_ref='toolins_'||id and i.installed_org_ref=tenant and i.state='pending'
      and i.installed_by_subject=manager and b.binding_ref='toolbind_'||id
      and b.owner_org_ref=tenant and b.service_instance_ref=service_ref and b.service_binding_ref=resolver_ref
      and b.provider_kind='mcp' and b.state='pending' for update;
  if not found then raise exception 'conflicting native MCP publication'; end if;
  return plan||jsonb_build_object('bindingState','pending');
end $$;
revoke all on function bifurcate.stage_native_mcp(text,uuid,text,text,text,text,text,text)
  from public,billing_commerce_runtime;
commit;
