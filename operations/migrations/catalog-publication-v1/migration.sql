-- Supplier transaction only. The trusted caller verifies live manager identities
-- and resolves the existing installation and resolver before calling.
begin;
set local role re8ch_billing_migrator;

create or replace function bifurcate.readonly_publication(
  catalog boolean, active_org text, manager uuid, service_ref text, resolver_ref text,
  definition_input jsonb, action text, expected_plan text default null
) returns jsonb language plpgsql security invoker
set search_path = pg_catalog, pg_temp as $$
declare
  digest constant text := case when catalog then '48f47db26b6a4630fc2f26587dc234f0c544d3334b3d8a647df0a77b330706cf'
    else '1c0e0d1a289590ed9909d062e3bfc3f17edcaaf8592d655af7d7f31c26726e33' end;
  product_slug constant text := case when catalog then 'eighti-tool-catalog' else 'eighti-directory' end;
  product_name constant text := case when catalog then '8i Tool Catalog' else '8i Live Directory' end;
  product_tool constant text := case when catalog then 'tool://8iops/tool-catalog' else 'tool://8iops/agent-directory' end;
  product_scope constant text := case when catalog then 'catalog.read' else 'agents.read' end;
  plan jsonb;
  seal text;
  id text;
  pub text;
  requester uuid;
  audience bifurcate.tool_audiences%rowtype;
