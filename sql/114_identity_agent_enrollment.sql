begin;

-- The subject and organization owner must independently present the same tuple.
-- A pending request confers no access. The existing login challenges the key.
create table core.agent_key_requests (
 key_id uuid primary key default gen_random_uuid(),
 subject_id uuid not null references auth.users(id),
 subject_generation timestamptz not null,
 runtime_uid uuid not null,
 public_key text not null check(public_key ~ '^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]$'),
 valid_until timestamptz not null,
 requested_at timestamptz not null default clock_timestamp(),
 approved_by uuid references auth.users(id),
 approved_at timestamptz,
 owner_generation timestamptz,
 revoked_by uuid references auth.users(id),
 revoked_at timestamptz
);
alter table core.agent_key_requests owner to supabase_admin;
revoke all on core.agent_key_requests from public, anon, authenticated, service_role;
create unique index agent_pending_subject on core.agent_key_requests(subject_id)
 where approved_at is null and revoked_at is null;

create view core.agent_enrollment_members as
 select m.user_id,m.updated_at,m.role
 from core.organization_members m
 join core.organizations o on o.tenant_ref=m.tenant_ref and o.kind='enterprise' and o.status='active'
 join auth.users u on u.id=m.user_id and u.deleted_at is null and u.email_confirmed_at is not null
 where m.tenant_ref='re8ch' and m.status='active'
 and not exists(select from core.managed_admin_agent_targets a where a.user_id=m.user_id);
alter view core.agent_enrollment_members owner to supabase_admin;
revoke all on core.agent_enrollment_members from public, anon, authenticated, service_role;

create function api.agent_key_enrollment(p_action text,p_tenant text,p_key uuid,
 p_subject uuid,p_runtime uuid,p_public text,p_until timestamptz)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 actor uuid:=api.current_user_id();
 claims jsonb:=nullif(current_setting('request.jwt.claims',true),'')::jsonb;
 member_version timestamptz;
 owner_version timestamptz;
 request core.agent_key_requests;
begin
 if p_tenant is distinct from 're8ch' or actor is null or p_subject is null
 or claims->>'role' is distinct from 'authenticated' or claims->>'sub' is distinct from actor::text
 or auth.platform_session_active() is not true
 or not exists(select from core.user_active_organizations where user_id=actor and tenant_ref=p_tenant) then
  raise exception 'verified organization session required' using errcode='42501';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(p_subject::text,114));
 select updated_at into owner_version from core.agent_enrollment_members
 where user_id=actor and role='owner' and actor<>p_subject;
 if p_action='revoke' then
  update core.agent_key_requests set revoked_by=actor,revoked_at=clock_timestamp()
  where key_id=p_key and subject_id=p_subject and revoked_at is null
   and (actor=p_subject or owner_version is not null) returning * into request;
  if not found then raise exception 'revocation denied' using errcode='42501'; end if;
  update core.agent_device_keys set revoked_at=request.revoked_at
  where key_id=p_key and revoked_at is null;
  return jsonb_build_object('keyId',p_key,'state','revoked');
 end if;
 select updated_at into member_version from core.agent_enrollment_members
 where user_id=p_subject and role='member'
 and not exists(select from core.organization_members where user_id=p_subject and tenant_ref='admin' and status='active');
 if member_version is null or p_runtime is null or p_public is null or p_until is null
 or not isfinite(p_until) or p_until<=clock_timestamp() or p_until>clock_timestamp()+interval '7 days' then
  raise exception 'invalid enrollment' using errcode='42501';
 end if;
 if p_action='request' and actor=p_subject and p_key is null then
  update core.agent_key_requests set revoked_by=actor,revoked_at=clock_timestamp()
  where subject_id=actor and approved_at is null and revoked_at is null;
  insert into core.agent_key_requests(subject_id,subject_generation,runtime_uid,public_key,valid_until)
   values(actor,member_version,p_runtime,p_public,p_until) returning * into request;
  return jsonb_build_object('keyId',request.key_id,'state','pending','validUntil',request.valid_until);
 end if;
 if p_action='approve' and owner_version is not null then
  update core.agent_key_requests set approved_by=actor,approved_at=clock_timestamp(),owner_generation=owner_version
  where key_id=p_key and subject_id=p_subject and subject_generation=member_version
   and runtime_uid=p_runtime and public_key=p_public and valid_until=p_until
   and requested_at>clock_timestamp()-interval '15 minutes' and approved_at is null and revoked_at is null
  returning * into request;
  if found then
   insert into core.agent_device_keys(key_id,subject_id,runtime_uid,public_key,member_generation,valid_until)
    values(p_key,p_subject,p_runtime,p_public,member_version,p_until);
   return jsonb_build_object('keyId',p_key,'state','approved');
  end if;
 end if;
 raise exception 'enrollment denied' using errcode='42501';
end $$;
alter function api.agent_key_enrollment(text,text,uuid,uuid,uuid,text,timestamptz) owner to supabase_admin;
revoke all on function api.agent_key_enrollment(text,text,uuid,uuid,uuid,text,timestamptz) from public,anon,service_role;
grant execute on function api.agent_key_enrollment(text,text,uuid,uuid,uuid,text,timestamptz) to authenticated;

-- Preserve the original membership gates, including for owner-provisioned keys.
alter view core.live_agent_device_keys rename to eligible_agent_device_keys;
create view core.live_agent_device_keys as
 select k.* from core.eligible_agent_device_keys k
 join core.agent_enrollment_members m on m.user_id=k.subject_id and m.role='member'
 left join core.agent_key_requests r on r.key_id=k.key_id
 where r.key_id is null or (r.approved_at is not null and r.revoked_at is null and exists(
  select from core.agent_enrollment_members o where o.user_id=r.approved_by
   and o.role='owner' and o.updated_at=r.owner_generation));
alter view core.live_agent_device_keys owner to supabase_admin;
revoke all on core.live_agent_device_keys from public,anon,authenticated,service_role;
notify pgrst, 'reload schema';
commit;
