begin;
set local lock_timeout='3s';
set local statement_timeout='20s';

-- Preserve the existing owner and execute grants. Never create a missing RPC.
do $$
begin
 if to_regprocedure('api.managed_admin_agent_request(text,jsonb)') is null then
  raise exception 'SQL073 required';
 end if;
end $$;

create or replace function api.managed_admin_agent_request(p_action text,p_target jsonb) returns jsonb
 language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 h uuid:=api.current_user_id(); jwt jsonb:=current_setting('request.jwt.claims',true)::jsonb;
 sid uuid:=(jwt->>'session_id')::uuid; k text:=p_target->>'idempotencyKey';
 t core.managed_admin_agent_targets; r core.managed_admin_agent_authorizations;
 tm timestamptz; og timestamptz; od timestamptz;
begin
 if p_action is null or p_action not in ('plan','apply','status','inspect','revoke','cancel','handoff-preflight')
 or jwt->>'role' is distinct from 'authenticated' or h is null or sid is null
 or jwt->>'sub' is distinct from h::text or core.has_platform_session(h) is not true
 or exists(select from core.managed_admin_agent_targets where user_id=h) then
  raise exception 'human platform owner required' using errcode='42501';
 end if;
 select m.updated_at,e.decided_at into og,od from auth.users u
 join core.organization_members m on m.user_id=u.id and m.tenant_ref='admin' and m.status='active' and m.role='owner'
 join core.platform_session_entitlements e on e.user_id=u.id and e.session_id=sid and e.allowed
 where u.id=h and u.deleted_at is null and u.email_confirmed_at is not null;
 if og is null or od is null then raise exception 'current owner required' using errcode='42501'; end if;
 select * into t from core.managed_admin_agent_targets where user_id::text=p_target->>'userId';
 if not found or k is null or length(k) not between 16 and 128 or
 (p_target-'loginMethod') is distinct from jsonb_build_object('userId',t.user_id,'expectedEmail',t.email,
 'runtimeUID',t.runtime_uid,'providerSandboxId',t.provider_sandbox_id,'organizationRef','re8ch',
 'agentManaged',true,'idempotencyKey',k) or
 (p_target?'loginMethod' and p_target->>'loginMethod' is distinct from 'one-time-link') then
  raise exception 'invalid canonical intent' using errcode='22023';
 end if;
 perform pg_advisory_xact_lock(hashtextextended('073:'||t.user_id,0));
 -- The target may have changed while this request waited for the subject lock.
 perform 1 from core.managed_admin_agent_targets x where x.user_id=t.user_id
  and x.email=t.email and x.runtime_uid=t.runtime_uid
  and x.provider_sandbox_id=t.provider_sandbox_id for share;
 if not found then raise exception 'canonical target changed' using errcode='40001'; end if;
 if p_action='handoff-preflight' then
  -- This checks only the existing binding. No caller-provided replacement evidence is accepted.
  perform 1 from core.organization_members o
   join core.platform_session_entitlements e on e.user_id=o.user_id
   join auth.users u on u.id=o.user_id
   where o.user_id=h and o.tenant_ref='admin' and o.role='owner' and o.status='active'
    and o.updated_at=og and e.session_id=sid and e.allowed and e.decided_at=od
    and u.deleted_at is null and u.email_confirmed_at is not null
    and core.has_platform_session(h) is true
    and not exists(select from core.managed_admin_agent_targets where user_id=h);
  if not found then raise exception 'current owner required' using errcode='42501'; end if;
  return jsonb_build_object('state','blocked','independentVerificationRequired',true,
   'authorizationOutstanding',exists(select from core.managed_admin_agent_authorizations a
     where a.user_id=t.user_id and a.state not in ('revoked','cancelled')));
 end if;
 select * into r from core.managed_admin_agent_authorizations where request_key=k for update;
 tm:=clock_timestamp();
 if found then
  if (r.user_id,r.email,r.runtime_uid,r.provider_sandbox_id,r.actor_id)
    is distinct from (t.user_id,t.email,t.runtime_uid,t.provider_sandbox_id,h)
    or (p_action in ('plan','apply') and r.owner_session_id is distinct from sid) then
   raise exception 'intent already assigned' using errcode='23505';
  end if;
  if p_action='cancel' then
   if r.state not in ('requested','planned') then raise exception 'consumed intent'; end if;
   update core.managed_admin_agent_authorizations set state='cancelled',version=version+1 where id=r.id returning * into r;
  elsif p_action='revoke' and r.state not in ('revoking','revoked','cancelled') then
   update core.managed_admin_agent_authorizations set state='revoking',version=version+1 where id=r.id returning * into r;
  end if;
 elsif p_action='plan' then
  insert into core.managed_admin_agent_authorizations(request_key,user_id,email,runtime_uid,provider_sandbox_id,
   actor_id,owner_session_id,owner_generation,owner_decision,admin_generation,source_generation,
   created_at,deadline,standing_grant_until)
  select k,t.user_id,t.email,t.runtime_uid,t.provider_sandbox_id,h,sid,og,od,m.updated_at,s.updated_at,
   tm,tm+interval '1 hour',tm+interval '24 hours'
  from core.organization_members m join core.organization_members s using(user_id)
  where m.user_id=t.user_id and m.tenant_ref='admin' and m.status='active' and m.role in ('owner','admin')
   and s.tenant_ref='re8ch' and s.status='active' returning * into r;
  if not found or core.maa_live(r.id) is not true then raise exception 'standing authority unavailable'; end if;
 else
  raise exception 'no matching request';
 end if;
 return core.maa_meta(r);
end $$;

commit;
