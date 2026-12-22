-- Apply after tool-publication-authority.sql in re8ch_billing.
begin;
set local role re8ch_billing_migrator;

create or replace function bifurcate_api.active_openapi_operations(org text)
returns table (binding_ref text, revision_ref text, owner_org_ref text, tool_ref text,
  audience text, scopes jsonb, operation_id text, method text, path text,
  description text, input_schema jsonb, definition_sha256 text)
language sql stable security definer set search_path=pg_catalog,pg_temp as $$
  with candidates as (
    select b.binding_ref,b.revision_ref,b.owner_org_ref,b.tool_ref,b.provider_audience,
      b.allowed_scopes,substr(a.tool_name,5) operation_id,m.method,p.path,r.definition_sha256,
      r.definition->'openapi' doc,a.input_schema approved_schema
    from bifurcate.ready_tool_bindings b
    join bifurcate.tool_revisions r using(revision_ref)
    join bifurcate.active_mcp_catalog a on a.audience_org_ref=b.active_org_ref
      and a.owner_org_ref=b.active_org_ref and a.service_instance_ref=b.service_instance_ref
      and a.revision_definition->>'upstreamRevision'='sha256:'||r.definition_sha256
    join bifurcate.mcp_public_bindings pb on pb.server_ref=a.server_ref
      and pb.enabled and pb.owner_org_ref=a.owner_org_ref and pb.slug=a.slug
      and pb.service_instance_ref=a.service_instance_ref and pb.definition=a.revision_definition
    cross join lateral jsonb_each(case when jsonb_typeof(r.definition#>'{openapi,paths}')='object'
      then r.definition#>'{openapi,paths}' else '{}'::jsonb end) p(path,item)
    cross join (values ('get'),('post')) m(method)
    where b.active_org_ref=org and b.provider_kind='openapi'
      and a.revision_definition->>'endpoint' in ('https://tools.service.re8ch.com/tenant-plugin/mcp', 'https://db-rw.re8ch.com/catalog/v1/mcp')
      and a.tool_name ~ '^oas_[a-z][a-z0-9_]{0,58}$'
      and p.item->m.method->>'operationId'=substr(a.tool_name,5)
      and r.definition_sha256=encode(sha256(convert_to(r.definition::text,'UTF8')),'hex')
  ), ops as (
    select *, doc->'paths'->path->method op, count(*) over(partition by operation_id) copies
    from candidates
  )
  select binding_ref,revision_ref,owner_org_ref,tool_ref,provider_audience,op->'x-re8ch-scopes',
    operation_id,method,path,coalesce(op->>'summary',operation_id),
    case when method='get' then '{"type":"object","additionalProperties":false}'::jsonb
      else op #> '{requestBody,content,application/json,schema}' end, definition_sha256
  from ops where copies=1 and doc->>'openapi' like '3.1.%'
    and path ~ '^(/[a-zA-Z0-9_-]+)+$'
    and approved_schema=case when method='get' then '{"type":"object","additionalProperties":false}'::jsonb
      else op #> '{requestBody,content,application/json,schema}' end
    and tool_ref ~ '^[a-z][a-z0-9+.-]*://[^[:space:]]+$' and length(substr(tool_ref,strpos(tool_ref,'://')+3))<=512
    and (select count(*) between 1 and 16 and bool_and(jsonb_typeof(v)='string'
      and v#>>'{}' ~ '^[a-z][a-z0-9:._/-]{0,127}$')
      from jsonb_array_elements(case when jsonb_typeof(op->'x-re8ch-scopes')='array'
        then op->'x-re8ch-scopes' else '[]'::jsonb end) v)
    and doc->'servers'=jsonb_build_array(jsonb_build_object('url',provider_audience))
    and provider_audience ~ '^https://(api|[a-z0-9][a-z0-9-]*[.]service)[.]re8ch[.]com$'
    and op->>'operationId'=operation_id
    and jsonb_typeof(op->'x-re8ch-scopes')='array'
    and op->'x-re8ch-scopes' <> '[]'::jsonb
    and allowed_scopes @> (op->'x-re8ch-scopes')
    and not (op ?| array['parameters','servers','$ref'])
    and not ((doc->'paths'->path) ?| array['parameters','servers','$ref'])
    and ((method='get' and not op ? 'requestBody') or
      (method='post' and op #>> '{requestBody,content,application/json,schema,type}'='object'))
  order by operation_id;
$$;

revoke all on function bifurcate_api.active_openapi_operations(text) from public;
grant execute on function bifurcate_api.active_openapi_operations(text) to billing_commerce_runtime;
create or replace function bifurcate_api.openapi_revision_ready(tenant text,rev text)
returns boolean language sql stable security definer set search_path=pg_catalog,pg_temp as $$
  select not exists (
    select from bifurcate.mcp_revision_tools rt join bifurcate.mcp_tools t using(tool_ref,server_ref,owner_org_ref)
    where rt.revision_ref=rev and rt.owner_org_ref=tenant and left(t.tool_name,4)='oas_'
      and not exists (
        select from bifurcate.active_mcp_catalog a
        join bifurcate_api.active_openapi_operations(tenant) o
          on 'oas_'||o.operation_id=a.tool_name
          and 'sha256:'||o.definition_sha256=a.revision_definition->>'upstreamRevision'
          and o.input_schema=a.input_schema
        where a.revision_ref=rev and a.audience_org_ref=tenant and a.tool_ref=t.tool_ref
          and a.revision_definition->>'endpoint' in ('https://tools.service.re8ch.com/tenant-plugin/mcp', 'https://db-rw.re8ch.com/catalog/v1/mcp')
      )
  );
$$;
revoke all on function bifurcate_api.openapi_revision_ready(text,text) from public;

-- Activation writes the pointer before setting lifecycle, even on replacement.
create or replace function bifurcate.check_openapi_activation() returns trigger
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
begin
  if exists (select from bifurcate.mcp_active_revisions a where a.server_ref=new.server_ref
    and not bifurcate_api.openapi_revision_ready(a.owner_org_ref,a.revision_ref)) then
    raise exception 'OpenAPI operation missing, mismatched or ambiguous' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function bifurcate.check_openapi_activation() from public;
create or replace trigger check_openapi_activation after update of lifecycle on bifurcate.mcp_servers
for each row when (new.lifecycle='active') execute function bifurcate.check_openapi_activation();
create or replace trigger public_binding_notify after insert or update or delete
on bifurcate.mcp_public_bindings for each row execute function bifurcate.notify_mcp_catalog_change();

create or replace function bifurcate.notify_openapi_binding() returns trigger
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
begin
  if tg_op <> 'INSERT' and old.provider_kind='openapi' then
    perform pg_notify('re8ch_mcp_catalog',encode(sha256(convert_to(old.owner_org_ref,'UTF8')),'hex'));
  end if;
  if tg_op <> 'DELETE' and new.provider_kind='openapi' then
    perform pg_notify('re8ch_mcp_catalog',encode(sha256(convert_to(new.owner_org_ref,'UTF8')),'hex'));
  end if;
  return null;
end $$;
revoke all on function bifurcate.notify_openapi_binding() from public;
create or replace trigger openapi_binding_notify after insert or update or delete
on bifurcate.tool_bindings for each row execute function bifurcate.notify_openapi_binding();
commit;
