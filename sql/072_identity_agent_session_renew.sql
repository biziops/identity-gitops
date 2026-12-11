begin;
create table if not exists core.agent_session_renewals (
 user_id uuid not null references core.agent_session_bootstraps(user_id),
 target jsonb not null,actor_id uuid not null,idempotency_key text not null unique,
 receipt jsonb not null,state text not null check(state in ('planned','reserved','sealed','failed','recovery','cancelled')),
 updated_at timestamptz not null default now(),primary key(user_id,idempotency_key)
);
create unique index if not exists agent_session_renewals_one_pending on core.agent_session_renewals(user_id) where state in ('planned','reserved','recovery');
alter table core.agent_session_renewals owner to supabase_admin;
alter table core.agent_session_renewals enable row level security;
revoke all on core.agent_session_renewals from public,anon,authenticated,service_role;

create or replace function api.platform_agent_session_renew(p_action text,p_target jsonb,p_receipt jsonb default '{}'::jsonb)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog,pg_temp as $$
declare
 actor uuid:=api.current_user_id();subject uuid:=(p_target->>'userId')::uuid;
 normalized jsonb; prior core.agent_session_bootstraps%rowtype; renewal core.agent_session_renewals%rowtype;
 account auth.users%rowtype; maximum timestamptz; prior_expiry timestamptz;
