set test.actor='11111111-1111-1111-1111-111111111111';set test.admin='true';
reset role;
insert into auth.users(id,email,email_confirmed_at,encrypted_password,last_sign_in_at)
 values('dddddddd-dddd-dddd-dddd-dddddddddddd','renew@example.com','2026-01-01','preserve-password','2026-01-02');
insert into core.organization_members values('dddddddd-dddd-dddd-dddd-dddddddddddd','re8ch','active');
insert into auth.sessions(id,user_id) values('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee','dddddddd-dddd-dddd-dddd-dddddddddddd');
insert into auth.refresh_tokens(user_id) values('dddddddd-dddd-dddd-dddd-dddddddddddd');
insert into core.agent_session_bootstraps(user_id,target,actor_id,idempotency_key,plan_hash,state,expires_at,custody_ref)
 values('dddddddd-dddd-dddd-dddd-dddddddddddd','{"userId":"dddddddd-dddd-dddd-dddd-dddddddddddd","expectedEmail":"renew@example.com","organizationRef":"re8ch","runtimeUID":"ffffffff-ffff-ffff-ffff-ffffffffffff","providerSandboxId":"existing-renew-sandbox","agentManaged":true,"loginMethod":"one-time-link"}',
 '11111111-1111-1111-1111-111111111111','first-login-original',repeat('a',64),'sealed',now()-interval '1 minute','credential://agent-session/ffffffff-ffff-ffff-ffff-ffffffffffff');
