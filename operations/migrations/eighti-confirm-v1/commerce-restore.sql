with exact as (
 select b.*,r.definition_sha256,p.server_ref,p.slug,p.definition,
        r.definition#>>array['openapi','paths',v.path,'get','operationId'] as op,
        r.definition#>>array['openapi','paths',v.path,'get','summary'] as summary,
        v.display_name,prior.revision_ref as previous, '{"type":"object","additionalProperties":false}'::jsonb as schema
 from bifurcate.ready_tool_bindings b
 join bifurcate.tool_revisions r using(revision_ref)
 join bifurcate.mcp_public_bindings p using(owner_org_ref,service_instance_ref)
 join bifurcate.mcp_active_revisions prior on prior.server_ref=p.server_ref and prior.owner_org_ref=p.owner_org_ref
 join bifurcate.mcp_catalog_registrations reg on reg.revision_ref=prior.revision_ref and reg.server_ref=p.server_ref and reg.state='revoked'
 join (values ('tool://8iops/agent-directory','/v1/agents','eighti-agent-directory','8i Agent Directory'),
              ('tool://8iops/tool-catalog','/v1/catalog','eighti-tool-catalog','8i Tool Catalog'))
        v(tool,path,slug,display_name) on b.tool_ref=v.tool and p.slug=v.slug
 where b.active_org_ref='8iops' and b.owner_org_ref='8iops' and p.enabled
  and p.definition->>'bindingRef'=b.service_binding_ref
  and p.definition->>'upstreamRevision'='sha256:'||r.definition_sha256
  and p.server_ref='mcpsrv_'||right(b.binding_ref,32)
  and b.provider_audience='https://eighti.service.re8ch.com'
), refs as (
 select *,left(encode(sha256(convert_to(server_ref||':'||definition_sha256||':1','UTF8')),'hex'),32) as toolid,
 left(encode(sha256(convert_to(server_ref||':'||definition_sha256||':2','UTF8')),'hex'),32) as id,
 jsonb_build_object('upstreamName',op,'description',summary) as td from exact
), submission as (
 select *, jsonb_build_object(
  'serverRef',server_ref,'slug',slug,'displayName',display_name,'serviceInstanceRef',service_instance_ref,
  'revisionRef','mcprev_'||id,'revisionNumber',2,'definition',definition,'definitionSha256',bifurcate.mcp_json_sha256(definition),
  'audienceOrgRefs',jsonb_build_array('8iops'),
  'tools',jsonb_build_array(jsonb_build_object('toolRef','mcptool_'||toolid,'name','oas_'||op,'inputSchema',schema,
    'schemaSha256',bifurcate.mcp_json_sha256(schema),'toolDefinition',td,'toolDefinitionSha256',bifurcate.mcp_json_sha256(td)))
 ) as submit from refs
), requests as (
 select *,jsonb_build_object('serverRef',server_ref,'registrationRef','mcpreg_'||id,'revisionRef','mcprev_'||id,
 'operationKey','eighti-'||id,'oauthClientRef',service_binding_ref) as request,
 jsonb_build_object('registrationRef','mcpreg_'||id) as ref from submission
)
select jsonb_object_agg(slug,jsonb_build_object('submit',submit,'request',request||jsonb_build_object('requestSha256',
 bifurcate.mcp_json_sha256(request)),'validate',ref,'approve',ref,'publish',ref,'activate',ref||jsonb_build_object('expectedActiveRevisionRef',previous),'status',ref,
 'withdraw',ref||jsonb_build_object('reason','8iops authorized revocation verification'))) from requests having count(*)=2;