begin
 if not core.has_platform_session(actor) then raise exception 'platform session required' using errcode='42501';end if;
 if p_action is null or p_action not in ('inspect','plan','reserve','complete','fail','recovery','cancel') or
 subject is null or subject=actor or (p_target->>'agentManaged') is distinct from 'true' or
 coalesce(p_target->>'organizationRef','')='admin' or
 length(coalesce(p_target->>'idempotencyKey','')) not between 16 and 128 then raise exception 'exact managed identity required' using errcode='22023';end if;
 -- Persist only the receipt metadata contract, even for direct RPC callers.
 p_receipt:=jsonb_strip_nulls(jsonb_build_object('state',p_receipt->>'state','planHash',p_receipt->>'planHash',
 'custodyRef',p_receipt->>'custodyRef','expiresAt',p_receipt->>'expiresAt','revision',p_receipt->>'revision',
 'previousRevision',p_receipt->>'previousRevision','previousPlanHash',p_receipt->>'previousPlanHash','previousExpiresAt',p_receipt->>'previousExpiresAt'));
 normalized:=jsonb_build_object('userId',subject,'expectedEmail',p_target->>'expectedEmail','organizationRef',p_target->>'organizationRef',
 'runtimeUID',(p_target->>'runtimeUID')::uuid,'providerSandboxId',p_target->>'providerSandboxId','agentManaged',true);
 perform pg_advisory_xact_lock(hashtextextended(subject::text,0));
 select * into prior from core.agent_session_bootstraps where user_id=subject for update;
 if not found or prior.state<>'sealed' or prior.actor_id<>actor or
 (prior.target-'loginMethod')<>normalized or prior.custody_ref is distinct from ('credential://agent-session/'||(p_target->>'runtimeUID')) then
 raise exception 'existing sealed owner receipt required' using errcode='42501';end if;
 select * into account from auth.users where id=subject and deleted_at is null;
 if not found or account.email is distinct from p_target->>'expectedEmail' or account.email_confirmed_at is null or
 exists(select 1 from core.organization_members where user_id=subject and tenant_ref='admin' and status='active') or
 not exists(select 1 from core.organization_members where user_id=subject and tenant_ref=p_target->>'organizationRef' and status='active') then
 raise exception 'managed identity organization mismatch' using errcode='42501';end if;
 if exists(select 1 from core.agent_session_bootstraps where idempotency_key=p_target->>'idempotencyKey' and user_id<>subject) then raise exception 'renewal key already assigned' using errcode='23505';end if;
 select * into renewal from core.agent_session_renewals where user_id=subject and idempotency_key=p_target->>'idempotencyKey' for update;
 if renewal.user_id is not null and renewal.idempotency_key=p_target->>'idempotencyKey' then
  if renewal.target<>normalized or renewal.actor_id<>actor then raise exception 'renewal target changed' using errcode='23505';end if;
 elsif p_action='inspect' then
  update core.agent_session_renewals set state='cancelled',updated_at=now() where user_id=subject and state='planned' and (receipt->>'expiresAt')::timestamptz<=now();
  if exists(select 1 from core.agent_session_renewals where user_id=subject and state in ('planned','reserved','recovery')) then raise exception 'prior renewal pending or requires recovery' using errcode='23505';end if;
  return jsonb_build_object('state','current','planHash',prior.plan_hash,'custodyRef',prior.custody_ref,'expiresAt',prior.expires_at);
 elsif p_action<>'plan' then raise exception 'renewal plan required' using errcode='23505';
 end if;
 if p_action='inspect' then return renewal.receipt||jsonb_build_object('state',renewal.state);end if;
 if p_action='plan' then
  if renewal.user_id is not null and renewal.idempotency_key=p_target->>'idempotencyKey' then
   return renewal.receipt||jsonb_build_object('state',renewal.state);
  end if;
  update core.agent_session_renewals set state='cancelled',updated_at=now() where user_id=subject and state='planned' and (receipt->>'expiresAt')::timestamptz<=now();
  if exists(select 1 from core.agent_session_renewals where user_id=subject and state in ('planned','reserved','recovery')) then raise exception 'renewal already pending' using errcode='23505';end if;
  maximum:=(p_receipt->>'expiresAt')::timestamptz;prior_expiry:=(p_receipt->>'previousExpiresAt')::timestamptz;
  if p_receipt->>'state' is distinct from 'planned' or coalesce(p_receipt->>'planHash','') !~ '^[0-9a-f]{64}$' or
   p_receipt->>'previousPlanHash' is distinct from prior.plan_hash or prior_expiry is distinct from prior.expires_at or
   p_receipt->>'custodyRef' is distinct from prior.custody_ref or length(coalesce(p_receipt->>'previousRevision','')) not between 1 and 128 or
   p_receipt->>'revision' is distinct from p_receipt->>'previousRevision' or maximum is null or maximum<=now() or maximum>now()+interval '1 hour' then
    raise exception 'invalid exact renewal plan' using errcode='42501';end if;
  insert into core.agent_session_renewals(user_id,target,actor_id,idempotency_key,receipt,state)
   values(subject,normalized,actor,p_target->>'idempotencyKey',p_receipt,'planned')
   returning * into renewal;
 elsif p_action='reserve' then
  if p_target->>'planHash' is distinct from renewal.receipt->>'planHash' or renewal.state<>'planned' or
   (renewal.receipt->>'expiresAt')::timestamptz<=now() or renewal.receipt->>'previousPlanHash' is distinct from prior.plan_hash or
   (renewal.receipt->>'previousExpiresAt')::timestamptz is distinct from prior.expires_at then raise exception 'renewal plan changed or consumed' using errcode='23505';end if;
  update core.agent_session_renewals set state='reserved',updated_at=now() where user_id=subject and idempotency_key=p_target->>'idempotencyKey' returning * into renewal;
 elsif p_action='complete' then
  if renewal.state='sealed' then return renewal.receipt;end if;
  maximum:=(p_receipt->>'expiresAt')::timestamptz;
  if renewal.state not in ('reserved','recovery') or p_receipt->>'state' is distinct from 'sealed' or p_receipt->>'planHash' is distinct from renewal.receipt->>'planHash' or
   p_receipt->>'custodyRef' is distinct from prior.custody_ref or p_receipt->>'previousRevision' is distinct from renewal.receipt->>'previousRevision' or
   p_receipt->>'previousPlanHash' is distinct from prior.plan_hash or (p_receipt->>'previousExpiresAt')::timestamptz is distinct from prior.expires_at or
   length(coalesce(p_receipt->>'revision','')) not between 1 and 128 or maximum is null or maximum<=now() or maximum>(renewal.receipt->>'expiresAt')::timestamptz then
   raise exception 'invalid reseal acknowledgement' using errcode='42501';end if;
  update core.agent_session_bootstraps set plan_hash=p_receipt->>'planHash',idempotency_key=p_target->>'idempotencyKey',expires_at=maximum,updated_at=now() where user_id=subject;
  update core.agent_session_renewals set state='sealed',receipt=p_receipt,updated_at=now() where user_id=subject and idempotency_key=p_target->>'idempotencyKey' returning * into renewal;
 elsif p_action in ('fail','recovery','cancel') then
  if renewal.state not in ('planned','reserved','failed','recovery') or p_receipt->>'planHash' is distinct from renewal.receipt->>'planHash' then raise exception 'invalid renewal compensation' using errcode='23505';end if;
  update core.agent_session_renewals set state=case p_action when 'fail' then 'failed' when 'cancel' then 'cancelled' else 'recovery' end,updated_at=now() where user_id=subject and idempotency_key=p_target->>'idempotencyKey' returning * into renewal;
 end if;
 insert into core.agent_session_bootstrap_events(user_id,actor_id,target,action) values(subject,actor,normalized,'renew_'||p_action);
 return renewal.receipt||jsonb_build_object('state',renewal.state);
end $$;
alter function api.platform_agent_session_renew(text,jsonb,jsonb) owner to supabase_admin;
revoke all on function api.platform_agent_session_renew(text,jsonb,jsonb) from public,anon,service_role;
grant execute on function api.platform_agent_session_renew(text,jsonb,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
