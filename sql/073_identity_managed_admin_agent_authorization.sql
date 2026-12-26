begin;

-- SQL073 is a fresh migration, not an upgrade of an installed draft.
-- Fail closed on name collisions, including an installed draft RPC.
do $$
begin
 if to_regprocedure('api.platform_managed_admin_agent_session(text,jsonb,jsonb)') is not null then
  raise exception 'remove installed draft authority before applying SQL073';
 end if;
end $$;

create table core.managed_admin_agent_targets(
 user_id uuid primary key references auth.users(id),
 email text not null unique,
 runtime_uid uuid not null unique,
 provider_sandbox_id text not null unique
);

insert into core.managed_admin_agent_targets values
 ('a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd','aurora@re8ch.com','43aafdd3-a1aa-4e90-9f65-9b0ae08eb436','1ec5b2aff241444abfa0540eff315be1'),
 ('789281c2-4061-4e77-b9fd-39d7cec19a86','eclipse@re8ch.com','60f6d9f9-df2a-4154-873f-f4ffe5f65b82','7064d90f5c6b4c79a54171a7abac52c5'),
 ('01c1f48a-4dbb-41c3-b40f-91eaf95601d3','magnetar@re8ch.com','8dd4d6ec-c251-4454-8144-17aef42a29bf','6096dc1123dc4d97993f20d5346bf28a'),
 ('684ba73e-9b76-4304-a596-b1b79369503c','nebula@re8ch.com','9889ac58-f1e1-49c9-99ab-12406d6dc53a','982e2bf2939f4dba9e61e08ca19ba56a'),
 ('c0205824-f743-4fb2-829e-fc5787c37332','pulsar@re8ch.com','ca4d67f4-abcd-4b5d-8c92-9e129b04a8b6','c83a2664474843b58fb30681d53448fa'),
 ('45904ee8-df18-48f2-b5aa-0366a8631a47','quasar@re8ch.com','300e51ad-005d-4a3f-b649-d32617cbebd3','431edef4fa4c4263b0490cb9c3439597'),
 ('c5eb8c4e-b5df-4fdb-85d8-ef0efabe1f82','redshift@re8ch.com','d369edfd-c542-4a9f-a481-e98aca9a9683','ff4edcd0e5884c06a290626aac548eb5'),
 ('8336188a-26d4-4f98-98e8-04a4afda6bd3','solaris@re8ch.com','fda6fc44-b8d2-461f-a234-96d2377bf8ad','0484046c7f5a422480c421fa083325c9'),
 ('89231e9b-a323-4034-80a3-c04e068269f7','supernova@re8ch.com','a33dfe0d-34e4-44a6-87bf-8639d8bedf1f','9bd4b8c9cdb641548158f9d780ca6856'),
 ('719d72b1-ce78-467a-9cdf-76c852ebf379','zenith@re8ch.com','001a4c5c-d93b-4228-b9fd-5f46280de65a','56b6136589ba49f6ba0c39bd01b5523d');

create table core.managed_admin_agent_authorizations(
 id uuid primary key default gen_random_uuid(),
 request_key text not null unique check(length(request_key) between 16 and 128),
 user_id uuid not null references core.managed_admin_agent_targets,
 email text not null, runtime_uid uuid not null, provider_sandbox_id text not null,
 actor_id uuid not null check(actor_id<>user_id), owner_session_id uuid not null,
 owner_generation timestamptz not null, admin_generation timestamptz not null,
 source_generation timestamptz not null, owner_decision timestamptz not null,
 created_at timestamptz not null, deadline timestamptz not null,
 standing_grant_until timestamptz not null,
 check(created_at<deadline and deadline<=created_at+interval '1 hour'
       and deadline<=standing_grant_until and standing_grant_until<=created_at+interval '24 hours'),
 state text not null default 'requested' check(state in
 ('requested','planned','reserved','login_started','sealed','refreshing','recovery','revoking','revoked','cancelled')),
 version bigint not null default 1,
 plan_hash text check(plan_hash ~ '^[0-9a-f]{64}$'),
 previous_revision text check(length(previous_revision) between 1 and 128),
 previous_plan_hash text check(previous_plan_hash ~ '^[0-9a-f]{64}$'),
 previous_expires_at timestamptz, plan_until timestamptz check(plan_until<=deadline),
 runtime_generation bigint check(runtime_generation>=0),
 revision bigint check(revision>0),
 session_id uuid unique, lease_until timestamptz check(lease_until<=standing_grant_until),
 lease_decision timestamptz, refresh_ceiling timestamptz,
 recovery_from text, custody_attempt_at timestamptz
);
create unique index managed_admin_agent_subject_slot on core.managed_admin_agent_authorizations(user_id)
 where state not in ('revoked','cancelled');
