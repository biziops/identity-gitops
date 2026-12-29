-- User Hub verifies users. Only the private, authenticated issuer can submit
-- requests. Policy is managed separately by the signed Billing release.
begin;
set local role re8ch_billing_migrator;
set local lock_timeout='2s';
set local statement_timeout='15s';
create table if not exists invocation_api.workload_approvals(
  tenant text not null, subject_pin text not null check (subject_pin ~ '^[a-f0-9]{64}$'),
  tool text not null, owner_org text not null, provider_kind text not null,
  audience text not null, scopes jsonb not null check (jsonb_typeof(scopes)='array'),
  enabled boolean not null, approval_ref text not null, expires_at timestamptz,
  primary key(tenant, subject_pin, tool),unique(approval_ref)
);
create table if not exists invocation_api.workload_leases(
  approval_ref text not null references invocation_api.workload_approvals(approval_ref),
  binding text not null, revision text not null, approved_scopes jsonb not null,
  expires bigint not null, requested_at timestamptz not null default statement_timestamp(),
  primary key(approval_ref,binding,revision)
);
revoke all on invocation_api.workload_approvals, invocation_api.workload_leases
 from public,billing_commerce_runtime;

-- An approval pin binds an already-enrolled workload, provider and account.
-- No action may create, assign, take over, or modify a collaboration account.
create or replace function invocation_api.workload_candidate(
 p_tenant text,p_subject uuid,p_tool_ref text)
returns table(tenant text,subject text,workload_subject text,provider_credential_ref text,
 binding_ref text,account_id text,scopes jsonb,expires bigint,approval_ref text,
 owner_org_ref text,provider_audience text,revision text)
language sql stable strict security definer
set search_path=pg_catalog,pg_temp as $$
 select c.tenant,c.subject,c.workload_subject,c.provider_credential_ref,
        c.ref,c.account_id,a.scopes,
        least(c.expires,floor(extract(epoch from a.expires_at))::bigint),
        a.approval_ref,b.owner_org_ref,b.provider_audience,b.revision_ref
 from tenant_runtime.collaboration_connections c
 join invocation_api.workload_approvals a on a.tenant=c.tenant and a.tool=p_tool_ref
    and a.subject_pin=encode(sha256(convert_to(c.tenant||'|'||c.workload_subject||'|'||
       c.provider_credential_ref||'|'||c.account_id,'UTF8')),'hex')
 join bifurcate.installed_tool_bindings b on b.active_org_ref=c.tenant
    and b.tool_ref=a.tool and b.owner_org_ref=a.owner_org and b.provider_kind=a.provider_kind
    and b.provider_audience=a.audience and b.revision_ref<>''
    and jsonb_typeof(b.allowed_scopes)='array' and b.allowed_scopes @> a.scopes
 where c.tenant=p_tenant and c.subject=p_subject::text and c.subject=c.workload_subject
   and c.ref ~ '^collaboration://[a-f0-9]{32}$' and c.account_id<>'' and c.state='Ready'
   and c.expires>extract(epoch from statement_timestamp())+60
   and p_subject<>'00000000-0000-0000-0000-000000000000'::uuid
   and a.enabled and (a.expires_at is null or a.expires_at>statement_timestamp()+interval '1 minute')
   and not exists(select from bifurcate.ready_tool_bindings old
                  where old.active_org_ref=p_tenant and old.tool_ref=p_tool_ref)
$$;
revoke all on function invocation_api.workload_candidate(text,uuid,text) from public,billing_commerce_runtime;

create or replace function invocation_api.discover_workload_binding(
 p_tenant text,p_subject uuid,p_tool_ref text)
returns table(binding_ref text)
language sql stable strict security definer set search_path=pg_catalog,pg_temp as $$
 select min(c.binding_ref) from invocation_api.workload_candidate(p_tenant,p_subject,p_tool_ref) c
 where nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'iss'='tenant-invocation-credential-rotator'
 having count(*)=1
$$;

create or replace function invocation_api.resolve_collaboration_projection(
 p_tenant text,p_subject uuid,p_provider_ref text,p_tool_ref text)
