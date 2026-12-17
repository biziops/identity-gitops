begin;
set local role re8ch_billing_migrator;
create or replace function bifurcate_api.resolve_tool_invocation(p_binding_ref text, p_active_org_ref text)
returns table(binding_ref text, tool_ref text, active_org_ref text, owner_org_ref text,
  provider_audience text, allowed_scopes jsonb, max_ttl_seconds integer)
language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  select b.binding_ref, b.tool_ref, p_active_org_ref, b.owner_org_ref,
         b.provider_audience, b.allowed_scopes, 300
    from bifurcate.ready_tool_bindings b
   where b.binding_ref = p_binding_ref
     and b.active_org_ref = p_active_org_ref
     -- PostgreSQL limits regex repetition counts to 255.
     and b.tool_ref ~ '^[a-z][a-z0-9+.-]*://[^[:space:]]+$'
     and length(b.tool_ref) - strpos(b.tool_ref, '://') - 2 between 1 and 512
     and length(b.provider_audience) between 1 and 512
     and jsonb_typeof(b.allowed_scopes) = 'array'
     and jsonb_array_length(b.allowed_scopes) between 1 and 16;
$$;
revoke all on function bifurcate_api.resolve_tool_invocation(text,text) from public;
grant execute on function bifurcate_api.resolve_tool_invocation(text,text) to billing_commerce_runtime;
commit;