create unique index managed_admin_agent_runtime_slot on core.managed_admin_agent_authorizations(runtime_uid)
 where state not in ('revoked','cancelled');

create table core.managed_admin_agent_authorization_events(
 authorization_id uuid not null references core.managed_admin_agent_authorizations,
 version bigint not null, state text not null, revision bigint, session_id uuid,
 lease_until timestamptz, occurred_at timestamptz not null default clock_timestamp(),
 primary key(authorization_id,version)
);

alter table core.managed_admin_agent_targets owner to supabase_admin;
alter table core.managed_admin_agent_authorizations owner to supabase_admin;
alter table core.managed_admin_agent_authorization_events owner to supabase_admin;
alter table core.managed_admin_agent_targets enable row level security;
alter table core.managed_admin_agent_authorizations enable row level security;
alter table core.managed_admin_agent_authorization_events enable row level security;
revoke all on core.managed_admin_agent_targets,core.managed_admin_agent_authorizations,
 core.managed_admin_agent_authorization_events from public,anon,authenticated,service_role;

create function core.maa_audit() returns trigger language plpgsql
 set search_path=pg_catalog,pg_temp as $$
begin
 insert into core.managed_admin_agent_authorization_events(authorization_id,version,state,revision,session_id,lease_until)
 values(new.id,new.version,new.state,new.revision,new.session_id,new.lease_until);
 return null;
end $$;
create trigger maa_event after insert or update on core.managed_admin_agent_authorizations
 for each row execute function core.maa_audit();

-- The subtransaction deliberately rolls back its GUC changes, including when
-- there was no claims setting on entry. PL/pgSQL local variables survive it.
create function core.maa_live(p_id uuid) returns boolean language plpgsql volatile
 security definer set search_path=pg_catalog,pg_temp as $$
declare
 r core.managed_admin_agent_authorizations; ok boolean:=false;
begin
 select a.* into r from core.managed_admin_agent_authorizations a
 join core.managed_admin_agent_targets t using(user_id,email,runtime_uid,provider_sandbox_id)
 join auth.users u on u.id=a.user_id and u.email=a.email and u.deleted_at is null and u.email_confirmed_at is not null
 join auth.users h on h.id=a.actor_id and h.deleted_at is null and h.email_confirmed_at is not null
 join core.organization_members o on o.user_id=h.id and o.tenant_ref='admin' and o.role='owner'
  and o.status='active' and o.updated_at=a.owner_generation
 join core.organization_members m on m.user_id=u.id and m.tenant_ref='admin' and m.role in ('owner','admin')
  and m.status='active' and m.updated_at=a.admin_generation
 join core.organization_members s on s.user_id=u.id and s.tenant_ref='re8ch' and s.status='active'
  and s.updated_at=a.source_generation
 join core.platform_session_entitlements e on e.session_id=a.owner_session_id and e.user_id=h.id
  and e.allowed and e.decided_at=a.owner_decision
 where a.id=p_id and a.standing_grant_until>clock_timestamp()
 and a.state not in ('revoking','revoked','cancelled')
 and not exists(select from core.managed_admin_agent_targets where user_id=h.id);
 if not found then return false; end if;
 begin
  perform set_config('request.jwt.claims',jsonb_build_object('sub',r.actor_id,'session_id',r.owner_session_id)::text,true);
  ok:=api.current_user_id()=r.actor_id and core.has_platform_session(r.actor_id);
  raise exception using errcode='Z0730',message='restore claims';
 exception when sqlstate 'Z0730' then null;
 end;
 return ok is true;
end $$;

