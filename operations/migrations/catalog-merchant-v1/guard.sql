-- Include only inside the supplier's serializable transaction. No permanent object.
create or replace function pg_temp.prebind_merchant(
  slot text, server_id text, ready_binding text, resolver_ref text,
  image_digest text, revision_digest text
) returns boolean language plpgsql security invoker
set search_path = pg_catalog, pg_temp as $$
declare
  slug text := 'merchant-'||slot;
  ref text := 're8ch/merchant/'||slug;
  host text := 'https://re8ch-catalog-'||left(encode(sha256(convert_to(ref,'UTF8')),'hex'),24)||'.apps.re8ch.com';
  candidate record;
begin
  if current_user <> 're8ch_catalog_migrator'
      or current_setting('transaction_isolation') <> 'serializable'
      or coalesce(slot,'') not in ('a','b')
      or coalesce(server_id,'') !~ '^mcpsrv_[a-f0-9]{32}$'
      or coalesce(ready_binding,'') !~ '^toolbind_[a-f0-9]{32}$'
      or coalesce(resolver_ref,'') !~ '^binding://re8ch/[a-zA-Z0-9][a-zA-Z0-9_/.-]{0,191}$'
      or coalesce(image_digest,'') !~ '^sha256:[a-f0-9]{64}$'
      or coalesce(revision_digest,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'invalid merchant supplier receipt' using errcode='42501';
  end if;

  -- Check uniqueness before matching the receipt. A supplied binding must
  -- never select one of two live installations behind the same service.
  select b.binding_ref,b.service_binding_ref,b.tool_ref,b.provider_audience,
         b.allowed_scopes,r.definition,r.definition_sha256
    into strict candidate
    from bifurcate.ready_tool_bindings b
    join bifurcate.tool_revisions r using (revision_ref)
   where b.owner_org_ref='re8ch' and b.active_org_ref='re8ch'
     and b.provider_kind='mcp' and b.service_instance_ref='service://re8ch/'||slug;
  if candidate.binding_ref is distinct from ready_binding
      or candidate.service_binding_ref is distinct from resolver_ref
      or candidate.tool_ref is distinct from 'tool://re8ch/'||slug
      or candidate.provider_audience is distinct from host
      or candidate.allowed_scopes is distinct from jsonb_build_array('merchant.'||slot||'.control')
      or candidate.definition->>'upstreamRevision' is distinct from image_digest
      or candidate.definition_sha256 is distinct from revision_digest
      or exists(select from bifurcate.ready_tool_bindings
                where service_binding_ref=resolver_ref and binding_ref<>ready_binding) then
    raise exception 'merchant installation mismatch' using errcode='42501';
  end if;
  return bifurcate.prebind_native_mcp('re8ch',server_id,slug,ready_binding,resolver_ref,revision_digest);
exception when no_data_found or too_many_rows then
  raise exception 'unique ready merchant installation required' using errcode='42501';
end $$;
