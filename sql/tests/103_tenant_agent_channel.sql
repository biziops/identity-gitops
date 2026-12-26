-- Disposable cluster only. Reuse the full SQL101 fixture and real grant logic.
\ir 101_identity_agent_authority.sql
set role supabase_admin;
create table core.agent_identities(agent_ref text primary key,tenant_ref text,display_name text,role_title text,public_enabled boolean);
create table core.agent_channels(channel_ref text primary key,tenant_ref text,display_name text,source_kind text,source_ref text,enabled boolean default true);
create table core.agent_channel_tasks(task_ref text,tenant_ref text,channel_ref text,source_kind text,source_repo text,
 source_number bigint,source_url text check(source_url is null),labels jsonb,claimed_by text);
reset role;
\ir ../103_tenant_agent_channel.sql
do $$
declare
 h uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); r uuid:=gen_random_uuid();
 expiry timestamptz:=now()+interval '2 days'; p jsonb; a uuid; ref text:='town-test-host';
 url text:='https://github.com/8iops/agent-gitops/issues/999#issuecomment-27';
begin
 assert not has_function_privilege('service_role','api.provision_tenant_agent_channel(uuid)','execute');
 assert not has_function_privilege('anon','api.provision_tenant_agent_channel(uuid)','execute');
 perform set_config('request.jwt.claims',jsonb_build_object('sub',h,'session_id',sid,'role','authenticated')::text,true);
 insert into auth.users(id,email) values(h,'test@example.com'),(u,ref||'@re8ch.com');
 insert into core.organization_members(user_id,tenant_ref,role) values(h,'admin','owner'),(u,'re8ch','viewer');
 insert into core.platform_session_entitlements(user_id,session_id,allowed) values(h,sid,true);
 insert into core.agent_session_bootstraps values(u,h,jsonb_build_object('userId',u,'expectedEmail',ref||'@re8ch.com',
  'runtimeUID',r,'providerSandboxId','box','organizationRef','re8ch','agentManaged',true,'loginMethod','one-time-link'),
  'sealed','credential://agent-session/'||r,now(),now()+interval '1 hour');
 set local role authenticated;
 p:=api.tenant_agent_authorize(u,r,'box','re8ch',expiry);
 a:=(p->>'authorizationId')::uuid;
 reset role;
 assert (select count(*)=1 from core.agent_channels where channel_ref=ref and enabled);
 assert (select count(*)=1 from core.agent_identities where agent_ref=ref and not public_enabled);
 set local role authenticated;
 assert api.provision_tenant_agent_channel(a)->>'agentRef'=ref;
 assert api.provision_tenant_agent_channel(a)->>'channelRef'=ref;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'session_id',sid,'role','authenticated')::text,true);
 begin perform api.provision_tenant_agent_channel(a);raise exception 'wrong owner';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',h,'session_id',sid,'role','authenticated')::text,true);
 reset role;
 insert into core.agent_channel_tasks values('mention-'||encode(sha256(convert_to(ref||chr(10)||url,'UTF8')),'hex'),
 're8ch',ref,'manual','8iops/agent-gitops',null,url,'["executor:managed-cube"]',ref);
 begin update core.agent_channel_tasks set claimed_by='other';raise exception 'peer claim';exception when check_violation then null;end;
 begin update core.agent_channel_tasks set source_number=999;raise exception 'enterprise collision';exception when check_violation then null;end;
 update core.agent_channels set enabled=false;
 begin perform api.provision_tenant_agent_channel(a);raise exception 'adopted disabled channel';exception when unique_violation then null;end;
 update core.agent_channels set enabled=true;
 assert api.tenant_agent_revoke(a);
 begin perform api.provision_tenant_agent_channel(a);raise exception 'revoked';exception when insufficient_privilege then null;end;
end $$;
