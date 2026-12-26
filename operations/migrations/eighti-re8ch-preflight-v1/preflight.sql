-- Execute with psql -X -U supabase_admin. No DDL, role grants, approvals or purchases.
\set ON_ERROR_STOP on
\set VERBOSITY terse
\set QUIET 1
\connect re8ch_identity
begin isolation level repeatable read read only;
set local statement_timeout='10s';
set local search_path=pg_catalog,pg_temp;
-- Keep identities out of the report. Require a unique active buyer manager
-- unless the trusted caller supplies its authenticated subject explicitly.
\if :{?buyer_subject}
\else
\set buyer_subject ''
\endif
with managers as (
 select distinct m.tenant_ref,encode(sha256(convert_to(m.user_id::text,'UTF8')),'hex') subject_hash
 from core.organization_members m join core.organizations o using(tenant_ref)
 join auth.users u on u.id=m.user_id
 where session_user='supabase_admin' and current_database()='re8ch_identity'
   and m.tenant_ref in ('8iops','re8ch') and m.status='active' and m.role in ('owner','admin')
   and o.status='active' and (m.tenant_ref='re8ch' or o.kind='enterprise') and u.deleted_at is null
   and (u.banned_until is null or u.banned_until<=now())
   and (m.tenant_ref='8iops' or ((:'buyer_subject'='' or m.user_id=nullif(:'buyer_subject','')::uuid)
    and exists(select from core.user_active_organizations a
       where a.user_id=m.user_id and a.tenant_ref='re8ch')))
)
select array_agg(subject_hash) filter(where tenant_ref='8iops') as sellers
from managers having count(*) filter(where tenant_ref='re8ch')=1
 and count(*) filter(where tenant_ref='8iops')>0
\gset
rollback;
\connect re8ch_billing
begin isolation level repeatable read read only;
set local statement_timeout='15s';
set local search_path=pg_catalog,pg_temp;
set local role re8ch_billing_migrator;
do $$begin
 if current_database()<>'re8ch_billing' or session_user<>'supabase_admin'
    or current_user<>'re8ch_billing_migrator' or not current_setting('transaction_read_only')::boolean
    or pg_is_in_recovery() or not pg_has_role('re8ch_billing_owner','USAGE')
    or not has_function_privilege(current_user,'bifurcate_api.active_openapi_operations(text)','EXECUTE')
 then raise exception 'unexpected Billing authority'; end if;
