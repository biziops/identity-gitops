-- Isolated empty PostgreSQL cluster only.
create role authenticated;
create role anon;
create role service_role;
create role supabase_admin;
create schema api authorization supabase_admin;
create schema core authorization supabase_admin;
grant usage on schema api to authenticated;
set role supabase_admin;
create table core.agent_identities(agent_ref text, tenant_ref text, public_enabled boolean, display_name text, role_title text, avatar_url text);
create table core.agent_presence(agent_ref text, reported_state text, activity_category text, status_started_at timestamptz, heartbeat_at timestamptz, public_status_url text, public_work_url text);
create function api.current_user_id() returns uuid language sql as $$select null::uuid$$;
create function core.can_access_tenant_resources(uuid,text) returns boolean language sql as $$select $2=current_setting('fixture.tenant')$$;
insert into core.agent_identities values ('one','a',true),('hidden','a',false),('other','b',true);
insert into core.agent_presence select agent_ref,'working','review',now(),now() from core.agent_identities;
reset role;
\ir ../102_identity_tenant_directory.sql
set role authenticated;
set fixture.tenant='a';
do $$
begin
  assert (select array_agg(agent_ref) from api.my_tenant_agent_directory('a')) = array['one'];
  assert not exists(select from api.my_tenant_agent_directory('b'));
  assert not exists(select from api.my_tenant_agent_directory(null));
  assert not has_function_privilege('anon','api.my_tenant_agent_directory(text)','execute');
  assert not has_function_privilege('service_role','api.my_tenant_agent_directory(text)','execute');
end $$;
set fixture.tenant='b';
do $$begin
  assert not exists(select from api.my_tenant_agent_directory('a'));
end $$;
