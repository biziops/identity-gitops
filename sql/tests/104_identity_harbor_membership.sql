-- Run only in a disposable empty cluster.
create role anon;
create role authenticated;
create role service_role;
create role supabase_admin;
create schema api authorization supabase_admin;
create schema core authorization supabase_admin;
create schema auth authorization supabase_admin;
grant usage on schema api to authenticated;
set role supabase_admin;
create table auth.users(id uuid primary key,deleted_at timestamptz,email_confirmed_at timestamptz,banned_until timestamptz,email text);
create table core.organizations(tenant_ref text primary key,status text);
create table core.organization_members(user_id uuid,tenant_ref text,role text,status text);
create function api.current_user_id() returns uuid language sql as $$
 select (current_setting('request.jwt.claims')::jsonb->>'sub')::uuid
$$;
create function core.can_access_tenant_resources(uuid,text) returns boolean language sql as $$
 select $2=current_setting('test.tenant')
$$;
create function auth.platform_session_active() returns boolean language sql as $$
 select current_setting('test.live_session',true)='yes'
$$;
create function core.require_admin_step_up() returns void language plpgsql as $$
begin
 if current_setting('test.aal')<>'aal2' then raise insufficient_privilege; end if;
end $$;
insert into core.organizations values('re8ch','active');
insert into auth.users select ('00000000-0000-4000-8000-00000000000'||i)::uuid,null,now(),null,null from generate_series(1,3) i;
insert into core.organization_members select id,'re8ch',case when right(id::text,1)='3' then 'member' else 'admin' end,'active' from auth.users;
reset role;
\ir ../104_identity_harbor_membership.sql
set role authenticated;
set test.tenant='re8ch';
set test.aal='aal2';
set request.jwt.claims='{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000001"}';
select api.harbor_membership('request','test-user')->>'id' as rid \gset
reset role;
\ir ../105_identity_harbor_self_review.sql
\ir ../106_identity_harbor_manager_session.sql
\ir ../107_identity_harbor_dispatch.sql
set test.live_session='yes';
set role authenticated;
select set_config('test.rid',:'rid',false);
do $$
declare k uuid:=current_setting('test.rid')::uuid;
begin
 assert api.harbor_membership('request','test-user')->>'id'=k::text;
 assert api.harbor_membership('inbox')->'pending'='[]'::jsonb;
 perform set_config('test.aal','aal1',true);
 perform set_config('test.live_session','no',true);
 begin perform api.harbor_membership('approve',null,k); raise exception 'inactive session approved'; exception when insufficient_privilege then null; end;
 perform set_config('test.live_session','yes',true);
 assert api.harbor_membership('approve',null,k)->>'reviewer'=api.current_user_id()::text;
 begin perform core.harbor_dispatch(k,'claim'); raise exception 'forged dispatch'; exception when insufficient_privilege then null; end;
 begin perform api.harbor_membership('request','other'); raise exception 'replacement'; exception when unique_violation then null; end;
end $$;
reset role;
select core.harbor_dispatch(:'rid','claim');
select core.harbor_dispatch(:'rid','verified',40);
set role authenticated;
set test.aal='aal1';
set test.live_session='no';
do $$begin
 begin perform api.harbor_membership('confirm','test-user'); raise exception 'expired session'; exception when insufficient_privilege then null; end;
 assert api.harbor_membership('mine')->>'state'='verified';
end $$;
set test.live_session='yes';
do $$declare r jsonb;
begin
 r:=api.harbor_membership('confirm','test-user');
 assert r->>'state'='approved' and r->>'applicant'=r->>'reviewer';
 assert api.harbor_membership('confirm','test-user')->>'id'=r->>'id';
end $$;
reset role;
select core.harbor_dispatch(id,'claim') from core.harbor_requests where state='approved';
select core.harbor_dispatch(id,'verified',41) from core.harbor_requests where state='executing';
set role authenticated;
select api.harbor_membership('request','test-user')->>'id' as rid \gset
select set_config('test.rid',:'rid',false);
set request.jwt.claims='{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000003"}';
do $$begin
 begin perform api.harbor_membership('confirm','test-user'); raise exception 'member self-review'; exception when insufficient_privilege then null; end;
 begin perform api.harbor_membership('inbox'); raise exception 'member inbox'; exception when insufficient_privilege then null; end;
 begin perform api.harbor_membership('status',null,current_setting('test.rid')::uuid); raise exception 'another applicant'; exception when insufficient_privilege then null; end;
end $$;
set request.jwt.claims='{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000002"}';
set test.tenant='admin';
do $$begin
 begin perform api.harbor_membership('inbox'); raise exception 'wrong org'; exception when insufficient_privilege then null; end;
end $$;
set test.tenant='re8ch';
set test.aal='aal1';
do $$begin
 begin perform api.harbor_membership('approve',null,current_setting('test.rid')::uuid); raise exception 'no step up'; exception when insufficient_privilege then null; end;
end $$;
set test.aal='aal2';
do $$declare k uuid:=current_setting('test.rid')::uuid;
begin
 assert api.harbor_membership('inbox')->'pending'->0->>'id'=k::text;
 assert api.harbor_membership('approve',null,k)->>'state'='approved';
 begin perform api.harbor_membership('approve',null,k); raise exception 'replay'; exception when insufficient_privilege then null; end;
end $$;
reset role;
do $$declare k uuid:=current_setting('test.rid')::uuid;
begin
 assert core.harbor_dispatch(null,'queue')->>0=k::text;
 assert core.harbor_dispatch(k,'inspect')->>'user'='test-user';
 assert core.harbor_dispatch(k,'claim')->>'id'=k::text;
 begin perform core.harbor_dispatch(k,'claim'); raise exception 'double claim'; exception when insufficient_privilege then null; end;
 assert core.harbor_dispatch(k,'unconfirmed')->>'state'='unconfirmed';
 assert core.harbor_dispatch(k,'readback')->>'user'='test-user';
 assert core.harbor_dispatch(k,'verified',42)->>'state'='verified';
 update core.harbor_requests set state='approved',member_id=null where id=k;
 update core.organization_members set status='suspended' where role='admin';
 assert core.harbor_dispatch(k,'claim') is null;
 assert (select state from core.harbor_requests where id=k)='invalid';
 assert not has_function_privilege('service_role','core.harbor_dispatch(uuid,text,bigint)','execute');
 assert not has_function_privilege('anon','api.harbor_membership(text,text,uuid)','execute');
end $$;