returns table(tenant text,subject text,workload_subject text,provider_credential_ref text,
 binding_ref text,account_id text,scopes jsonb,expires bigint)
language sql stable strict security definer set search_path=pg_catalog,pg_temp as $$
 with candidates as materialized (select * from invocation_api.workload_candidate(p_tenant,p_subject,p_tool_ref))
 select c.tenant,c.subject,c.workload_subject,c.provider_credential_ref,c.binding_ref,c.account_id,
        l.approved_scopes,least(c.expires,l.expires)
 from candidates c join invocation_api.workload_leases l on
   l.approval_ref=c.approval_ref and l.binding=c.binding_ref and c.revision=l.revision
 where nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'iss'='tenant-invocation-credential-rotator'
   and (select count(*) from candidates)=1 and c.provider_credential_ref=p_provider_ref
   and c.scopes @> l.approved_scopes and l.expires>extract(epoch from statement_timestamp())+60
$$;

revoke all on function invocation_api.discover_workload_binding(text,uuid,text) from public;
revoke all on function invocation_api.resolve_collaboration_projection(text,uuid,text,text) from public;
grant execute on function invocation_api.discover_workload_binding(text,uuid,text) to billing_commerce_runtime;
grant execute on function invocation_api.resolve_collaboration_projection(text,uuid,text,text) to billing_commerce_runtime;

create or replace function invocation_api.resolve_collaboration_invocation(
  p_binding_ref text, p_active_org_ref text, p_verified_subject uuid,
  p_tool_ref text, p_requested_scopes jsonb)
returns table(binding_ref text,tool_ref text,active_org_ref text,owner_org_ref text,
              provider_audience text,allowed_scopes jsonb,max_ttl_seconds integer)
language plpgsql security definer volatile strict
set search_path=pg_catalog,pg_temp as $$
declare
  granted jsonb;
  provider record;
  policy record;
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


  -- This branch only handles independent provider installations. Never
  -- substitute it for a denied decision from the original catalog.
  select * into policy from invocation_api.workload_candidate(
    p_active_org_ref,p_verified_subject,p_tool_ref) c
    where c.binding_ref=p_binding_ref;
  if found then
    if not policy.scopes @> p_requested_scopes or
       (select d.binding_ref from invocation_api.discover_workload_binding(p_active_org_ref,p_verified_subject,p_tool_ref) d)
         is distinct from p_binding_ref then return; end if;
    insert into invocation_api.workload_leases as lease
      (approval_ref,binding,revision,approved_scopes,expires)
    values(policy.approval_ref,p_binding_ref,policy.revision,p_requested_scopes,policy.expires)
    on conflict (approval_ref,binding,revision) do update set
      approved_scopes=(select jsonb_agg(distinct value order by value)
        from jsonb_array_elements(lease.approved_scopes || excluded.approved_scopes)
        where policy.scopes @> jsonb_build_array(value)),
      expires=excluded.expires,requested_at=statement_timestamp()
    where not lease.approved_scopes @> excluded.approved_scopes
       or not policy.scopes @> lease.approved_scopes or lease.expires<>excluded.expires;
    return query select p_binding_ref,p_tool_ref,p_active_org_ref,
      policy.owner_org_ref,policy.provider_audience,p_requested_scopes,
      least(300,floor(policy.expires-extract(epoch from statement_timestamp())))::integer;
    return;
  end if;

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

-- User-authorized policy. Pin reused from the signed eighti-mailcheck-v1
-- enrollment. Policy lifetime is bounded by its source connection. A repeat
-- migration must never reactivate a suspended or changed approval.
insert into invocation_api.workload_approvals
(tenant,subject_pin,tool,owner_org,provider_kind,audience,scopes,enabled,approval_ref)
values ('re8ch','a031cb9a671d0bce2c0a8bb3ae94661abc948e64befb4f60b374aac0921f5c97',
 'tool://8iops/stalwart-agent-tools','8iops','stalwart','https://tools.service.re8ch.com/stalwart/mcp',
 '["contacts.read","contacts.write","calendar.read","calendar.subscribe"]',true,
 'biziops/identity-gitops#718/zenith-directory') on conflict do nothing;

notify pgrst, 'reload schema';
commit;
