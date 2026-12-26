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
create table core.managed_admin_agent_targets(user_id uuid);
reset role;
\ir ../113_identity_agent_key.sql
do $$
declare
 u uuid:=gen_random_uuid(); k uuid:=gen_random_uuid(); r uuid:=gen_random_uuid();
 c text; h text:=repeat('a',64); pk text:=repeat('b',43);
begin
 if has_function_privilege('authenticated','api.agent_key_exchange(uuid,text,text,text)','execute') then raise exception 'public exchange'; end if;
 insert into auth.users(id) values(u);
 insert into core.organization_members(user_id,tenant_ref,role) values(u,'re8ch','member');
 insert into core.agent_device_keys(key_id,subject_id,runtime_uid,public_key,member_generation,valid_until)
 values(k,u,r,pk,now(),now()+interval '1 hour');
 c:=api.agent_key_challenge(k)->>'challenge';
 if c is null or api.agent_key_lookup(k,c)->>'publicKey' is distinct from pk then raise exception 'challenge'; end if;
 if api.agent_key_exchange(k,c,pk,h) is null or api.agent_key_identity(h)->>'userId' is distinct from u::text then raise exception 'exchange'; end if;
 if api.agent_key_exchange(k,c,pk,h) is not null then raise exception 'replay'; end if;
 c:=api.agent_key_challenge(k)->>'challenge';
 update core.agent_device_keys set deadline=now()-interval '1 second';
 if api.agent_key_exchange(k,c,pk,h) is not null then raise exception 'expired proof'; end if;
 update core.agent_device_keys set revoked_at=now();
 if api.agent_key_identity(h) is not null or api.agent_key_challenge(k) is not null then raise exception 'revoked'; end if;
end $$;
