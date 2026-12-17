-- Disposable database only. Exercise the actual resolver with boundary inputs.
begin;
create or replace view bifurcate.ready_tool_bindings as
select b.binding_ref, b.installation_ref, b.owner_org_ref as active_org_ref,
       b.owner_org_ref,b.service_instance_ref,b.service_binding_ref,b.provider_kind,
       i.publication_ref,i.revision_ref,r.definition->>'toolRef' as tool_ref,
       r.definition->>'providerAudience' as provider_audience,
       r.definition->'allowedScopes' as allowed_scopes
from bifurcate.tool_bindings b join bifurcate.tool_installations i using(installation_ref)
join bifurcate.tool_revisions r using(revision_ref)
where false
union all
select 'toolbind_'||lpad(n::text,32,'0'),null,'example','example',null,null,'mcp',
       null,null,'tool://'||repeat('a',n),'https://example.org','["read"]'::jsonb
from unnest(array[0,1,512,513]) n;
set local role billing_commerce_runtime;
do $$
declare n integer;
begin
  foreach n in array array[0,1,512,513] loop
    assert (select count(*) from bifurcate_api.resolve_tool_invocation(
      'toolbind_'||lpad(n::text,32,'0'),'example')) = case when n in (1,512) then 1 else 0 end;
  end loop;
end $$;
rollback;
