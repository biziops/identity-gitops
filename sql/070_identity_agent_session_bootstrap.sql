begin;
-- This table records explicit human-admin agent ownership and initialization
-- intent. It never stores a password, login bearer or refresh token.
create table if not exists core.agent_session_bootstraps (
 user_id uuid primary key references auth.users(id),
 target jsonb not null,
 actor_id uuid not null,
 idempotency_key text not null unique,
 plan_hash text not null,
 state text not null check(state in ('planned','reserved','sealed','failed','recovery','revoked')),
 expires_at timestamptz not null,
 custody_ref text,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create table if not exists core.agent_session_bootstrap_events (
 id bigint generated always as identity primary key,
 user_id uuid not null references auth.users(id),actor_id uuid not null,
 target jsonb not null,action text not null,created_at timestamptz not null default now()
);
alter table core.agent_session_bootstrap_events owner to supabase_admin;
alter table core.agent_session_bootstrap_events enable row level security;
revoke all on core.agent_session_bootstrap_events from public,anon,authenticated,service_role;
alter table core.agent_session_bootstraps owner to supabase_admin;
alter table core.agent_session_bootstraps enable row level security;
revoke all on core.agent_session_bootstraps from public,anon,authenticated,service_role;

create or replace function api.platform_agent_session_bootstrap(p_action text,p_target jsonb,p_receipt jsonb default '{}'::jsonb)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 actor uuid:=api.current_user_id();
 target_user uuid; target_runtime uuid; normalized jsonb;
 row core.agent_session_bootstraps%rowtype;
 account auth.users%rowtype;
 hash text; output_ref text;
begin
 if not core.has_platform_session(actor) then raise exception 'platform session required' using errcode='42501';end if;
 if p_action is null or p_action not in ('plan','inspect','reserve','complete','fail','recovery','revoke','cancel') then raise exception 'invalid action' using errcode='22023';end if;
 target_user:=(p_target->>'userId')::uuid;target_runtime:=(p_target->>'runtimeUID')::uuid;
 if target_user is null or target_runtime is null or actor=target_user or (p_target->>'agentManaged') is distinct from 'true' or
    coalesce(p_target->>'organizationRef','') !~ '^[a-z0-9]([-a-z0-9]{0,78}[a-z0-9])?$' or p_target->>'organizationRef'='admin' or
    length(coalesce(p_target->>'providerSandboxId','')) not between 1 and 128 or
    length(coalesce(p_target->>'idempotencyKey','')) not between 16 and 128 or
    length(coalesce(p_target->>'expectedEmail','')) not between 3 and 254 then
  raise exception 'exact managed identity required' using errcode='22023';
 end if;
 normalized:=jsonb_build_object('userId',target_user,'expectedEmail',p_target->>'expectedEmail',
 'organizationRef',p_target->>'organizationRef','runtimeUID',target_runtime,
 'providerSandboxId',p_target->>'providerSandboxId','agentManaged',true);
 -- Serialize only this target. First-login checks are repeated when reserving;
 -- a failed or uncertain initialization never transitions back to planned.
 perform pg_advisory_xact_lock(hashtextextended(target_user::text,0));
 select * into account from auth.users where id=target_user and deleted_at is null;
 if not found or account.email<>p_target->>'expectedEmail' or account.email_confirmed_at is null then
  raise exception 'identity unavailable or unconfirmed' using errcode='42501';
 end if;
 if exists(select 1 from core.organization_members where user_id=target_user and tenant_ref='admin' and status='active') or
 not exists(select 1 from core.organization_members where user_id=target_user and tenant_ref=p_target->>'organizationRef' and status='active') then
  raise exception 'managed identity organization mismatch' using errcode='42501';
 end if;
 select * into row from core.agent_session_bootstraps where user_id=target_user for update;
 if row.user_id is not null and (row.target<>normalized or row.idempotency_key<>p_target->>'idempotencyKey' or row.actor_id<>actor) then
  raise exception 'bootstrap already assigned' using errcode='23505';
 end if;
 if p_action='plan' then
  if row.user_id is null then
   if not auth.agent_first_login_eligible(target_user,p_target->>'expectedEmail') then
    raise exception 'first-login initialization only' using errcode='42501';
   end if;
   hash:=encode(sha256(convert_to(normalized::text||':'||actor::text||':'||(p_target->>'idempotencyKey'),'UTF8')),'hex');
   insert into core.agent_session_bootstraps(user_id,target,actor_id,idempotency_key,plan_hash,state,expires_at)
   values(target_user,normalized,actor,p_target->>'idempotencyKey',hash,'planned',now()+interval '1 hour') returning * into row;
  end if;
 elsif row.user_id is null then
  raise exception 'bootstrap plan required' using errcode='42501';
 elsif p_action='cancel' then
  if row.state<>'planned' or (p_receipt->>'planHash') is distinct from row.plan_hash or
     not auth.agent_first_login_eligible(target_user,p_target->>'expectedEmail') then
   raise exception 'only untouched preview may be cancelled' using errcode='42501';
  end if;
  insert into core.agent_session_bootstrap_events(user_id,actor_id,target,action) values(target_user,actor,normalized,'preview_cancelled');
  delete from core.agent_session_bootstraps where user_id=target_user;
  row.state:='cancelled';
 elsif p_action='reserve' then
  if (p_target->>'planHash') is distinct from row.plan_hash or row.expires_at<=now() then raise exception 'bootstrap plan changed or expired' using errcode='23505';end if;
  if row.state='sealed' then null;
  elsif row.state<>'planned' then raise exception 'bootstrap requires recovery' using errcode='23505';
  elsif not auth.agent_first_login_eligible(target_user,p_target->>'expectedEmail') then
   raise exception 'identity was already initialized' using errcode='42501';
  else update core.agent_session_bootstraps set state='reserved',updated_at=now() where user_id=target_user returning * into row;
  end if;
 elsif p_action='complete' then
  output_ref:='credential://agent-session/'||target_runtime::text;
  if row.state<>'reserved' or (p_receipt->>'state') is distinct from 'sealed' or (p_receipt->>'planHash') is distinct from row.plan_hash or
     (p_receipt->>'custodyRef') is distinct from output_ref or (p_receipt->>'expiresAt')::timestamptz>row.expires_at or
     (p_receipt->>'expiresAt')::timestamptz<=now() then raise exception 'invalid custody acknowledgement' using errcode='42501';end if;
  update core.agent_session_bootstraps set state='sealed',custody_ref=output_ref,expires_at=(p_receipt->>'expiresAt')::timestamptz,updated_at=now() where user_id=target_user returning * into row;
 elsif p_action in ('fail','recovery','revoke','cancel') then
  if row.state not in ('reserved','sealed','failed','recovery') then raise exception 'invalid terminal transition' using errcode='23505';end if;
  update core.agent_session_bootstraps set state=case p_action when 'fail' then 'failed' when 'revoke' then 'revoked' else 'recovery' end,updated_at=now() where user_id=target_user returning * into row;
 end if;
 if row.expires_at<=now() and p_action='plan' then raise exception 'bootstrap expired' using errcode='23505';end if;
 return jsonb_build_object('state',row.state,'planHash',row.plan_hash,'custodyRef',coalesce(row.custody_ref,'credential://agent-session/'||target_runtime::text),'expiresAt',row.expires_at);
end $$;
alter function api.platform_agent_session_bootstrap(text,jsonb,jsonb) owner to supabase_admin;
revoke all on function api.platform_agent_session_bootstrap(text,jsonb,jsonb) from public,anon,service_role;
grant execute on function api.platform_agent_session_bootstrap(text,jsonb,jsonb) to authenticated;
create or replace function api.platform_agent_password_write_allowed(p_user_id uuid)
returns boolean language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
begin
 if not core.has_platform_session(api.current_user_id()) then raise exception 'platform session required' using errcode='42501';end if;
 return not exists(select 1 from core.agent_session_bootstraps where user_id=p_user_id);
end $$;
alter function api.platform_agent_password_write_allowed(uuid) owner to supabase_admin;
revoke all on function api.platform_agent_password_write_allowed(uuid) from public,anon,service_role;
grant execute on function api.platform_agent_password_write_allowed(uuid) to authenticated;
notify pgrst,'reload schema';
commit;
