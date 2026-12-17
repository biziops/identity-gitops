begin;
set local role re8ch_billing_migrator;
-- Tenant choice only. It conveys no membership, tool access or manager role.
create table if not exists bifurcate.catalog_owner_review (
  org_ref text primary key check(org_ref ~ '^[a-z0-9][a-z0-9_-]{0,127}$'),
  configured_by uuid not null check(configured_by <> '00000000-0000-0000-0000-000000000000'),
  configured_at timestamptz not null default now()
);
revoke all on bifurcate.catalog_owner_review from public,billing_commerce_runtime;

-- Supplier-only operation. The caller verifies the live organization manager.
create or replace function bifurcate.configure_owner_review(tenant text, manager uuid)
returns void language sql security invoker set search_path=pg_catalog,pg_temp as $$
  insert into bifurcate.catalog_owner_review(org_ref,configured_by)
    values(tenant,manager) on conflict(org_ref) do nothing;
$$;
revoke all on function bifurcate.configure_owner_review(text,uuid) from public,billing_commerce_runtime;

-- The admin insert trigger still starts requests pending. Bind each subsequent
-- owner decision to the exact publication, target and requesting manager.
create or replace function bifurcate.guard_admin_owner_review()
returns trigger language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
begin
  if new.audience_kind='admin' and new.state='active'
     and new.approved_by_subject=new.requested_by_subject and not exists (
       select from bifurcate.tool_publications p join bifurcate.catalog_owner_review o
         on o.org_ref=p.owner_org_ref
        where p.publication_ref=new.publication_ref and p.owner_org_ref=new.target_org_ref
          and new.target_org_ref='admin'
     ) then
    raise exception 'admin owner review unavailable' using errcode='42501';
  end if;
  return new;
end $$;
revoke all on function bifurcate.guard_admin_owner_review() from public;
create or replace trigger guard_admin_owner_review before insert or update on bifurcate.tool_audiences
for each row execute function bifurcate.guard_admin_owner_review();
alter table bifurcate.tool_audiences drop constraint if exists tool_audiences_check1;

create or replace function bifurcate.approve_own_audience(tenant text,manager uuid,publication text)
returns text language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
declare a bifurcate.tool_audiences%rowtype;
begin
  select t.* into strict a from bifurcate.tool_audiences t
    join bifurcate.tool_publications p using(publication_ref)
    join bifurcate.catalog_owner_review o on o.org_ref=p.owner_org_ref
   where p.publication_ref=publication and p.owner_org_ref=tenant and t.target_org_ref=tenant
     and p.created_by_subject=manager and t.requested_by_subject=manager
     and t.audience_kind=case when tenant='admin' then 'admin' else 'organization' end
     and p.lifecycle in ('draft','published') and t.state in ('pending_approval','active')
     and (t.state='pending_approval' or t.approved_by_subject=manager) for update of t,p;
  if a.state='pending_approval' then
    update bifurcate.tool_audiences set state='active',approved_by_subject=manager,approved_at=now()
      where audience_ref=a.audience_ref returning * into strict a;
  end if;
  return a.state;
exception when no_data_found then
  raise exception 'own audience unavailable' using errcode='42501';
end $$;
revoke all on function bifurcate.approve_own_audience(text,uuid,text) from public,billing_commerce_runtime;

-- Catalog ownership differs on new installations and upgraded clusters.
reset role;
do $$
declare owner_role regrole;
begin
  select proowner::regrole into strict owner_role from pg_proc where oid=
    'bifurcate_api.transition_mcp_catalog_registration(text,text,text,uuid,text)'::regprocedure;
  execute format('grant select on bifurcate.catalog_owner_review to %s',owner_role);
end $$;
alter table bifurcate.mcp_catalog_registrations drop constraint if exists mcp_catalog_registrations_check;
alter table bifurcate.mcp_catalog_registrations drop constraint if exists catalog_reviewer_recorded;
alter table bifurcate.mcp_catalog_registrations add constraint catalog_reviewer_recorded
  check(state not in ('approved','published') or reviewed_by_subject is not null);