create function core.maa_meta(r core.managed_admin_agent_authorizations) returns jsonb
 language sql stable set search_path=pg_catalog,pg_temp as $$
 select jsonb_strip_nulls(jsonb_build_object(
  'authorizationId',r.id,'version',r.version,'state',r.state,'userId',r.user_id,
  'expectedEmail',r.email,'runtimeUID',r.runtime_uid,'providerSandboxId',r.provider_sandbox_id,
  'organizationRef','re8ch','loginMethod','one-time-link','agentManaged',true,
  'loginStarted',exists(select from core.managed_admin_agent_authorization_events ev where ev.authorization_id=r.id and ev.state='login_started'),
  'createdAt',r.created_at,'deadline',r.deadline,'standingGrantUntil',r.standing_grant_until,
  'expiresAt',coalesce(r.lease_until,r.plan_until,r.deadline),'grantExpiresAt',r.standing_grant_until,
  'authorizationPlanHash',r.plan_hash,'purpose','managed-admin-agent','actorUserId',r.actor_id,
  'custodyRef','credential://agent-session/'||r.runtime_uid::text,
  'planHash',r.plan_hash,'planUntil',r.plan_until,'previousRevision',r.previous_revision,
  'previousPlanHash',r.previous_plan_hash,'previousExpiresAt',r.previous_expires_at,
  'runtimeGeneration',r.runtime_generation::text,'revision',r.revision::text,'sessionId',r.session_id,
  'leaseUntil',r.lease_until,'refreshCeiling',r.refresh_ceiling,'recoveryFrom',r.recovery_from))
$$;

create function api.managed_admin_agent_request(p_action text,p_target jsonb) returns jsonb
 language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 h uuid:=api.current_user_id(); jwt jsonb:=current_setting('request.jwt.claims',true)::jsonb;
 sid uuid:=(jwt->>'session_id')::uuid; k text:=p_target->>'idempotencyKey';
 t core.managed_admin_agent_targets; r core.managed_admin_agent_authorizations;
 tm timestamptz; og timestamptz; od timestamptz;
begin
 if p_action is null or p_action not in ('plan','apply','status','inspect','revoke','cancel')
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

-- Private wire contract: a custody callback echoes the operation fence
-- (authorizationId, version, userId, runtimeUID, providerSandboxId, custodyRef).
-- The runtime binds that fence to the actual slot; it must not manufacture
-- callbacks by echoing an unverified request. Decimal revisions are monotonic
-- within a runtime generation. An opaque legacy previousRevision is only an
-- equality fence for Aurora. An absent slot still has a generation fence.
create function api.managed_admin_agent_work(p_action text,p_authorization_id uuid,p_expected_version bigint,
 p_evidence jsonb default '{}') returns jsonb language plpgsql volatile security definer
 set search_path=pg_catalog,pg_temp as $$
declare
 r core.managed_admin_agent_authorizations; e jsonb:=p_evidence;
 tm timestamptz; ex timestamptz; px timestamptz; rev bigint; gen bigint; sid uuid;
 prior text; ph text; pph text; phase text; next_state text; ok boolean;
 fence jsonb; extras text[]; f text;
