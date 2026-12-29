-- Signed follow-up to #718. No passwords, JMAP tokens or subjects in policy.
begin;
set local role re8ch_billing_migrator;
set local lock_timeout='2s';
set local statement_timeout='15s';

create table if not exists invocation_api.renewal_policy(
 approval text primary key references invocation_api.workload_approvals(approval_ref),
 window_seconds integer not null check(window_seconds>0),
 ttl_seconds integer not null check(ttl_seconds>window_seconds),
 enabled boolean not null
);
revoke all on invocation_api.renewal_policy from public,billing_commerce_runtime;
-- Match the provider's existing 14-day early rotation and 90-day maximum.
insert into invocation_api.renewal_policy values
 ('biziops/identity-gitops#718/zenith-directory',14*86400,90*86400,true)
 on conflict do nothing;

-- Record the first verified request in each renewal window. Background
-- projection reads alone must never create an indefinitely renewable lease.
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
       or not policy.scopes @> lease.approved_scopes or lease.expires<>excluded.expires
       or exists (select from invocation_api.renewal_policy rp
                   where rp.approval=lease.approval_ref and rp.enabled
                     and lease.requested_at<to_timestamp(lease.expires-rp.window_seconds)
                     and statement_timestamp()>=to_timestamp(lease.expires-rp.window_seconds));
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

-- Keep actual expiry separate from permission to prepare the replacement.
drop function if exists invocation_api.resolve_collaboration_projection(text,uuid,text,text);
create function invocation_api.resolve_collaboration_projection(
 p_tenant text,p_subject uuid,p_provider_ref text,p_tool_ref text)
returns table(tenant text,subject text,workload_subject text,provider_credential_ref text,
 binding_ref text,account_id text,scopes jsonb,expires bigint,renew_until bigint)
language sql stable strict security definer set search_path=pg_catalog,pg_temp as $$
 with candidates as materialized (select * from invocation_api.workload_candidate(p_tenant,p_subject,p_tool_ref))
 select c.tenant,c.subject,c.workload_subject,c.provider_credential_ref,c.binding_ref,c.account_id,
        l.approved_scopes,least(c.expires,l.expires),
        case when rp.enabled and l.expires=c.expires
               and statement_timestamp()>=to_timestamp(c.expires-rp.window_seconds)
               and l.requested_at>=to_timestamp(c.expires-rp.window_seconds)
             then least(c.expires+rp.ttl_seconds,floor(extract(epoch from a.expires_at))::bigint)
             else least(c.expires,l.expires) end
 from candidates c join invocation_api.workload_leases l on
   l.approval_ref=c.approval_ref and l.binding=c.binding_ref and c.revision=l.revision
 join invocation_api.workload_approvals a on a.approval_ref=l.approval_ref
 left join invocation_api.renewal_policy rp on rp.approval=l.approval_ref
 where nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'iss'='tenant-invocation-credential-rotator'
   and (select count(*) from candidates)=1 and c.provider_credential_ref=p_provider_ref
   and c.scopes @> l.approved_scopes and l.expires>extract(epoch from statement_timestamp())+60
$$;
revoke all on function invocation_api.resolve_collaboration_projection(text,uuid,text,text) from public;
grant execute on function invocation_api.resolve_collaboration_projection(text,uuid,text,text) to billing_commerce_runtime;

-- The credential custodian submits the actual newly observed credential
-- deadline after re-reading the exact instance, account and provider grant.
-- Epoch, owner, connection state and provider binding are checked again here.
create or replace function invocation_api.renew_collaboration_lease(
 p_tenant text,p_subject uuid,p_provider_ref text,p_tool_ref text,
 p_account_id text,p_credential_expires bigint)
returns table(expires bigint)
language plpgsql volatile security definer strict set search_path=pg_catalog,pg_temp as $$
declare
 proj record;
 permission record;
 deadline bigint;
begin
 select * into strict proj from invocation_api.resolve_collaboration_projection(
   p_tenant,p_subject,p_provider_ref,p_tool_ref);
 if proj.account_id is distinct from p_account_id or p_credential_expires<proj.expires
    or p_credential_expires>proj.renew_until then return; end if;
 if p_credential_expires=proj.expires then return query select proj.expires; return; end if;
 select a.approval_ref,c.revision,rp.ttl_seconds into strict permission
   from invocation_api.workload_candidate(p_tenant,p_subject,p_tool_ref) c
   join invocation_api.workload_approvals a on a.approval_ref=c.approval_ref
   join invocation_api.renewal_policy rp on rp.approval=a.approval_ref
   where c.binding_ref=proj.binding_ref and rp.enabled and a.enabled for share of a,rp;
 if p_credential_expires>floor(extract(epoch from statement_timestamp()))+permission.ttl_seconds
   then return; end if;

 update tenant_runtime.collaboration_connections b set expires=p_credential_expires
 where b.ref=proj.binding_ref and b.tenant=p_tenant and b.subject=p_subject::text
   and b.workload_subject=b.subject and b.state='Ready' and b.account_id=p_account_id
   and b.provider_credential_ref=p_provider_ref and b.expires=proj.expires
   and b.expires>extract(epoch from statement_timestamp())+60
 returning b.expires into strict deadline;
 update invocation_api.workload_leases l set expires=deadline
 where l.binding=proj.binding_ref and l.approval_ref=permission.approval_ref and l.revision=permission.revision
   and l.expires=proj.expires and l.approved_scopes=proj.scopes returning l.expires into strict deadline;
 return query select deadline;
exception when no_data_found or too_many_rows then return;
end $$;
revoke all on function invocation_api.renew_collaboration_lease(text,uuid,text,text,text,bigint) from public;
grant execute on function invocation_api.renew_collaboration_lease(text,uuid,text,text,text,bigint) to billing_commerce_runtime;
notify pgrst,'reload schema';
commit;
