-- The supplier installation must verify the pinned customer host before dispatch.
\set ON_ERROR_STOP on
\set VERBOSITY terse
\connect re8ch_identity
begin isolation level repeatable read read only;
set local statement_timeout='10s';
select min(m.user_id::text) as manager from core.organization_members m
 join core.organizations o using(tenant_ref)
 join auth.users u on u.id=m.user_id
 left join core.user_active_organizations a on a.user_id=m.user_id
 where m.tenant_ref='8iops' and o.status='active' and o.kind='enterprise'
   and m.role in ('admin','owner') and m.status='active'
   and u.deleted_at is null and (u.banned_until is null or u.banned_until<=now())
 having count(*)=1 and count(*) filter(where a.tenant_ref='8iops')=1
\gset
commit;
\connect re8ch_billing
begin isolation level serializable;
set local role re8ch_billing_migrator;
set local lock_timeout='3s';
set local statement_timeout='15s';
select set_config('supplier.actor', :'manager', true) as actor
\gset
do $stage$
declare
  actor uuid:=current_setting('supplier.actor')::uuid;
  host_ref constant text:='@HOST@';
  product record;
  resource uuid;
  provider text;
  instance text;
  resolver text;
  proposal jsonb;
  receipt jsonb;
  registered text;
begin
  if current_database()<>'re8ch_billing' or current_user<>'re8ch_billing_migrator'
      or host_ref !~ '^[0-9a-f]{64}$' then raise exception 'invalid supplier target'; end if;
  for product in select * from (values
    ('8iops/agent-runtime.v1','agent-runtime.v1','/v1/agents',false,$dir$@DIRECTORY@$dir$::jsonb),
    ('8iops/tool-catalog.v1','tool-catalog.v1','/v1/catalog',true,$cat$@CATALOG@$cat$::jsonb)
  ) as t(ref,class,path,catalog,doc)
  loop
    perform 1 from billing.services where service_ref=product.ref and owner_tenant_ref='8iops'
      and endpoint_ref='https://eighti.service.re8ch.com'||product.path and service_kind='software'
      and pricing_mode='metered' and lifecycle='paused' and not provider_healthy for update;
    if not found then raise exception 'missing exact paused service'; end if;
    provider:='bifurcate://8iops/'||host_ref||product.path;
    insert into billing.service_resources(service_ref,provider_kind,provider_ref,resource_class)
      values(product.ref,'bifurcate',provider,product.class) on conflict do nothing;
    select id into strict resource from billing.service_resources where service_ref=product.ref
      and provider_kind='bifurcate' and provider_ref=provider and resource_class=product.class
      and not healthy and verified_at is null for update;
    if exists(select from billing.service_resources where service_ref=product.ref and id<>resource)
      then raise exception 'conflicting resource'; end if;
    instance:='service://8iops/eighti-'||host_ref||replace(product.path,'/','-');
    resolver:='binding://8iops/'||resource::text;
    select b.binding_ref into registered from bifurcate.tool_bindings b
      join bifurcate.tool_installations i using(installation_ref)
      join bifurcate.tool_publications p using(publication_ref)
      join bifurcate.tool_revisions r using(publication_ref,revision_ref)
      where b.owner_org_ref='8iops' and b.service_instance_ref=instance
        and b.service_binding_ref=resolver and b.state='pending'
        and p.owner_org_ref='8iops' and i.installed_org_ref='8iops' and i.installed_by_subject=actor
        and i.state='pending' and p.lifecycle='draft' and r.lifecycle='draft' and r.definition=product.doc;
    if not found then
      proposal:=bifurcate.readonly_publication(product.catalog,'8iops',actor,instance,resolver,product.doc,'plan');
      receipt:=bifurcate.readonly_publication(product.catalog,'8iops',actor,instance,resolver,
        product.doc,'apply',proposal->>'planSha256');
      if receipt->>'bindingState' is distinct from 'pending' then raise exception 'unexpected binding state'; end if;
      registered:=receipt->>'bindingRef';
    end if;
    if registered is null or registered !~ '^toolbind_[0-9a-f]{32}$' then raise exception 'invalid binding'; end if;
  end loop;
end $stage$;
commit;