begin
 select * into strict r from core.managed_admin_agent_authorizations where id=p_authorization_id for update;
 tm:=clock_timestamp();
 if r.version is distinct from p_expected_version or p_action is null then raise exception 'stale operation fence'; end if;
 if jsonb_typeof(e) is distinct from 'object' or octet_length(e::text)>4096 then raise exception 'invalid metadata'; end if;

 if p_action='reconcile-status' and e='{}' then return core.maa_meta(r); end if;
 -- Negative transitions must remain possible when positive authority is lost.
 if p_action='recovery' and e='{}' and r.state in ('reserved','login_started','refreshing') then
  update core.managed_admin_agent_authorizations set recovery_from=state,state='recovery',version=version+1
   where id=r.id returning * into r;
  return core.maa_meta(r);
 end if;

 if p_action<>'cleanup-complete' and (core.maa_live(r.id) is not true
  or (p_action in ('attest-plan','claim-login','complete') and coalesce(r.plan_until,r.deadline)<=clock_timestamp())
  or (p_action='refresh-complete' and r.lease_until<=clock_timestamp())) then raise exception 'standing authority lost'; end if;
 phase:=case when r.state='recovery' then r.recovery_from else r.state end;
 if p_action='reserve' then
  if e<>'{}' or r.state<>'planned' or (r.plan_until>clock_timestamp()) is not true then raise exception 'reservation unavailable'; end if;
  update core.managed_admin_agent_authorizations set state='reserved',version=version+1 where id=r.id returning * into r;
  return core.maa_meta(r);
 end if;

 fence:=jsonb_build_object('authorizationId',r.id,'version',r.version,'userId',r.user_id,'runtimeUID',r.runtime_uid,
  'providerSandboxId',r.provider_sandbox_id,'custodyRef','credential://agent-session/'||r.runtime_uid::text);
 if not e @> fence then raise exception 'wrong custody fence'; end if;
 extras:=case p_action
  when 'attest-plan' then array['state','planHash','expiresAt','previousRevision','previousPlanHash','previousExpiresAt','runtimeGeneration']
  when 'claim-login' then array['state','planHash','expiresAt','previousRevision','previousPlanHash','previousExpiresAt','runtimeGeneration','revision']
  when 'complete' then array['state','planHash','expiresAt','previousRevision','previousPlanHash','previousExpiresAt','runtimeGeneration','revision','sessionId']
  when 'refresh-complete' then array['state','planHash','expiresAt','previousRevision','previousPlanHash','previousExpiresAt','runtimeGeneration','revision','sessionId']
  when 'cleanup-complete' then array['state','runtimeGeneration','revision','fencedThroughVersion','knownSessionsClosed']
  else null end;
 if extras is null then raise exception 'unknown work operation'; end if;
 if (e-array(select jsonb_object_keys(fence))-extras)<>'{}' then raise exception 'unexpected receipt fields'; end if;
 foreach f in array extras loop
  if e->>f is null then raise exception 'missing receipt field'; end if;
 end loop;
 gen:=(e->>'runtimeGeneration')::bigint;
 if gen<0 or (r.runtime_generation is not null and
  (case when p_action='cleanup-complete' then gen<r.runtime_generation else gen<>r.runtime_generation end)) then
  raise exception 'wrong generation';
 end if;
 if 'revision'=any(extras) then
  rev:=(e->>'revision')::bigint;
  if rev<=coalesce(r.revision,0) then raise exception 'stale custody revision'; end if;
 end if;

 if p_action='cleanup-complete' then
  -- Runtime tombstones this intent through its revoking version before
  -- acknowledging: delayed reserve/seal/refresh messages cannot publish.
  -- Unknown publication or unknown logout scope is NOT cleanup proof.
  if (r.session_id is null and exists(select from core.managed_admin_agent_authorization_events ev where ev.authorization_id=r.id and ev.state='login_started')) then
   raise exception 'unknown login outcome requires verified session recovery';
  end if;
  if r.state<>'revoking' or e->>'state'<>'revoked' or e->'knownSessionsClosed'<>'true'::jsonb
   or (e->>'fencedThroughVersion')::bigint<>r.version then raise exception 'cleanup not proved'; end if;
  update core.platform_session_entitlements set allowed=false,decided_at=clock_timestamp()
   where session_id=r.session_id and user_id=r.user_id and allowed and decided_at=r.lease_decision;
  next_state:='revoked';
 else
  ph:=e->>'planHash'; pph:=e->>'previousPlanHash'; prior:=e->>'previousRevision';
  ex:=(e->>'expiresAt')::timestamptz; px:=(e->>'previousExpiresAt')::timestamptz;
  tm:=clock_timestamp();
  if not isfinite(ex) or not isfinite(px) or ex<=tm or ex>r.standing_grant_until
   or ph!~'^[0-9a-f]{64}$' or pph!~'^[0-9a-f]{64}$' or length(prior) not between 1 and 128 then
   raise exception 'invalid bounded custody observation';
  end if;
  if p_action='attest-plan' then
   if r.state<>'requested' or e->>'state'<>'planned' or ex>r.deadline or px>tm
    or (prior='absent' and px<>timestamptz 'epoch')
    or (prior<>'absent' and r.email<>'aurora@re8ch.com') then raise exception 'invalid private preview'; end if;
   update core.managed_admin_agent_authorizations set state='planned',version=version+1,plan_hash=ph,
    previous_revision=prior,previous_plan_hash=pph,previous_expires_at=px,plan_until=ex,runtime_generation=gen
    where id=r.id returning * into r;
   return core.maa_meta(r);
  end if;
  if gen is distinct from r.runtime_generation or ph is distinct from r.plan_hash then raise exception 'plan fence mismatch'; end if;
  if p_action='claim-login' then
   if r.state<>'reserved' or e->>'state'<>'reserved' or
    (prior,pph,px,ex) is distinct from (r.previous_revision,r.previous_plan_hash,r.previous_expires_at,r.plan_until)
    then raise exception 'wrong private reservation'; end if;
   if prior ~ '^[0-9]+$' then
    if rev<=prior::numeric then raise exception 'nonmonotonic reserve'; end if;
   end if;
   next_state:='login_started';
  else
   sid:=(e->>'sessionId')::uuid;
   if e->>'state'<>'sealed' or prior is distinct from r.revision::text or pph is distinct from r.plan_hash then
    raise exception 'wrong seal predecessor';
   end if;
   if p_action='complete' then
    if phase<>'login_started' or px is distinct from r.plan_until or ex>r.plan_until or sid=r.owner_session_id then
     raise exception 'invalid first seal';
    end if;
    -- Worker has verified this newly issued GoTrue session, not merely its user.
    insert into core.platform_session_entitlements(session_id,user_id,allowed,decided_at)
     values(sid,r.user_id,true,tm)
     on conflict(session_id) do nothing;
    if not found then raise exception 'session belongs to another account'; end if;
    r.session_id:=sid; r.lease_decision:=tm;
   else
    if phase<>'refreshing' or sid is distinct from r.session_id or px is distinct from r.lease_until
     or (ex>r.lease_until and ex<=r.refresh_ceiling) is not true or not exists
     (select from core.platform_session_entitlements where session_id=sid and user_id=r.user_id
       and allowed and decided_at=r.lease_decision) then raise exception 'invalid refresh seal'; end if;
   end if;
   if ex<=clock_timestamp() or core.maa_live(r.id) is not true then raise exception 'seal authority expired'; end if;
   next_state:='sealed'; r.lease_until:=ex;
  end if;
 end if;
 update core.managed_admin_agent_authorizations set state=next_state,version=version+1,
  revision=rev,runtime_generation=gen,lease_until=r.lease_until,session_id=r.session_id,
  lease_decision=r.lease_decision,recovery_from=null,refresh_ceiling=null
  where id=r.id returning * into r;
 return core.maa_meta(r);
