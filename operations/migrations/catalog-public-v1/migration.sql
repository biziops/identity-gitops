-- Requires catalog-audience-v3 and the existing Commerce PostgREST schema.
begin;
set local role re8ch_billing_migrator;

-- Provisioned only by the platform after verifying endpoint ownership and OAuth audience.
create table if not exists bifurcate.mcp_public_bindings (
  owner_org_ref bifurcate.identity_organization_ref not null check(owner_org_ref <> 'admin'),
  server_ref text primary key check(server_ref ~ '^mcpsrv_[a-f0-9]{32}$'),
  service_instance_ref text not null,
  slug text not null check(slug ~ '^[a-z][a-z0-9-]{0,62}$'),
  definition jsonb not null check(bifurcate.valid_mcp_upstream_definition(definition) is true
    and bifurcate.mcp_payload_has_no_sensitive_keys(definition)
    and not coalesce((definition->>'shared')::boolean,false)),
  enabled boolean not null default false,
  unique(owner_org_ref,slug)
);
revoke all on bifurcate.mcp_public_bindings from public,billing_commerce_runtime;

-- Only the authenticated service resolves p_owner and p_actor. No caller SQL or arbitrary URL.
create or replace function commerce_api.mcp_catalog_action(
  p_owner text,p_actor uuid,p_action text,p_input jsonb
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  reg bifurcate.mcp_catalog_registrations%rowtype;
  server_id text := p_input->>'serverRef';
  revision_id text := p_input->>'revisionRef';
  registration_id text := p_input->>'registrationRef';
  binding bifurcate.mcp_public_bindings%rowtype;
  reply record;
  target text;
  active_id text;
begin
  if p_owner is null or p_owner='admin' or p_actor is null or p_action is null
     or p_action not in ('submit','request','validate','approve','publish','activate','withdraw','status')
     or jsonb_typeof(p_input) is distinct from 'object' or octet_length(p_input::text)>1048576 then
    raise exception 'invalid catalog action' using errcode='22023';
  end if;
  if p_action not in ('submit','request') then
    if p_input - array['registrationRef','expectedActiveRevisionRef','reason'] <> '{}' then
      raise exception 'unexpected parameters' using errcode='22023';
    end if;
    select * into reg from bifurcate.mcp_catalog_registrations
      where owner_org_ref=p_owner and registration_ref=registration_id for update;
    if not found then raise exception 'registration unavailable' using errcode='42501'; end if;
    server_id:=reg.server_ref;
    revision_id:=reg.revision_ref;
  end if;
  select * into binding from bifurcate.mcp_public_bindings
    where server_ref=server_id and owner_org_ref=p_owner for share;
  if not found or (not binding.enabled and p_action not in ('status','withdraw')) then
    raise exception 'binding unavailable' using errcode='42501';
  end if;
  if p_action='submit' then
    if p_input->'audienceOrgRefs' is distinct from jsonb_build_array(p_owner)
       or p_input->'definition' is distinct from binding.definition
       or p_input->>'slug' is distinct from binding.slug
       or p_input->>'serviceInstanceRef' is distinct from binding.service_instance_ref then
      raise exception 'outside binding' using errcode='42501';
    end if;
    select * into strict reply from bifurcate_api.submit_mcp_server_revision(p_owner,p_actor,p_input);
    return jsonb_build_object('serverRef',server_id,'revisionRef',revision_id,'state',reply.state);
  end if;
  if p_action not in ('status','withdraw') and not exists (
    select 1 from bifurcate.mcp_server_revisions r join bifurcate.mcp_servers s using(server_ref,owner_org_ref)
    where r.revision_ref=revision_id and r.server_ref=server_id and r.owner_org_ref=p_owner
      and r.state='sealed' and s.slug=binding.slug and s.service_instance_ref=binding.service_instance_ref
      and r.definition=binding.definition
      and r.created_by_subject=case when p_action='request' then p_actor else reg.requested_by_subject end
      and (select array_agg(a.audience_org_ref::text) from bifurcate.mcp_revision_audiences a
           where a.revision_ref=revision_id)=array[p_owner]
  ) then raise exception 'revision unavailable' using errcode='42501'; end if;
  if p_action='request' then
    if p_input - array['registrationRef','serverRef','revisionRef','operationKey','requestSha256','oauthClientRef'] <> '{}'
      or p_input->>'oauthClientRef' is distinct from binding.definition->>'bindingRef' then
      raise exception 'invalid request' using errcode='22023';
    end if;
    select * into strict reply from bifurcate_api.request_mcp_catalog_registration(
      registration_id,p_owner,server_id,revision_id,p_actor,p_input->>'operationKey',
      p_input->>'requestSha256',p_input->>'oauthClientRef');
    return jsonb_build_object('registrationRef',registration_id,'state',reply.state,'idempotentReplay',reply.idempotent_replay);
  elsif p_action='activate' then
    select * into strict reply from bifurcate_api.activate_mcp_catalog_revision(
      registration_id,p_actor,p_input->>'expectedActiveRevisionRef');
    return jsonb_build_object('registrationRef',registration_id,'serverRef',server_id,
      'revisionRef',revision_id,'activationSequence',reply.activation_sequence);
  elsif p_action='status' then
    select revision_ref into active_id from bifurcate.mcp_active_revisions where server_ref=server_id and owner_org_ref=p_owner;
    if active_id=revision_id and exists (
      select from bifurcate.mcp_revision_tools rt join bifurcate.mcp_tools t using(tool_ref,server_ref,owner_org_ref)
      where rt.revision_ref=revision_id and left(t.tool_name,4)='oas_'
    ) then
      if to_regprocedure('bifurcate_api.openapi_revision_ready(text,text)') is null then
        active_id:=null;
      elsif not bifurcate_api.openapi_revision_ready(p_owner,revision_id) then
        active_id:=null;
      end if;
    end if;
    return jsonb_build_object('registrationRef',registration_id,'serverRef',server_id,
      'revisionRef',revision_id,'state',reg.state,'active',coalesce(binding.enabled and reg.state='published' and active_id=revision_id,false));
  end if;
  target:=case p_action when 'validate' then 'validated' when 'approve' then 'approved'
    when 'publish' then 'published' when 'withdraw' then
      case when reg.state in ('requested','validated') then 'rejected' else 'revoked' end end;
  select * into strict reply from bifurcate_api.transition_mcp_catalog_registration(
    registration_id,reg.state,target,p_actor,nullif(btrim(p_input->>'reason'),''));
  return jsonb_build_object('registrationRef',registration_id,'state',reply.state);
end $$;
revoke all on function commerce_api.mcp_catalog_action(text,uuid,text,jsonb) from public;
grant execute on function commerce_api.mcp_catalog_action(text,uuid,text,jsonb) to billing_commerce_runtime;
notify pgrst,'reload schema';
commit;