end $$;
with expected(service,slug,path,tool,scope,digest) as (values
 ('8iops/agent-runtime.v1','eighti-directory','/v1/agents','tool://8iops/agent-directory','agents.read',
  '1c0e0d1a289590ed9909d062e3bfc3f17edcaaf8592d655af7d7f31c26726e33'),
 ('8iops/tool-catalog.v1','eighti-tool-catalog','/v1/catalog','tool://8iops/tool-catalog','catalog.read',
  '48f47db26b6a4630fc2f26587dc234f0c544d3334b3d8a647df0a77b330706cf')
), product as (
 select e.*,'https://eighti.service.re8ch.com' host,
  '11ed99fa27956f04891c3e2c3fb4d506d3ab1a97e87a5441fa1ab326e26a5433' host_ref from expected e
), proof as (
 select e.service,p.publication_ref,r.revision_ref,b.binding_ref
 from product e join billing.services s on s.service_ref=e.service
 join billing.service_resources x using(service_ref)
 join bifurcate.tool_publications p on p.owner_org_ref='8iops' and p.slug=e.slug
 join bifurcate.tool_revisions r using(publication_ref)
 join bifurcate.tool_audiences a using(publication_ref)
 join bifurcate.tool_installations i using(publication_ref,audience_ref,revision_ref)
 join bifurcate.ready_tool_bindings b using(publication_ref,revision_ref,installation_ref)
 join bifurcate.tool_bindings raw_binding using(binding_ref,installation_ref)
 join bifurcate_api.active_openapi_operations('8iops') op on op.binding_ref=b.binding_ref and op.revision_ref=r.revision_ref
 cross join lateral (select left(encode(sha256(convert_to(jsonb_build_object(
  'owner','8iops','service',b.service_instance_ref,'resolver',b.service_binding_ref,'provider',e.host,
  'tool',e.tool,'scope',e.scope,'definitionSha256',e.digest,'revision',1,'expected','absent',
  'actor',p.created_by_subject)::text,'UTF8')),'hex'),32) id) sealed
 where s.owner_tenant_ref='8iops' and s.endpoint_ref=e.host||e.path and s.service_kind='software'
   and s.lifecycle='published' and s.provider_healthy and s.pricing_mode='metered'
   and x.provider_kind='bifurcate' and x.provider_ref='bifurcate://8iops/'||e.host_ref||e.path
   and x.resource_class=split_part(e.service,'/',2) and x.healthy and x.verified_at is not null
   and (select count(*) from billing.service_resources where service_ref=e.service)=1
   and p.lifecycle='published' and r.lifecycle='published' and r.revision_number=1
   and r.definition_sha256=e.digest and encode(sha256(convert_to(r.definition::text,'UTF8')),'hex')=e.digest
   and p.publication_ref='toolpub_'||sealed.id and r.revision_ref='toolrev_'||sealed.id
   and a.audience_ref='toolaud_'||sealed.id and i.installation_ref='toolins_'||sealed.id
   and b.binding_ref='toolbind_'||sealed.id
   and encode(sha256(convert_to(p.created_by_subject::text,'UTF8')),'hex')=any(:'sellers'::text[])
   and encode(sha256(convert_to(a.approved_by_subject::text,'UTF8')),'hex')=any(:'sellers'::text[])
   and r.created_by_subject=p.created_by_subject and a.requested_by_subject=p.created_by_subject
   and i.installed_by_subject=p.created_by_subject and i.installed_org_ref='8iops'
   and i.state='installed' and i.removed_at is null
   and a.target_org_ref='8iops' and a.state='active' and a.audience_kind='organization' and a.revoked_at is null
   and b.owner_org_ref='8iops' and b.active_org_ref='8iops' and b.tool_ref=e.tool and b.provider_kind='openapi'
   and b.service_binding_ref='binding://8iops/'||x.id::text
   and b.service_instance_ref='service://8iops/eighti-'||e.host_ref||replace(e.path,'/','-')
   and raw_binding.revoked_at is null and raw_binding.ready_at is not null
   and b.provider_audience=e.host and op.audience=e.host and op.method='get' and op.path=e.path
   and op.owner_org_ref='8iops' and op.tool_ref=e.tool and op.scopes=jsonb_build_array(e.scope)
   and op.definition_sha256=e.digest
), facts as (
 select e.service,
  (select count(*)=1 from proof where service=e.service) as source_valid,
  (select count(*)=1 from billing.subscriptions where consumer_tenant_ref='re8ch'
    and service_ref=e.service and status in ('active','suspended'))
  and (select count(*)=1 from billing.subscriptions s join billing.accounts ac on ac.id=s.account_id
    join billing.entitlements en on en.subscription_id=s.id and en.service_ref=s.service_ref
    join billing.eighti_subscription_intents i on i.subscription_id=s.id and i.account_id=s.account_id and i.service_ref=s.service_ref
   where s.consumer_tenant_ref='re8ch' and s.service_ref=e.service and s.status='active'
     and ac.owner_kind='organization' and ac.owner_ref='re8ch' and ac.unit='CREDITS' and en.status='active'
     and s.starts_at<=now() and en.starts_at<=now() and (s.ends_at is null or s.ends_at>now())
     -- Only reserve/confirm must share an actor (112). An existing entitlement
     -- belongs to its organization and account across changes of manager.
     and (en.ends_at is null or en.ends_at>now())) as subscription_valid,
  not exists(select from billing.eighti_subscription_intents i join billing.accounts ac on ac.id=i.account_id
    where ac.owner_ref='re8ch' and ac.owner_kind='organization' and ac.unit='CREDITS' and i.service_ref=e.service and i.subscription_id is null and i.expires_at>now()) as no_pending,
  (select count(*)=1 from proof p join bifurcate.tool_audiences a using(publication_ref)
   where p.service=e.service and a.target_org_ref='re8ch' and a.audience_kind='organization'
     and a.state='active' and a.revoked_at is null and a.approved_at is not null
     and encode(sha256(convert_to(a.requested_by_subject::text,'UTF8')),'hex')=any(:'sellers'::text[])
     and encode(sha256(convert_to(a.approved_by_subject::text,'UTF8')),'hex')=any(:'sellers'::text[])) as audience_approved,
  not exists(select from bifurcate.tool_installations i join bifurcate.tool_publications p using(publication_ref)
   where p.owner_org_ref='8iops' and p.slug=e.slug and i.installed_org_ref='re8ch')
   and not exists(select from bifurcate_api.active_openapi_operations('re8ch') o
    where o.owner_org_ref='8iops' and o.tool_ref=e.tool) as not_installed
 from product e
)
select jsonb_agg(to_jsonb(f) order by f.service) as report,
 count(*)=2 and bool_and(source_valid and subscription_valid and no_pending and audience_approved and not_installed) as eligible
 from facts f
\gset
\unset sellers
\echo :report
\if :eligible
rollback;
\echo 'Both existing subscriptions cleared the read-only preflight. No installation performed.'
\else
do $$begin raise exception 'Re8ch installation blocked by preflight'; end$$;
\endif
