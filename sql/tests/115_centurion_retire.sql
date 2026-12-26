\ir 114_identity_agent_enrollment.sql
create role supabase_auth_admin;
grant usage,create on schema auth to supabase_auth_admin;
grant select on auth.users to supabase_auth_admin;

set role supabase_auth_admin;
create table auth.sessions(id uuid primary key default gen_random_uuid(),user_id uuid,not_after timestamptz);
create table auth.refresh_tokens(session_id uuid,revoked boolean not null default false);
\ir ../115_centurion_auth_owner.sql
reset role;
set role supabase_admin;
alter table core.managed_admin_agent_targets add primary key(user_id), add column email text;
create table core.managed_admin_agent_authorizations(user_id uuid,state text,version bigint);
create table core.tenant_agent_grants(subject_id uuid,revoked_at timestamptz);
create table core.agent_session_bootstraps(user_id uuid,actor_id uuid,target jsonb,state text,updated_at timestamptz);
create table core.agent_session_bootstrap_events(user_id uuid,actor_id uuid,target jsonb,action text);
create table core.platform_session_entitlements(user_id uuid,allowed boolean,decided_at timestamptz);

insert into core.managed_admin_agent_targets values
  ('a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd'::uuid,'aurora@re8ch.com'),
  ('789281c2-4061-4e77-b9fd-39d7cec19a86'::uuid,'eclipse@re8ch.com'),
  ('01c1f48a-4dbb-41c3-b40f-91eaf95601d3'::uuid,'magnetar@re8ch.com'),
  ('684ba73e-9b76-4304-a596-b1b79369503c'::uuid,'nebula@re8ch.com'),
  ('c0205824-f743-4fb2-829e-fc5787c37332'::uuid,'pulsar@re8ch.com'),
  ('45904ee8-df18-48f2-b5aa-0366a8631a47'::uuid,'quasar@re8ch.com'),
  ('c5eb8c4e-b5df-4fdb-85d8-ef0efabe1f82'::uuid,'redshift@re8ch.com'),
  ('8336188a-26d4-4f98-98e8-04a4afda6bd3'::uuid,'solaris@re8ch.com'),
  ('89231e9b-a323-4034-80a3-c04e068269f7'::uuid,'supernova@re8ch.com'),
  ('719d72b1-ce78-467a-9cdf-76c852ebf379'::uuid,'zenith@re8ch.com');
insert into auth.users(id,email) select user_id,email from core.managed_admin_agent_targets;
insert into core.organization_members(user_id,tenant_ref,role)
 select user_id,'admin','admin' from core.managed_admin_agent_targets
 union all select user_id,'re8ch','member' from core.managed_admin_agent_targets;
insert into core.organization_members(user_id,tenant_ref,role)
 select user_id,'admin','owner' from core.organization_members where role='owner';
insert into core.managed_admin_agent_authorizations select user_id,'sealed',1 from core.managed_admin_agent_targets;
insert into core.agent_session_bootstraps select user_id,gen_random_uuid(),'{}','sealed',now() from core.managed_admin_agent_targets;
insert into core.tenant_agent_grants select user_id,null from core.managed_admin_agent_targets;
insert into core.platform_session_entitlements select user_id,true,now() from core.managed_admin_agent_targets;
reset role;
insert into auth.sessions(user_id) select user_id from core.organization_members where tenant_ref='admin';
insert into auth.refresh_tokens(session_id) select id from auth.sessions;
set role supabase_admin;
\ir ../115_centurion_retire.sql
reset role;

do $$
declare u uuid; o uuid; r uuid:=gen_random_uuid(); k uuid; expiry timestamptz:=now()+interval '1 day';
begin
 if (select count(*) from auth.sessions where not_after is not null)<>10
 or (select count(*) from auth.refresh_tokens where revoked)<>10
 or (select count(*) from auth.sessions where not_after is null)<>1
 or (select count(*) from core.managed_admin_agent_authorizations where state='revoked' and version=2)<>10
 or (select count(*) from core.agent_session_bootstrap_events where action='retired-115')<>10
 or (select count(*) from core.tenant_agent_grants where revoked_at is not null)<>10
 or exists(select from core.platform_session_entitlements where allowed)
 or (select count(*) from core.organization_members where tenant_ref='admin' and status='suspended')<>10
 or (select count(*) from core.organization_members where tenant_ref='admin' and status='active' and role='owner')<>1
 or has_function_privilege('supabase_admin','auth.retire_centurion_sessions_115()','execute')
 then raise exception 'unexpected retirement scope'; end if;
 select user_id into u from core.centurion_retirement_115 where email='aurora@re8ch.com';
 begin
  update core.managed_admin_agent_authorizations set state='sealed' where user_id=u;
  raise exception 'revived managed session';
 exception when insufficient_privilege then null; end;
 begin
  update core.organization_members set status='active',role='admin' where user_id=u and tenant_ref='admin';
  raise exception 'revived admin';
 exception when insufficient_privilege then null; end;
 begin
  update core.platform_session_entitlements set allowed=true where user_id=u;
  raise exception 'revived platform entitlement';
 exception when insufficient_privilege then null; end;
 select user_id into o from core.organization_members where tenant_ref='re8ch' and role='owner';
 insert into core.user_active_organizations values(u,'re8ch');
 perform set_config('fixture.session','active',true);
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',u)::text,true);
 k:=(api.agent_key_enrollment('request','re8ch',null,u,r,repeat('B',42)||'E',expiry)->>'keyId')::uuid;
 if api.agent_key_challenge(k) is not null then raise exception 'missing approval'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',o)::text,true);
 perform api.agent_key_enrollment('approve','re8ch',k,u,r,repeat('B',42)||'E',expiry);
 if api.agent_key_challenge(k) is null then raise exception 'native login unavailable'; end if;
end $$;