end $$;

create function api.my_managed_admin_agent_authorization() returns jsonb language plpgsql stable
 security definer set search_path=pg_catalog,pg_temp as $$
declare
 jwt jsonb:=current_setting('request.jwt.claims',true)::jsonb;
 h uuid:=api.current_user_id(); r core.managed_admin_agent_authorizations;
begin
 if jwt->>'role'='authenticated' and jwt->>'sub'=h::text and core.has_platform_session(h) is true then
  select a.* into r from core.managed_admin_agent_authorizations a
   join core.platform_session_entitlements e on e.session_id=a.session_id and e.user_id=a.user_id
    and e.allowed and e.decided_at=a.lease_decision
   where a.user_id=h and a.session_id=(jwt->>'session_id')::uuid and a.state in ('sealed','refreshing');
  if found and core.maa_live(r.id) and least(r.lease_until,r.standing_grant_until)>clock_timestamp() then
   return jsonb_build_object('authorized',true,'expiresAt',r.lease_until,'standingGrantUntil',r.standing_grant_until,
    'runtimeUID',r.runtime_uid,'providerSandboxId',r.provider_sandbox_id,
    'userId',r.user_id,'sessionId',r.session_id,'authorizationId',r.id,'version',r.version,
    'organizationRef','re8ch','privilegedOrganizationRef','admin','role','admin',
    'grantExpiresAt',r.standing_grant_until);
  end if;
 end if;
 return '{"authorized":false}'::jsonb;
end $$;

-- Each returned row is a winning, non-repeatable refresh claim. Deliver
-- only after commit. An ambiguous RPC outcome is not permission to refresh.
create function api.claim_managed_admin_agent_renewals(p_limit integer default 2)
 returns setof jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare r core.managed_admin_agent_authorizations; tm timestamptz; n integer:=0;