set role authenticated;
do $$
declare target jsonb:='{"userId":"dddddddd-dddd-dddd-dddd-dddddddddddd","expectedEmail":"renew@example.com","organizationRef":"re8ch","runtimeUID":"ffffffff-ffff-ffff-ffff-ffffffffffff","providerSandboxId":"existing-renew-sandbox","agentManaged":true,"idempotencyKey":"renew-session-0001","action":"renew"}';current_receipt jsonb;plan jsonb;result jsonb;
begin
 begin perform api.platform_agent_session_renew('inspect',target||'{"idempotencyKey":"one-time-link-0001"}');raise exception 'cross-identity key collision accepted';exception when unique_violation then null;end;
 current_receipt:=api.platform_agent_session_renew('inspect',target);
 if current_receipt->>'state'<>'current' then raise exception 'expired sealed receipt not renewable';end if;
 begin perform api.platform_agent_session_renew('inspect',target||'{"providerSandboxId":"different"}');raise exception 'provider rebound';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_renew('inspect',target||'{"expectedEmail":"other@example.com"}');raise exception 'email rebound';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_renew('inspect',target||'{"runtimeUID":"cccccccc-cccc-cccc-cccc-cccccccccccc"}');raise exception 'runtime rebound';exception when insufficient_privilege then null;end;
 perform set_config('test.actor','99999999-9999-9999-9999-999999999999',true);
 begin perform api.platform_agent_session_renew('inspect',target);raise exception 'different owner renewed';exception when insufficient_privilege then null;end;
 perform set_config('test.actor','11111111-1111-1111-1111-111111111111',true);
 perform set_config('test.admin','false',true);
 begin perform api.platform_agent_session_renew('inspect',target);raise exception 'non-admin renewed';exception when insufficient_privilege then null;end;
 perform set_config('test.admin','true',true);
 plan:=jsonb_build_object('state','planned','planHash',repeat('b',64),'custodyRef',current_receipt->>'custodyRef','expiresAt',now()+interval '45 minutes','revision','17','previousRevision','17','previousPlanHash',current_receipt->>'planHash','previousExpiresAt',current_receipt->>'expiresAt');
 begin perform api.platform_agent_session_renew('plan',target,plan||'{"previousPlanHash":"wrong"}');raise exception 'prior hash changed';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_renew('plan',target,plan||jsonb_build_object('expiresAt',now()+interval '2 hours'));raise exception 'expiry unbounded';exception when insufficient_privilege then null;end;
 result:=api.platform_agent_session_renew('plan',target,plan||'{"access_token":"must-not-store","session":{"refresh_token":"must-not-store"}}');
 if result ? 'access_token' or result ? 'session' then raise exception 'secret-bearing receipt extension persisted';end if;
 if result->>'state'<>'planned' then raise exception 'plan failed';end if;
 begin perform api.platform_agent_session_renew('plan',target||'{"idempotencyKey":"parallel-renew-0002"}',plan);raise exception 'parallel plan replaced';exception when unique_violation then null;end;
 target:=target||jsonb_build_object('planHash',plan->>'planHash');
 if api.platform_agent_session_renew('reserve',target)->>'state'<>'reserved' then raise exception 'reserve failed';end if;
 begin perform api.platform_agent_session_renew('reserve',target);raise exception 'reserve minted twice';exception when unique_violation then null;end;
 begin perform api.platform_agent_session_renew('complete',target,plan||'{"state":"sealed","revision":"19","previousRevision":"changed"}');raise exception 'RV not bound';exception when insufficient_privilege then null;end;
 perform api.platform_agent_session_renew('recovery',target,plan);
 result:=api.platform_agent_session_renew('complete',target,plan||'{"state":"sealed","revision":"19"}');
 if result->>'state'<>'sealed' or api.platform_agent_session_renew('inspect',target)->>'revision'<>'19' then raise exception 'sealed replay changed';end if;
 if api.platform_agent_session_renew('complete',target,result)<>result then raise exception 'complete not idempotent';end if;
 target:=target||'{"idempotencyKey":"renew-session-0002"}';current_receipt:=api.platform_agent_session_renew('inspect',target);
 if current_receipt->>'planHash'<>repeat('b',64) then raise exception 'next renew lost current receipt';end if;
 plan:=plan||jsonb_build_object('planHash',repeat('c',64),'previousPlanHash',current_receipt->>'planHash','previousExpiresAt',current_receipt->>'expiresAt','revision','20','previousRevision','20');
 perform api.platform_agent_session_renew('plan',target,plan);
 target:=target||jsonb_build_object('planHash',plan->>'planHash');perform api.platform_agent_session_renew('reserve',target);
 perform api.platform_agent_session_renew('cancel',target,plan);
 -- A later completed generation must not make an older key mintable again.
 target:=target||'{"idempotencyKey":"renew-session-0003"}';
 current_receipt:=api.platform_agent_session_renew('inspect',target);
 plan:=plan||jsonb_build_object('planHash',repeat('d',64),'previousPlanHash',current_receipt->>'planHash','previousExpiresAt',current_receipt->>'expiresAt','revision','30','previousRevision','30');
 perform api.platform_agent_session_renew('plan',target,plan);
 target:=target||jsonb_build_object('planHash',plan->>'planHash');perform api.platform_agent_session_renew('reserve',target);
 perform api.platform_agent_session_renew('complete',target,plan||'{"state":"sealed","revision":"32"}');
 target:=target||'{"idempotencyKey":"renew-session-0001"}';
 result:=api.platform_agent_session_renew('inspect',target);
 if result->>'state'<>'sealed' or result->>'planHash'<>repeat('b',64) then raise exception 'historical key became new login';end if;
 if api.platform_agent_session_renew('complete',target,result)<>result then raise exception 'historical complete not metadata-only';end if;

 begin perform (select count(*) from core.agent_session_renewals);raise exception 'renewal ledger visible';exception when insufficient_privilege then null;end;
end $$;
reset role;
do $$ begin
 if (select encrypted_password from auth.users where email='renew@example.com')<>'preserve-password' or
 (select last_sign_in_at from auth.users where email='renew@example.com')<>'2026-01-02'::timestamptz or
 (select email_confirmed_at from auth.users where email='renew@example.com')<>'2026-01-01'::timestamptz then raise exception 'renew mutated auth lifecycle directly';end if;
 if (select plan_hash from core.agent_session_bootstraps where user_id='dddddddd-dddd-dddd-dddd-dddddddddddd')<>repeat('d',64) then raise exception 'historical replay rolled back current sealed receipt';end if;
end $$;
