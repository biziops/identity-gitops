set test.actor='11111111-1111-1111-1111-111111111111';set test.admin='true';
reset role;
insert into auth.users(id,email,email_confirmed_at,encrypted_password,last_sign_in_at) values
 ('77777777-7777-7777-7777-777777777777','link@example.com',now(),'preserve-existing-password',null),
 ('88888888-8888-8888-8888-888888888888','logged@example.com',now(),'existing',now()),
 ('99999999-9999-9999-9999-999999999999','session@example.com',now(),'existing',null),
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','refresh@example.com',now(),'existing',null);
insert into core.organization_members select id,'re8ch','active' from auth.users where email in ('link@example.com','logged@example.com','session@example.com','refresh@example.com');
insert into auth.sessions(id,user_id) values('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','99999999-9999-9999-9999-999999999999');
insert into auth.refresh_tokens(user_id) values('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
set role authenticated;
do $$
declare target jsonb:='{"userId":"77777777-7777-7777-7777-777777777777","expectedEmail":"link@example.com","organizationRef":"re8ch","runtimeUID":"cccccccc-cccc-cccc-cccc-cccccccccccc","providerSandboxId":"existing-link-sandbox","agentManaged":true,"idempotencyKey":"one-time-link-0001","loginMethod":"one-time-link"}';plan jsonb;
begin
 begin perform api.platform_agent_session_bootstrap('plan',target||'{"loginMethod":"password"}'::jsonb);raise exception 'password initialization overwrote existing credential';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_bootstrap('plan',target||'{"userId":"88888888-8888-8888-8888-888888888888","expectedEmail":"logged@example.com"}'::jsonb);raise exception 'previously signed-in account accepted';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_bootstrap('plan',target||'{"userId":"99999999-9999-9999-9999-999999999999","expectedEmail":"session@example.com"}'::jsonb);raise exception 'existing session accepted';exception when insufficient_privilege then null;end;
 begin perform api.platform_agent_session_bootstrap('plan',target||'{"userId":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","expectedEmail":"refresh@example.com"}'::jsonb);raise exception 'existing refresh accepted';exception when insufficient_privilege then null;end;
 plan:=api.platform_agent_session_bootstrap('plan',target);
 begin perform api.platform_agent_session_bootstrap('reserve',target||jsonb_build_object('loginMethod','password','planHash',plan->>'planHash'));raise exception 'login method changed after plan';exception when unique_violation then null;end;
 if api.platform_agent_session_bootstrap('reserve',target||jsonb_build_object('planHash',plan->>'planHash'))->>'state'<>'reserved' then raise exception 'first one-time session rejected';end if;
end $$;
reset role;
do $$ begin if (select encrypted_password from auth.users where email='link@example.com')<>'preserve-existing-password' then raise exception 'existing password changed';end if;end $$;
