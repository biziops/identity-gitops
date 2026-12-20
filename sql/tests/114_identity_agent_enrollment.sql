\ir 113_identity_agent_key.sql
set role supabase_admin;
create table core.user_active_organizations(user_id uuid primary key,tenant_ref text);
create table core.organizations(tenant_ref text primary key,kind text,status text);
create function api.current_user_id() returns uuid language sql as $$
 select (current_setting('request.jwt.claims',true)::jsonb->>'sub')::uuid
$$;
create function auth.platform_session_active() returns boolean language sql as $$
 select current_setting('fixture.session',true)='active'
$$;
reset role;
\ir ../114_identity_agent_enrollment.sql

do $$
declare
 subject uuid:=gen_random_uuid(); owner_id uuid:=gen_random_uuid(); runtime uuid:=gen_random_uuid();
 k uuid; expires timestamptz:=now()+interval '1 day'; pk text:=repeat('A',42)||'E';
 c text; h text:=repeat('d',64);
begin
 if has_function_privilege('anon','api.agent_key_enrollment(text,text,uuid,uuid,uuid,text,timestamptz)','execute')
 or has_table_privilege('authenticated','core.agent_key_requests','select') then raise exception 'excess privilege'; end if;
 insert into core.organizations values('re8ch','enterprise','active');
 insert into auth.users(id) values(subject),(owner_id);
 insert into core.organization_members(user_id,tenant_ref,role) values(subject,'re8ch','member'),(owner_id,'re8ch','owner');
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',subject)::text,true);
 insert into core.user_active_organizations values (subject,'re8ch');
 begin
  perform api.agent_key_enrollment('request','re8ch',null,subject,runtime,pk,expires);
  raise exception 'missing platform session';
 exception when insufficient_privilege then null; end;
 insert into core.user_active_organizations values (owner_id,'re8ch');
 update core.user_active_organizations set tenant_ref='personal-'||subject where user_id=subject;
 perform set_config('fixture.session','active',true);
 begin
  perform api.agent_key_enrollment('request','personal-'||subject,null,subject,runtime,pk,expires);
  raise exception 'accepted personal org';
 exception when insufficient_privilege then null; end;
 begin
  perform api.agent_key_enrollment('request','re8ch',null,subject,runtime,pk,expires);
  raise exception 'spoofed active tenant';
 exception when insufficient_privilege then null; end;
 update core.user_active_organizations set tenant_ref='re8ch' where user_id=subject;
 k:=(api.agent_key_enrollment('request','re8ch',null,subject,runtime,pk,expires)->>'keyId')::uuid;
 if api.agent_key_challenge(k) is not null then raise exception 'unapproved challenge'; end if;
 begin
  perform api.agent_key_enrollment('approve','re8ch',k,subject,runtime,pk,expires);
  raise exception 'self approval';
 exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',owner_id)::text,true);
 begin
  perform api.agent_key_enrollment('approve','re8ch',k,subject,gen_random_uuid(),pk,expires);
  raise exception 'wrong runtime';
 exception when insufficient_privilege then null; end;
 perform api.agent_key_enrollment('approve','re8ch',k,subject,runtime,pk,expires);
 begin
  perform api.agent_key_enrollment('approve','re8ch',k,subject,runtime,pk,expires);
  raise exception 'replay';
 exception when insufficient_privilege then null; end;
 c:=api.agent_key_challenge(k)->>'challenge';
 if c is null or api.agent_key_exchange(k,c,pk,h) is null or api.agent_key_identity(h)->>'userId' is distinct from subject::text
 then raise exception 'login'; end if;
 update core.organization_members set status='suspended' where user_id=owner_id;
 if api.agent_key_identity(h) is not null then raise exception 'stale owner'; end if;
 update core.organization_members set status='active' where user_id=owner_id;
 perform api.agent_key_enrollment('revoke','re8ch',k,subject,null,null,null);
 if api.agent_key_identity(h) is not null or api.agent_key_challenge(k) is not null then raise exception 'revocation'; end if;
end $$;
