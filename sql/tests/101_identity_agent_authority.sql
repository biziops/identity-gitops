-- Isolated empty PostgreSQL database only.
create role authenticated;
create role anon;
create role service_role;
create role supabase_admin bypassrls;
create schema auth authorization supabase_admin;
create schema api authorization supabase_admin;
create schema core authorization supabase_admin;
grant usage on schema api to authenticated, anon, service_role;
set role supabase_admin;
create table auth.users(id uuid primary key,email text,deleted_at timestamptz,email_confirmed_at timestamptz default now());
create table core.agent_session_bootstraps(user_id uuid,actor_id uuid,target jsonb,state text,custody_ref text,created_at timestamptz,expires_at timestamptz);
create table core.organization_members(user_id uuid,tenant_ref text,role text,status text default 'active',updated_at timestamptz default now());
create table core.platform_session_entitlements(user_id uuid,session_id uuid,allowed boolean,decided_at timestamptz default now());
create table core.managed_admin_agent_targets(user_id uuid);
create function api.current_user_id() returns uuid language sql as $$select (current_setting('request.jwt.claims')::jsonb->>'sub')::uuid$$;
create function core.has_platform_session(uuid) returns boolean language sql as $$select true$$;
reset role;
\ir ../101_identity_agent_authority.sql
do $$
declare
 h uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); r uuid:=gen_random_uuid();
 expiry timestamptz:=now()+interval '2 days'; p jsonb; a uuid;
begin
 assert not has_function_privilege('authenticated','api.tenant_agent_session_permit(uuid,uuid,uuid,text,text)','execute');
 assert not has_function_privilege('service_role','api.tenant_agent_authorize(uuid,uuid,text,text,timestamptz)','execute');
 assert not has_table_privilege('authenticated','core.tenant_agent_grants','insert');
 perform set_config('request.jwt.claims',jsonb_build_object('sub',h,'session_id',sid,'role','authenticated')::text,true);
 insert into auth.users(id,email) values(h,'owner@example.com'),(u,'agent@example.com');
 insert into core.organization_members(user_id,tenant_ref,role) values(h,'admin','owner'),(u,'demo','viewer');
 insert into core.platform_session_entitlements(user_id,session_id,allowed) values(h,sid,true);
 insert into core.agent_session_bootstraps values(u,h,jsonb_build_object('userId',u,'expectedEmail','agent@example.com',
  'runtimeUID',r,'providerSandboxId','box','organizationRef','demo','agentManaged',true),
  'sealed','credential://agent-session/'||r,now(),now()+interval '1 hour');
 begin perform api.tenant_agent_authorize(u,r,'other','demo',expiry);raise exception 'wrong box';exception when insufficient_privilege then null;end;
 begin perform api.tenant_agent_authorize(u,r,'box','demo',expiry+interval '8 days');raise exception 'unbounded';exception when insufficient_privilege then null;end;
 set local role authenticated;
 p:=api.tenant_agent_authorize(u,r,'box','demo',expiry);
 assert p=api.tenant_agent_authorize(u,r,'box','demo',expiry);
 a:=(p->>'authorizationId')::uuid;
 reset role;
 assert a is not null;
 assert api.tenant_agent_session_permit(a,u,r,'other','demo') is null;
 assert api.tenant_agent_session_permit(a,u,r,'box','admin') is null;
 update core.agent_session_bootstraps set expires_at=now()-interval '1 minute';
 assert api.tenant_agent_session_permit(a,u,r,'box','demo') is null;
 update core.agent_session_bootstraps set expires_at=now()+interval '3 days';
 p:=api.tenant_agent_session_permit(a,u,r,'box','demo');
 assert (p->>'expiresAt')::timestamptz=expiry and (p->>'authorizationId')::uuid=a;
 insert into core.organization_members(user_id,tenant_ref,role) values(u,'admin','owner');
 assert api.tenant_agent_session_permit(a,u,r,'box','demo') is null;
 delete from core.organization_members where user_id=u and tenant_ref='admin';
 update core.platform_session_entitlements set allowed=false;
 assert api.tenant_agent_session_permit(a,u,r,'box','demo') is null;
 update core.platform_session_entitlements set allowed=true;
 assert api.tenant_agent_revoke(a);
 assert api.tenant_agent_session_permit(a,u,r,'box','demo') is null;
end $$;