begin
 if coalesce(p_limit,0)<=0 then return; end if;
 for r in select a.* from core.managed_admin_agent_authorizations a
  where a.state='sealed' and a.lease_until<=clock_timestamp()+interval '10 minutes'
   and a.lease_until>clock_timestamp() and a.lease_until<a.standing_grant_until
  order by a.lease_until,a.id for update skip locked
 loop
  tm:=clock_timestamp();
  if r.lease_until<=tm or r.standing_grant_until<=tm or not core.maa_live(r.id) or not exists
   (select from core.platform_session_entitlements where session_id=r.session_id and user_id=r.user_id
     and allowed and decided_at=r.lease_decision) then continue; end if;
  update core.managed_admin_agent_authorizations set state='refreshing',version=version+1,
   refresh_ceiling=least(tm+interval '1 hour',standing_grant_until)
   where id=r.id and lease_until>clock_timestamp() returning * into r;
  if found then
   return next core.maa_meta(r);
   n:=n+1;
   exit when n>=least(p_limit,2);
  end if;
 end loop;
end $$;


-- Private runtime admission is independent of any stored human bearer. A
-- winning SQL CAS and current owner authority are both required by the worker.
create function api.managed_admin_agent_runtime_permit(p_action text,p_authorization_id uuid,p_expected_version bigint)
 returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare r core.managed_admin_agent_authorizations; permitted boolean;
begin
 select * into r from core.managed_admin_agent_authorizations where id=p_authorization_id;
 if not found or r.version is distinct from p_expected_version then return '{"authorized":false}'::jsonb; end if;
 permitted:=case p_action
  when 'authorize-plan' then r.state='requested'
  when 'authorize-reserve' then r.state='reserved'
  when 'authorize-seal' then r.state='login_started'
  when 'authorize-refresh' then r.state='refreshing'
  when 'authorize-status' then r.state not in ('revoked','cancelled')
  when 'authorize-revoke' then r.state='revoking'
  else false end;
 if not permitted or (p_action<>'authorize-revoke' and core.maa_live(r.id) is not true)
  or (p_action in ('authorize-plan','authorize-reserve','authorize-seal') and coalesce(r.plan_until,r.deadline)<=clock_timestamp())
  or (p_action='authorize-refresh' and r.lease_until<=clock_timestamp()) then
  return '{"authorized":false}'::jsonb;
 end if;
 return core.maa_meta(r)||jsonb_build_object('authorized',true);
end $$;

-- Authority loss contains every non-terminal slot. Cleanup still requires
-- the runtime receipt; expired or ambiguous slots are never freed blindly.
create function api.claim_managed_admin_agent_expiries(p_limit integer default 2)
 returns setof jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare r core.managed_admin_agent_authorizations; n integer:=0;
begin
 if coalesce(p_limit,0)<=0 then return; end if;
 for r in select a.* from core.managed_admin_agent_authorizations a
  where a.state not in ('revoked','cancelled')
   and (a.custody_attempt_at is null or a.custody_attempt_at<clock_timestamp()-interval '1 minute')
  order by a.custody_attempt_at nulls first,a.standing_grant_until,a.id for update skip locked
 loop
  if r.state='revoking' then
   update core.managed_admin_agent_authorizations set version=version+1,custody_attempt_at=clock_timestamp() where id=r.id returning * into r;
   return next core.maa_meta(r); n:=n+1;
   exit when n>=least(p_limit,2); continue;
  end if;
  if core.maa_live(r.id) and
   (case when r.state in ('sealed','refreshing') or r.recovery_from='refreshing' then r.lease_until
    else coalesce(r.plan_until,r.deadline) end)>clock_timestamp() then continue; end if;
  update core.managed_admin_agent_authorizations set state='revoking',version=version+1,custody_attempt_at=clock_timestamp()
   where id=r.id returning * into r;
  return next core.maa_meta(r); n:=n+1;
  exit when n>=least(p_limit,2);
 end loop;
end $$;

create function api.managed_admin_agent_recoveries(p_limit integer default 2)
 returns setof jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare r core.managed_admin_agent_authorizations; n integer:=0;
begin
 if coalesce(p_limit,0)<=0 then return; end if;
 for r in select a.* from core.managed_admin_agent_authorizations a
  where ((a.state='recovery' and a.recovery_from in ('login_started','refreshing'))
    or a.state in ('login_started','refreshing'))
   and (a.custody_attempt_at is null or a.custody_attempt_at<clock_timestamp()-interval '1 minute')
   and not exists(select from core.managed_admin_agent_authorization_events ev
    where ev.authorization_id=a.id and ev.occurred_at>clock_timestamp()-interval '1 minute')
  order by a.custody_attempt_at nulls first,a.created_at,a.id for update skip locked
 loop
  update core.managed_admin_agent_authorizations set custody_attempt_at=clock_timestamp(),version=version+1
   where id=r.id returning * into r;
  return next core.maa_meta(r); n:=n+1;
  exit when n>=least(p_limit,2);
 end loop;
