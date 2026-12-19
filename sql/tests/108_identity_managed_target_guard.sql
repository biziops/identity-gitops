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
create table core.organization_members(user_id uuid,tenant_ref text,role text,status text default 'active',updated_at timestamptz default now());
create table core.platform_session_entitlements(user_id uuid,session_id uuid,allowed boolean,decided_at timestamptz default now());
create function api.current_user_id() returns uuid language sql as $$select (current_setting('request.jwt.claims')::jsonb->>'sub')::uuid$$;
create function core.has_platform_session(uuid) returns boolean language sql as $$select true$$;
create table core.managed_admin_agent_targets(user_id uuid primary key,email text,runtime_uid uuid,provider_sandbox_id text);
create table core.managed_admin_agent_authorizations(user_id uuid,state text,request_key text);
create function api.managed_admin_agent_request(text,jsonb) returns jsonb language sql as $$select '{}'::jsonb$$;
revoke all on function api.managed_admin_agent_request(text,jsonb) from public;
grant execute on function api.managed_admin_agent_request(text,jsonb) to authenticated;
reset role;
\ir ../108_identity_managed_target_guard.sql
do $$
declare h uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid(); u uuid:=gen_random_uuid();
 r uuid:=gen_random_uuid(); p jsonb; result jsonb;
begin
 insert into auth.users(id,email) values(h,'owner@example.invalid');
 insert into core.organization_members(user_id,tenant_ref,role) values(h,'admin','owner');
 insert into core.platform_session_entitlements(user_id,session_id,allowed) values(h,sid,true);
 insert into core.managed_admin_agent_targets values(u,'subject@example.invalid',r,'old');
 perform set_config('request.jwt.claims',jsonb_build_object('sub',h,'session_id',sid,'role','authenticated')::text,true);
 p:=jsonb_build_object('userId',u,'expectedEmail','subject@example.invalid','runtimeUID',r,
 'providerSandboxId','old','organizationRef','re8ch','agentManaged',true,'idempotencyKey','testing-preflight-001');
 result:=api.managed_admin_agent_request('handoff-preflight',p);
 if result is distinct from '{"state":"blocked","independentVerificationRequired":true,"authorizationOutstanding":false}'::jsonb
  or exists(select from core.managed_admin_agent_authorizations)
  or has_function_privilege('service_role','api.managed_admin_agent_request(text,jsonb)','execute')
 then raise exception 'unsafe preflight'; end if;
 insert into core.managed_admin_agent_authorizations values(u,'revoking','prior');
 if api.managed_admin_agent_request('handoff-preflight',p)->>'authorizationOutstanding' is distinct from 'true'
 then raise exception 'unfinished revocation'; end if;
 begin
  perform api.managed_admin_agent_request('handoff-preflight',p||'{"providerSandboxId":"new"}');
  raise exception 'accepted candidate';
 exception when invalid_parameter_value then null; end;
 update core.platform_session_entitlements set allowed=false;
 begin
  perform api.managed_admin_agent_request('handoff-preflight',p);
  raise exception 'accepted revoked owner';
 exception when insufficient_privilege then null; end;
end $$;
