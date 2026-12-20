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
set local lock_timeout='3s';
set local statement_timeout='15s';
do $$
begin
 if current_user <> 'supabase_admin' or current_database()<>'re8ch_billing'
   or pg_has_role('eighti_owner','SET') then raise exception 'wrong supplier'; end if;
end $$;
grant eighti_owner to current_user with admin false, inherit false, set true granted by current_user;
set local role eighti_owner;
-- Require recent authenticated, successful round trips for the selected manager.
select count(distinct path)=2 as observed from eighti.operations
 where tenant='8iops' and subject=:'manager' and method='GET'
   and path in ('/v1/agents','/v1/catalog') and state='Completed' and status=200
   and finished_at between now()-interval '90 minutes' and now()
   and response->>'operationId'=operation_id
   and response#>>'{result,organizationRef}'='8iops'
\gset
reset role;
revoke eighti_owner from current_user granted by current_user;
\if :observed
\else
do $$ begin raise exception 'two recent authenticated 8iops reads required'; end $$;
\endif
set local role re8ch_billing_migrator;
select set_config('supplier.actor', :'manager', true) as actor
\gset
do $confirm$
declare
 actor uuid:=current_setting('supplier.actor')::uuid;
 host_ref constant text:='@HOST@';
 product record;
 item record;
 plan jsonb;
 seal text;
begin
 perform bifurcate.configure_owner_review('8iops',actor);
 perform from bifurcate.catalog_owner_review where org_ref='8iops' and configured_by=actor;
 if not found then raise exception 'owner review configuration conflict'; end if;
 for product in select * from (values
  ('8iops/agent-runtime.v1','/v1/agents',false,$dir$@DIRECTORY@$dir$::jsonb),
  ('8iops/tool-catalog.v1','/v1/catalog',true,$cat$@CATALOG@$cat$::jsonb)
 ) as t(ref,path,catalog,doc)
 loop
  select b.*,i.publication_ref,i.revision_ref,r.definition_sha256 into strict item
   from billing.services s join billing.service_resources x using(service_ref)
   join bifurcate.tool_bindings b on b.service_binding_ref='binding://8iops/'||x.id::text
   join bifurcate.tool_installations i using(installation_ref)
   join bifurcate.tool_revisions r using(publication_ref,revision_ref)
   where s.owner_tenant_ref='8iops' and s.service_ref=product.ref and s.lifecycle='paused'
    and s.endpoint_ref='https://eighti.service.re8ch.com'||product.path and not s.provider_healthy
    and x.provider_kind='bifurcate' and x.provider_ref='bifurcate://8iops/'||host_ref||product.path
    and x.resource_class=split_part(product.ref,'/',2) and not x.healthy and x.verified_at is null
    and b.owner_org_ref='8iops' and b.service_instance_ref='service://8iops/eighti-'||host_ref||replace(product.path,'/','-')
    and b.state='pending' and b.revoked_at is null and i.installed_by_subject=actor and i.removed_at is null
    and r.definition=product.doc for update;
  plan:=jsonb_build_object('owner','8iops','service',item.service_instance_ref,'resolver',item.service_binding_ref,
   'provider',product.doc->>'providerAudience','tool',product.doc->>'toolRef','scope',product.doc#>>'{allowedScopes,0}',
   'definitionSha256',item.definition_sha256,'revision',1,'expected','absent','actor',actor);
  seal:=encode(sha256(convert_to(plan::text,'UTF8')),'hex');
  if item.binding_ref<>'toolbind_'||left(seal,32) then raise exception 'changed plan'; end if;
  perform bifurcate.readonly_publication(product.catalog,'8iops',actor,item.service_instance_ref,
   item.service_binding_ref,product.doc,'approve',seal);
  update bifurcate.tool_publications set lifecycle='published',updated_at=now() where publication_ref=item.publication_ref;
  update bifurcate.tool_revisions set lifecycle='published' where revision_ref=item.revision_ref;
  update bifurcate.tool_installations set state='installed',installed_at=now() where installation_ref=item.installation_ref;
  update bifurcate.tool_bindings set state='ready',ready_at=now(),updated_at=now() where binding_ref=item.binding_ref;
  perform set_config(case when product.catalog then 'supplier.catalog' else 'supplier.directory' end,item.binding_ref,true);
 end loop;
end $confirm$;
reset role;
do $prebind$
declare
 item record;
begin
 if pg_has_role('eighti_owner','SET') then raise exception 'unexpected role'; end if;
 for item in select b.*,r.definition_sha256 from bifurcate.ready_tool_bindings b
  join bifurcate.tool_revisions r using(revision_ref)
  where b.binding_ref in (current_setting('supplier.catalog'),current_setting('supplier.directory'))
 loop
  perform bifurcate.prebind_openapi_service('8iops','mcpsrv_'||right(item.binding_ref,32),
   case when item.binding_ref=current_setting('supplier.catalog') then 'eighti-tool-catalog' else 'eighti-agent-directory' end,
   item.service_instance_ref,item.binding_ref,item.service_binding_ref,'https://eighti.service.re8ch.com',item.definition_sha256);
 end loop;
 if (select count(*) from bifurcate.mcp_public_bindings where owner_org_ref='8iops' and enabled and
   server_ref in ('mcpsrv_'||right(current_setting('supplier.catalog'),32),'mcpsrv_'||right(current_setting('supplier.directory'),32)))<>2
 then raise exception 'missing prebinding'; end if;
end $prebind$;
commit;