begin
  if catalog is null or current_user <> 're8ch_billing_migrator' or manager is null or manager = '00000000-0000-0000-0000-000000000000'
     or coalesce(active_org,'') !~ '^[a-z0-9][a-z0-9_-]{0,127}$' or active_org='admin'
     or coalesce(service_ref,'') !~ '^[a-zA-Z0-9][a-zA-Z0-9_:/.-]{1,255}$'
     or coalesce(resolver_ref,'') !~ '^binding://[a-zA-Z0-9][a-zA-Z0-9_/.-]{0,191}$'
     or coalesce(action,'') not in ('plan','apply','approve')
     or encode(sha256(convert_to(definition_input::text,'UTF8')),'hex') is distinct from digest then
    raise exception 'invalid publication contract' using errcode='42501';
  end if;

  if exists (
    select from bifurcate.tool_bindings b
      join bifurcate.tool_installations i using(installation_ref)
      join bifurcate.tool_publications p using(publication_ref)
      where b.owner_org_ref=active_org and b.service_binding_ref=resolver_ref
        and p.slug in ('eighti-directory','eighti-tool-catalog') and p.slug<>product_slug
  ) then
    raise exception 'directory and catalog require separate resolver bindings' using errcode='42501';
  end if;

  if action='approve' then
    select created_by_subject into strict requester from bifurcate.tool_publications
      where owner_org_ref=active_org and slug=product_slug;
  else
    requester:=manager;
  end if;
  plan:=jsonb_build_object('owner',active_org,'service',service_ref,'resolver',resolver_ref,
    'provider','https://eighti.service.re8ch.com','tool',product_tool,
    'scope',product_scope,'definitionSha256',digest,'revision',1,'expected','absent');
  seal:=encode(sha256(convert_to((plan||jsonb_build_object('actor',requester))::text,'UTF8')),'hex');
  id:=left(seal,32);
  pub:='toolpub_'||id;
  plan:=plan||jsonb_build_object('planSha256',seal,'publicationRef',pub,'bindingRef','toolbind_'||id);
  if action='plan' then
    if expected_plan is not null or exists(select 1 from bifurcate.tool_publications
        where owner_org_ref=active_org and slug=product_slug) then
      raise exception 'requires absent publication' using errcode='23505';
    end if;
    return plan;
  end if;
  if expected_plan is distinct from seal then
    raise exception 'stale publication plan' using errcode='42501';
  end if;

  if action='apply' then
    insert into bifurcate.tool_publications(publication_ref,owner_org_ref,slug,display_name,created_by_subject)
      values(pub,active_org,product_slug,product_name,requester)
      on conflict (owner_org_ref,slug) do nothing;
    if found then
      insert into bifurcate.tool_revisions(revision_ref,publication_ref,revision_number,definition,definition_sha256,created_by_subject)
        values('toolrev_'||id,pub,1,definition_input,digest,requester);
      insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,requested_by_subject)
        values('toolaud_'||id,pub,active_org,'organization',requester);
      insert into bifurcate.tool_installations(installation_ref,audience_ref,publication_ref,installed_org_ref,revision_ref,installed_by_subject)
        values('toolins_'||id,'toolaud_'||id,pub,active_org,'toolrev_'||id,requester);
      insert into bifurcate.tool_bindings(binding_ref,installation_ref,owner_org_ref,service_instance_ref,service_binding_ref,provider_kind)
        values('toolbind_'||id,'toolins_'||id,active_org,service_ref,resolver_ref,'openapi');
    end if;
  end if;

  select a.* into strict audience from bifurcate.tool_publications p
    join bifurcate.tool_revisions r using(publication_ref)
    join bifurcate.tool_audiences a using(publication_ref)
    join bifurcate.tool_installations i using(publication_ref,revision_ref,audience_ref)
    join bifurcate.tool_bindings b using(installation_ref)
    where p.publication_ref=pub and p.owner_org_ref=active_org and p.slug=product_slug
      and p.created_by_subject=requester and r.created_by_subject=requester
      and p.lifecycle='draft' and r.lifecycle='draft' and r.revision_number=1
      and r.definition=definition_input and r.definition_sha256=digest and r.revision_ref='toolrev_'||id
      and a.target_org_ref=active_org and a.requested_by_subject=requester
      and a.audience_kind='organization' and a.audience_ref='toolaud_'||id
      and a.state in ('pending_approval','active')
      and i.installed_org_ref=active_org and i.installed_by_subject=requester
      and i.installation_ref='toolins_'||id and i.state='pending'
      and b.owner_org_ref=active_org and b.binding_ref='toolbind_'||id and b.state='pending'
      and b.service_instance_ref=service_ref and b.service_binding_ref=resolver_ref and b.provider_kind='openapi'
    for update;
  if action='approve' then
    if audience.state='pending_approval' then
      update bifurcate.tool_audiences set approved_by_subject=manager,approved_at=now(),state='active'
        where audience_ref=audience.audience_ref returning * into strict audience;
    elsif audience.approved_by_subject is distinct from manager then
      raise exception 'reviewer conflict' using errcode='42501';
    end if;
  end if;
  return plan||jsonb_build_object('audienceState',audience.state,'bindingState','pending');
end $$;
revoke all on function bifurcate.readonly_publication(boolean,text,uuid,text,text,jsonb,text,text)
  from public,billing_commerce_runtime;


create or replace function bifurcate.directory_publication(
  active_org text, manager uuid, service_ref text, resolver_ref text,
  definition_input jsonb, action text, expected_plan text default null
) returns jsonb language sql security invoker
set search_path = pg_catalog, pg_temp as $$
  select bifurcate.readonly_publication(false, $1, $2, $3, $4, $5, $6, $7)
$$;
revoke all on function bifurcate.directory_publication(text,uuid,text,text,jsonb,text,text)
  from public,billing_commerce_runtime;

create or replace function bifurcate.tool_catalog_publication(
  active_org text, manager uuid, service_ref text, resolver_ref text,
  definition_input jsonb, action text, expected_plan text default null
) returns jsonb language sql security invoker
set search_path = pg_catalog, pg_temp as $$
  select bifurcate.readonly_publication(true, $1, $2, $3, $4, $5, $6, $7)
$$;
revoke all on function bifurcate.tool_catalog_publication(text,uuid,text,text,jsonb,text,text)
  from public,billing_commerce_runtime;
commit;
