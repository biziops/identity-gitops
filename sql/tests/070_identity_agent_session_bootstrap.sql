set test.actor='11111111-1111-1111-1111-111111111111';set test.admin='true';
insert into auth.users(id,email,email_confirmed_at) values
 ('22222222-2222-2222-2222-222222222222','aurora@example.com',now()),
 ('44444444-4444-4444-4444-444444444444','existing@example.com',now()),
 ('55555555-5555-5555-5555-555555555555','unconfirmed@example.com',null);
update auth.users set encrypted_password='already-initialized' where email='existing@example.com';
insert into core.organization_members select id,'re8ch','active' from auth.users;
set role authenticated;
do $$
declare target jsonb:='{"userId":"22222222-2222-2222-2222-222222222222","expectedEmail":"aurora@example.com","organizationRef":"re8ch","runtimeUID":"33333333-3333-3333-3333-333333333333","providerSandboxId":"existing-sandbox","agentManaged":true,"idempotencyKey":"bootstrap-once-0001"}';
 plan jsonb; reserved jsonb; receipt jsonb;
begin
 perform set_config('test.admin','false',false);
 begin perform api.platform_agent_session_bootstrap('plan',target);raise exception 'unauthorized admin accepted';exception when insufficient_privilege then null;end;
 perform set_config('test.admin','true',false);
 begin perform api.platform_agent_session_bootstrap('plan',target||'{"expectedEmail":"other@example.com"}'::jsonb);raise exception 'wrong email accepted';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_bootstrap('plan',target||'{"userId":"44444444-4444-4444-4444-444444444444","expectedEmail":"existing@example.com"}'::jsonb);raise exception 'existing password accepted';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_bootstrap('plan',target||'{"userId":"55555555-5555-5555-5555-555555555555","expectedEmail":"unconfirmed@example.com"}'::jsonb);raise exception 'unconfirmed accepted';exception when insufficient_privilege then null;end;
 plan:=api.platform_agent_session_bootstrap('plan',target||'{"providerSandboxId":"wrong-preview-target"}'::jsonb);
 perform api.platform_agent_session_bootstrap('cancel',target||'{"providerSandboxId":"wrong-preview-target"}'::jsonb,plan);
 if not api.platform_agent_password_write_allowed((target->>'userId')::uuid) then raise exception 'cancelled untouched preview still locks identity';end if;
 plan:=api.platform_agent_session_bootstrap('plan',target);
 if plan->>'state'<>'planned' then raise exception 'plan missing';end if;
 if api.platform_agent_password_write_allowed((target->>'userId')::uuid) then raise exception 'generic reset allowed after enrollment';end if;
 if api.platform_agent_session_bootstrap('plan',target)<>plan then raise exception 'plan replay changed';end if;
 begin perform api.platform_agent_session_bootstrap('reserve',target||'{"planHash":"wrong"}'::jsonb);raise exception 'wrong hash accepted';exception when unique_violation then null;end;
 begin perform api.platform_agent_session_bootstrap('reserve',target||jsonb_build_object('planHash',plan->>'planHash','runtimeUID','66666666-6666-6666-6666-666666666666'));raise exception 'replacement runtime accepted';exception when unique_violation then null;end;
 target:=target||jsonb_build_object('planHash',plan->>'planHash');
 reserved:=api.platform_agent_session_bootstrap('reserve',target);
 begin perform api.platform_agent_session_bootstrap('cancel',target,plan);raise exception 'reserved target cancelled';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_bootstrap('reserve',target);raise exception 'concurrent reservation accepted';exception when unique_violation then null;end;
 begin perform api.platform_agent_session_bootstrap('complete',target,'{}');raise exception 'empty receipt accepted';exception when insufficient_privilege then null;end;
 receipt:=reserved||'{"state":"sealed"}'::jsonb;
 perform api.platform_agent_session_bootstrap('complete',target,receipt);
 if api.platform_agent_session_bootstrap('reserve',target)->>'state'<>'sealed' then raise exception 'completed replay not metadata-only';end if;
 perform api.platform_agent_session_bootstrap('revoke',target);
 begin perform api.platform_agent_session_bootstrap('reserve',target);raise exception 'revoked bootstrap reused';exception when unique_violation then null;end;
end $$;
