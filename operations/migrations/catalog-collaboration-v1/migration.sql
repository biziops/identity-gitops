-- Private RPC consumed by invocation_token_issuer.py after User Hub verification.
-- Preserve the collaboration:// and ready_tool_bindings contract. Read both
-- decisions for every invocation, without creating a grant or returning a credential.
begin;
set local role re8ch_billing_migrator;
set local lock_timeout='2s';
set local statement_timeout='15s';

-- Resolve references at installation time too. A missing authority must abort
-- this transaction instead of publishing a broken PostgREST route.
select ref,tenant,subject,workload_subject,scopes,state,expires,provider_credential_ref
  from tenant_runtime.collaboration_connections where false;
select provider_kind,active_org_ref,tool_ref,owner_org_ref,provider_audience,allowed_scopes
  from bifurcate.ready_tool_bindings where false;

create or replace function invocation_api.resolve_collaboration_invocation(
  p_binding_ref text, p_active_org_ref text, p_verified_subject uuid,
  p_tool_ref text, p_requested_scopes jsonb)
returns table(binding_ref text,tool_ref text,active_org_ref text,owner_org_ref text,
              provider_audience text,allowed_scopes jsonb,max_ttl_seconds integer)
language plpgsql security definer stable strict
set search_path=pg_catalog,pg_temp as $$
declare
  granted jsonb;
  provider record;
begin
  if (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'iss')
       is distinct from 'tenant-invocation-credential-rotator'
     or p_verified_subject='00000000-0000-0000-0000-000000000000'::uuid
     or p_active_org_ref !~ '^[a-z0-9][a-z0-9_-]{0,127}$'
     or p_binding_ref !~ '^collaboration://[a-f0-9]{32}$'
     or p_tool_ref !~ '^[a-z][a-z0-9+.-]*://[^[:space:]]+$' or length(p_tool_ref)>512
     or jsonb_typeof(p_requested_scopes)<>'array' then return; end if;
  if jsonb_array_length(p_requested_scopes) not between 1 and 16
     or exists(select from jsonb_array_elements(p_requested_scopes) s
               where jsonb_typeof(s)<>'string' or s #>> '{}' !~ '^[a-z][a-z0-9:._/-]{0,127}$')
     or (select count(distinct s) from jsonb_array_elements(p_requested_scopes) s)
         <>jsonb_array_length(p_requested_scopes) then return; end if;

  select c.scopes::jsonb,least(300,floor(c.expires-extract(epoch from statement_timestamp())))::integer
    into strict granted,max_ttl_seconds
    from tenant_runtime.collaboration_connections c
   where c.ref=p_binding_ref and c.tenant=p_active_org_ref
     and (c.subject=p_verified_subject::text or c.workload_subject=p_verified_subject::text)
     and c.state='Ready' and c.expires>extract(epoch from statement_timestamp())
     and c.provider_credential_ref ~ ('^credential://stalwart/'||p_active_org_ref||'/[a-f0-9]{32}$');
  if max_ttl_seconds<1 or jsonb_typeof(granted) is distinct from 'array'
     or not granted @> p_requested_scopes then return; end if;

  select b.owner_org_ref,b.provider_audience,b.allowed_scopes into strict provider
    from bifurcate.ready_tool_bindings b
   where b.active_org_ref=p_active_org_ref and b.tool_ref=p_tool_ref and b.provider_kind='stalwart';
  if coalesce(provider.owner_org_ref,'') !~ '^[a-z0-9][a-z0-9_-]{0,127}$'
     or length(coalesce(provider.provider_audience,'')) not between 1 and 512
     or jsonb_typeof(provider.allowed_scopes) is distinct from 'array'
     or not provider.allowed_scopes @> p_requested_scopes then return; end if;
  return query select p_binding_ref,p_tool_ref,p_active_org_ref,provider.owner_org_ref,
                      provider.provider_audience,p_requested_scopes,max_ttl_seconds;
exception when no_data_found or too_many_rows or invalid_text_representation then return;
end $$;
revoke all on function invocation_api.resolve_collaboration_invocation(text,text,uuid,text,jsonb) from public;
grant execute on function invocation_api.resolve_collaboration_invocation(text,text,uuid,text,jsonb) to billing_commerce_runtime;
notify pgrst, 'reload schema';
commit;
