begin;
-- Ordinary tenant grants are distinct from SQL073 platform administrator grants.
create table core.tenant_agent_grants (
 id uuid primary key default gen_random_uuid(),
 subject_id uuid not null references auth.users(id),
 owner_id uuid not null references auth.users(id),
 owner_session uuid not null,
 owner_decision timestamptz not null,
 owner_generation timestamptz not null,
 member_generation timestamptz not null,
 seal_generation timestamptz not null,
 runtime_uid uuid not null,
 sandbox_id text not null,
 tenant_ref text not null check (tenant_ref <> 'admin'),
 issued_at timestamptz not null default clock_timestamp(),
 valid_until timestamptz not null,
 revoked_at timestamptz,
 check (subject_id <> owner_id and issued_at < valid_until)
);
create unique index tenant_agent_grant_subject on core.tenant_agent_grants(subject_id) where revoked_at is null;
create unique index tenant_agent_grant_runtime on core.tenant_agent_grants(runtime_uid) where revoked_at is null;
create unique index tenant_agent_grant_sandbox on core.tenant_agent_grants(sandbox_id) where revoked_at is null;
alter table core.tenant_agent_grants owner to supabase_admin;
alter table core.tenant_agent_grants enable row level security;
revoke all on core.tenant_agent_grants from public,anon,authenticated,service_role;

-- A permit is valid only alongside a current sealed receipt. Renewing the receipt
-- can advance its expiry but cannot move this grant to a new owner or runtime.
create function api.tenant_agent_session_permit(p_id uuid, p_subject uuid, p_runtime uuid, p_sandbox text, p_tenant text)
returns jsonb language sql volatile security definer set search_path=pg_catalog,pg_temp as $$
 select jsonb_build_object('authorizationId',g.id,'userId',g.subject_id,'runtimeUID',g.runtime_uid,
 'providerSandboxId',g.sandbox_id,'organizationRef',g.tenant_ref,'standingGrantUntil',g.valid_until,
 'expiresAt',least(g.valid_until,b.expires_at),'purpose','tenant-agent')
 from core.tenant_agent_grants g
 join core.agent_session_bootstraps b on b.user_id=g.subject_id and b.actor_id=g.owner_id
  and b.created_at=g.seal_generation and b.state='sealed' and b.expires_at>clock_timestamp()
  and b.custody_ref='credential://agent-session/'||g.runtime_uid::text
 join auth.users u on u.id=g.subject_id and u.deleted_at is null and u.email_confirmed_at is not null
 join auth.users h on h.id=g.owner_id and h.deleted_at is null and h.email_confirmed_at is not null
 join core.organization_members m on m.user_id=u.id and m.tenant_ref=g.tenant_ref
  and m.status='active' and m.updated_at=g.member_generation
 join core.organization_members o on o.user_id=h.id and o.tenant_ref='admin' and o.role='owner'
  and o.status='active' and o.updated_at=g.owner_generation
 join core.platform_session_entitlements e on e.session_id=g.owner_session and e.user_id=h.id
  and e.allowed and e.decided_at=g.owner_decision
 where g.id=p_id and g.subject_id=p_subject and g.runtime_uid=p_runtime and g.sandbox_id=p_sandbox
  and g.tenant_ref=p_tenant and g.revoked_at is null and g.valid_until>clock_timestamp()
  and b.target @> jsonb_build_object('userId',u.id,'expectedEmail',u.email,'runtimeUID',p_runtime,
   'providerSandboxId',p_sandbox,'organizationRef',p_tenant,'agentManaged',true)
  and not exists(select from core.organization_members where user_id=u.id and tenant_ref='admin' and status='active')
  and not exists(select from core.managed_admin_agent_targets where user_id in (u.id,h.id))
$$;

create function api.tenant_agent_authorize(p_subject uuid,p_runtime uuid,p_sandbox text,p_tenant text,p_until timestamptz)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 h uuid:=api.current_user_id(); jwt jsonb:=current_setting('request.jwt.claims',true)::jsonb;
 sid uuid:=(jwt->>'session_id')::uuid; item uuid; result jsonb;
begin
 if jwt->>'role' is distinct from 'authenticated' or h is null or sid is null or h=p_subject
 or jwt->>'sub' is distinct from h::text or core.has_platform_session(h) is not true
 or p_until is null or p_until<=clock_timestamp() or p_until>clock_timestamp()+interval '7 days'
 or p_tenant is null or p_tenant='admin' or nullif(p_sandbox,'') is null then
  raise exception 'owner approval and bounded tenant scope required' using errcode='42501';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(p_subject::text,0));
 update core.tenant_agent_grants set revoked_at=clock_timestamp()
 where subject_id=p_subject and owner_id=h and revoked_at is null and valid_until<=clock_timestamp();
 select id into item from core.tenant_agent_grants where subject_id=p_subject and owner_id=h
  and owner_session=sid and valid_until=p_until and revoked_at is null;
 if item is null then
  insert into core.tenant_agent_grants(subject_id,owner_id,owner_session,owner_decision,owner_generation,
   member_generation,seal_generation,runtime_uid,sandbox_id,tenant_ref,valid_until)
  select b.user_id,h,sid,e.decided_at,o.updated_at,m.updated_at,b.created_at,p_runtime,p_sandbox,p_tenant,p_until
  from core.agent_session_bootstraps b
  join core.organization_members m on m.user_id=b.user_id and m.tenant_ref=p_tenant and m.status='active'
  join core.organization_members o on o.user_id=h and o.tenant_ref='admin' and o.role='owner' and o.status='active'
  join core.platform_session_entitlements e on e.user_id=h and e.session_id=sid and e.allowed
  where b.user_id=p_subject and b.actor_id=h and b.state='sealed' returning id into item;
 end if;
 result:=api.tenant_agent_session_permit(item,p_subject,p_runtime,p_sandbox,p_tenant);
 if result is null then raise exception 'exact live seal required' using errcode='42501'; end if;
 return result;
end $$;

create function api.tenant_agent_revoke(p_id uuid) returns boolean
language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare h uuid:=api.current_user_id();
begin
 if core.has_platform_session(h) is not true then raise exception 'platform owner required' using errcode='42501'; end if;
 update core.tenant_agent_grants set revoked_at=clock_timestamp()
 where id=p_id and owner_id=h and revoked_at is null;
 return found;
end $$;
alter function api.tenant_agent_session_permit(uuid,uuid,uuid,text,text) owner to supabase_admin;
alter function api.tenant_agent_authorize(uuid,uuid,text,text,timestamptz) owner to supabase_admin;
alter function api.tenant_agent_revoke(uuid) owner to supabase_admin;
revoke all on function api.tenant_agent_session_permit(uuid,uuid,uuid,text,text),
 api.tenant_agent_authorize(uuid,uuid,text,text,timestamptz),api.tenant_agent_revoke(uuid)
 from public,anon,authenticated,service_role;
grant execute on function api.tenant_agent_session_permit(uuid,uuid,uuid,text,text) to service_role;
grant execute on function api.tenant_agent_authorize(uuid,uuid,text,text,timestamptz),api.tenant_agent_revoke(uuid) to authenticated;
commit;