end $$;

alter function core.maa_audit() owner to supabase_admin;
alter function core.maa_live(uuid) owner to supabase_admin;
alter function core.maa_meta(core.managed_admin_agent_authorizations) owner to supabase_admin;
alter function api.managed_admin_agent_request(text,jsonb) owner to supabase_admin;
alter function api.managed_admin_agent_work(text,uuid,bigint,jsonb) owner to supabase_admin;
alter function api.my_managed_admin_agent_authorization() owner to supabase_admin;
alter function api.claim_managed_admin_agent_renewals(integer) owner to supabase_admin;
alter function api.managed_admin_agent_recoveries(integer) owner to supabase_admin;
alter function api.managed_admin_agent_runtime_permit(text,uuid,bigint) owner to supabase_admin;
alter function api.claim_managed_admin_agent_expiries(integer) owner to supabase_admin;

revoke all on function core.maa_audit(),core.maa_live(uuid),core.maa_meta(core.managed_admin_agent_authorizations),
 api.managed_admin_agent_request(text,jsonb),api.managed_admin_agent_work(text,uuid,bigint,jsonb),
 api.my_managed_admin_agent_authorization(),api.claim_managed_admin_agent_renewals(integer),
 api.managed_admin_agent_runtime_permit(text,uuid,bigint),api.claim_managed_admin_agent_expiries(integer),
 api.managed_admin_agent_recoveries(integer)
 from public,anon,authenticated,service_role;
grant execute on function api.managed_admin_agent_request(text,jsonb),api.my_managed_admin_agent_authorization()
 to authenticated;
grant execute on function api.managed_admin_agent_work(text,uuid,bigint,jsonb),api.claim_managed_admin_agent_renewals(integer),
 api.managed_admin_agent_runtime_permit(text,uuid,bigint),api.claim_managed_admin_agent_expiries(integer),
 api.managed_admin_agent_recoveries(integer)
 to service_role;


-- Retain the exact installed base identity check under a private name. Replace
-- the original function in place, preserving its OID and all dependent callers.
do $guard$
declare ddl text;
begin
 if to_regprocedure('core.maa_platform_session_base(uuid)') is not null then raise exception 'base authority already captured'; end if;
 ddl:=pg_get_functiondef('core.has_platform_session(uuid)'::regprocedure);
 if position('FUNCTION core.has_platform_session(' in ddl)=0 then raise exception 'unexpected platform authority definition'; end if;
 execute replace(ddl,'FUNCTION core.has_platform_session(','FUNCTION core.maa_platform_session_base(');
end $guard$;
do $wrapper$
declare arg text;
begin
 select case when proargnames[1] is null then '' else quote_ident(proargnames[1]) end into arg from pg_proc where oid='core.has_platform_session(uuid)'::regprocedure;
 execute format($ddl$create or replace function core.has_platform_session(%s uuid) returns boolean
 language sql stable security definer set search_path=pg_catalog,pg_temp as $fn$
 select core.maa_platform_session_base($1) and
 (not exists(select from core.managed_admin_agent_targets where user_id=$1)
 or exists(select from core.managed_admin_agent_authorizations a
  join core.platform_session_entitlements e on e.session_id=a.session_id and e.user_id=a.user_id
   and e.allowed and e.decided_at=a.lease_decision
  where a.user_id=$1 and a.session_id=(current_setting('request.jwt.claims',true)::jsonb->>'session_id')::uuid
   and a.state in ('sealed','refreshing') and a.lease_until>clock_timestamp()
   and core.maa_live(a.id)))
$fn$;
$ddl$,arg);
end $wrapper$;
alter function core.maa_platform_session_base(uuid) owner to supabase_admin;
alter function core.has_platform_session(uuid) owner to supabase_admin;
revoke all on function core.maa_platform_session_base(uuid) from public,anon,authenticated,service_role;

notify pgrst,'reload schema';
commit;