create or replace function bifurcate_api.transition_mcp_catalog_registration(
  p_registration_ref text, p_expected_state text, p_next_state text,
  p_actor_subject uuid, p_reason text default null
) returns table(registration_ref text, state text)
language plpgsql security definer
set search_path = bifurcate, pg_catalog, pg_temp
as $$
declare v_row bifurcate.mcp_catalog_registrations%rowtype;
declare v_allowed boolean := false;
begin
  select * into strict v_row from mcp_catalog_registrations
   where mcp_catalog_registrations.registration_ref = p_registration_ref for update;
  if v_row.state <> p_expected_state then
    raise exception 'registration state changed' using errcode = '40001';
  end if;
  v_allowed := (v_row.state = 'requested' and p_next_state in ('validated','rejected'))
    or (v_row.state = 'validated' and p_next_state in ('approved','rejected'))
    or (v_row.state = 'approved' and p_next_state in ('published','revoked'))
    or (v_row.state = 'published' and p_next_state = 'revoked');
  if not v_allowed then
    raise exception 'invalid registration state transition' using errcode = '22023';
  end if;
  if p_next_state in ('approved','published') and p_actor_subject = v_row.requested_by_subject
     and not exists (
       select from bifurcate.catalog_owner_review o
        where o.org_ref=v_row.owner_org_ref and
          (select array_agg(a.audience_org_ref::text) from bifurcate.mcp_revision_audiences a
            where a.revision_ref=v_row.revision_ref and a.server_ref=v_row.server_ref
              and a.owner_org_ref=v_row.owner_org_ref)=array[o.org_ref]
     ) then
    raise exception 'registration approval requires a different subject' using errcode = '42501';
  end if;
  if p_next_state in ('rejected','revoked') and p_reason is null then
    raise exception 'rejection and revocation require a reason' using errcode = '22023';
  end if;
  if p_next_state = 'published' and not exists (
    select 1 from mcp_server_revisions r where r.revision_ref = v_row.revision_ref
      and r.server_ref = v_row.server_ref and r.owner_org_ref = v_row.owner_org_ref
      and r.state = 'sealed') then
    raise exception 'only a sealed revision can be published' using errcode = '55000';
  end if;
  update mcp_catalog_registrations set state = p_next_state,
    reviewed_by_subject = case when p_next_state in ('approved','published','rejected')
      then p_actor_subject else reviewed_by_subject end,
    review_reason = case when p_next_state in ('rejected','revoked') then p_reason else review_reason end,
    published_at = case when p_next_state = 'published' then now() else published_at end,
    revoked_at = case when p_next_state = 'revoked' then now() else revoked_at end,
    updated_at = now()
  where mcp_catalog_registrations.registration_ref = p_registration_ref;
  insert into mcp_catalog_outbox(aggregate_kind, aggregate_ref, event_type, payload,
    deduplication_key)
  values('registration', p_registration_ref, 'catalog.registration.' || p_next_state,
    jsonb_build_object('registrationRef', p_registration_ref, 'ownerOrgRef', v_row.owner_org_ref,
      'serverRef', v_row.server_ref, 'revisionRef', v_row.revision_ref,
      'state', p_next_state),
    'catalog.registration.' || p_next_state || ':' || p_registration_ref);
  return query select p_registration_ref, p_next_state;
end;
$$;

set local role re8ch_billing_migrator;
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
      and a.audience_ref='toolaud_'||id and a.target_org_ref=tenant and (a.state='pending_approval' or (a.state='active' and a.approved_by_subject=manager
        and exists(select from bifurcate.catalog_owner_review where org_ref=tenant)))
      and a.audience_kind='organization' and a.requested_by_subject=manager
      and i.installation_ref='toolins_'||id and i.installed_org_ref=tenant and i.state='pending'
      and i.installed_by_subject=manager and b.binding_ref='toolbind_'||id
      and b.owner_org_ref=tenant and b.service_instance_ref=service_ref and b.service_binding_ref=resolver_ref
      and b.provider_kind='mcp' and b.state='pending' for update;
  if not found then raise exception 'conflicting native MCP publication'; end if;
  if exists(select from bifurcate.catalog_owner_review where org_ref=tenant) then
    return plan||jsonb_build_object('bindingState','pending','audienceState',
      bifurcate.approve_own_audience(tenant,manager,'toolpub_'||id));
  end if;
  return plan||jsonb_build_object('bindingState','pending','audienceState','pending_approval');
end $$;
revoke all on function bifurcate.stage_native_mcp(text,uuid,text,text,text,text,text,text)
  from public,billing_commerce_runtime;
commit;
