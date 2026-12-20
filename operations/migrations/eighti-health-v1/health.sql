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
-- Keep only references and timing; no identities or response bodies leave the owner role.
select set_config('supplier.receipts',coalesce(jsonb_agg(to_jsonb(t)),'[]')::text,true) as receipts
from (
 select u.service_ref,u.binding_ref,u.revision_ref,o.path,max(o.finished_at) as observed
 from eighti.delegated_read_usage u join eighti.operations o using(operation_id)
 where u.tenant='8iops' and u.owner_org='8iops' and o.tenant=u.tenant
  and u.meter_code='successful_calls' and u.quantity=1
  and o.method='GET' and o.path in ('/v1/agents','/v1/catalog') and o.state='Completed' and o.status=200
  and o.response->>'operationId'=o.operation_id and o.response#>>'{result,organizationRef}'='8iops'
  and o.finished_at between now()-interval '30 minutes' and now()
  and u.observed_at between now()-interval '30 minutes' and now()
 group by u.service_ref,u.binding_ref,u.revision_ref,o.path
) t
\gset
reset role;
revoke eighti_owner from current_user granted by current_user;
do $$ begin
 if pg_has_role('eighti_owner','SET') then raise exception 'unexpected role'; end if;
end $$;
set local role re8ch_billing_migrator;
select set_config('supplier.actor', :'manager', true) as actor
\gset
do $health$
declare
 host_ref constant text:='@HOST@';
 product record;
 resource uuid;
 checked timestamptz;
begin
 for product in select * from (values
  ('8iops/agent-runtime.v1','/v1/agents',$dir$@DIRECTORY@$dir$::jsonb),
  ('8iops/tool-catalog.v1','/v1/catalog',$cat$@CATALOG@$cat$::jsonb)
 ) as t(ref,path,doc)
 loop
  select x.id,e.observed into strict resource,checked
   from billing.services s join billing.service_resources x using(service_ref)
   join bifurcate.tool_bindings b on b.service_binding_ref='binding://8iops/'||x.id::text
   join bifurcate.tool_installations i using(installation_ref)
   join bifurcate.tool_revisions r using(publication_ref,revision_ref)
   join bifurcate.tool_audiences a using(publication_ref,audience_ref)
   join bifurcate_api.active_openapi_operations('8iops') op on op.binding_ref=b.binding_ref
     and op.revision_ref=i.revision_ref
   join jsonb_to_recordset(current_setting('supplier.receipts')::jsonb)
     as e(service_ref text,binding_ref text,revision_ref text,path text,observed timestamptz)
     on e.service_ref=s.service_ref and e.binding_ref=b.binding_ref and e.revision_ref=i.revision_ref
     and e.path=op.path and e.observed>=b.ready_at
   where s.service_ref=product.ref and s.owner_tenant_ref='8iops' and s.lifecycle='paused'
    and s.endpoint_ref='https://eighti.service.re8ch.com'||product.path and not s.provider_healthy
    and s.service_kind='software' and s.pricing_mode='metered'
    and x.provider_kind='bifurcate' and x.provider_ref='bifurcate://8iops/'||host_ref||product.path
    and x.resource_class=split_part(product.ref,'/',2) and not x.healthy and x.verified_at is null
    and b.owner_org_ref='8iops' and b.service_instance_ref='service://8iops/eighti-'||host_ref||replace(product.path,'/','-')
    and b.state='ready' and b.revoked_at is null and i.state='installed' and i.removed_at is null
    and a.state='active' and a.target_org_ref='8iops' and a.revoked_at is null
    and a.approved_by_subject=current_setting('supplier.actor')::uuid
    and r.definition=product.doc and op.owner_org_ref='8iops'
    and op.path=product.path and op.method='get' and op.scopes=product.doc->'allowedScopes'
    and op.audience=product.doc->>'providerAudience' and op.tool_ref=product.doc->>'toolRef'
    and op.definition_sha256=r.definition_sha256
    for update of s,x,b,i,r,a;
  if exists(select from billing.service_resources where service_ref=product.ref and id<>resource)
    then raise exception 'conflicting resource'; end if;
  update billing.service_resources set healthy=true,verified_at=checked where id=resource;
 end loop;
end $health$;
commit;
