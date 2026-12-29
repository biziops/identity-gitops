-- Standalone test fixture, disposable PostgreSQL only.
create role re8ch_billing_migrator;
create role billing_commerce_runtime;
grant create on database postgres to re8ch_billing_migrator;
set role re8ch_billing_migrator;
create schema tenant_runtime;
create schema invocation_api;
create schema bifurcate;
grant usage on schema invocation_api to billing_commerce_runtime;
create table tenant_runtime.collaboration_connections(ref text primary key,tenant text,subject text,
 workload_subject text,scopes text,state text,account_id text,expires bigint,provider_credential_ref text);
create table bifurcate.ready_tool_bindings(active_org_ref text,tool_ref text,owner_org_ref text,
 provider_kind text,provider_audience text,allowed_scopes jsonb);
create table bifurcate.installed_tool_bindings(like bifurcate.ready_tool_bindings, revision_ref text);
reset role;
\ir migration.sql
\ir migration.sql
insert into bifurcate.installed_tool_bindings values
 ('re8ch','tool://acme/tools','acme','test','https://test.example/mcp','["test.read","test.write"]','rev1');
insert into tenant_runtime.collaboration_connections
 select 'collaboration://'||repeat('a',32),'re8ch',u,u,'["mail.read"]','Ready','account',
 extract(epoch from now())::bigint+86400,'credential://test/re8ch/123' from (values ('00000000-0000-0000-0000-000000000001')) x(u);
insert into invocation_api.workload_approvals
 select tenant,encode(sha256(convert_to(tenant||'|'||workload_subject||'|'||provider_credential_ref||'|'||account_id,'UTF8')),'hex'),
 'tool://acme/tools','acme','test','https://test.example/mcp','["test.read","test.write"]',true,'test',null
 from tenant_runtime.collaboration_connections;
set role billing_commerce_runtime;
do $$
declare u uuid:='00000000-0000-0000-0000-000000000001'; t text:='tool://acme/tools';
 b text:='collaboration://'||repeat('a',32); a text:='credential://test/re8ch/123'; r record;
begin
 assert not has_table_privilege(current_user,'invocation_api.workload_approvals','UPDATE');
 assert not has_table_privilege(current_user,'invocation_api.workload_leases','INSERT');
 assert not exists(select from invocation_api.discover_workload_binding('re8ch',u,t));
 perform set_config('request.jwt.claims','{"iss":"tenant-invocation-credential-rotator"}',false);
 assert (select binding_ref from invocation_api.discover_workload_binding('re8ch',u,t))=b;
 assert not exists(select from invocation_api.discover_workload_binding('other',u,t));
 assert not exists(select from invocation_api.resolve_collaboration_projection('re8ch',u,a,t));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',gen_random_uuid(),t,'["test.read"]'));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'["other"]'));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'[]'));
 select * into strict r from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'["test.read"]');
 assert r.max_ttl_seconds=300 and r.allowed_scopes='["test.read"]';
 select * into strict r from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'["test.write"]');
 assert r.allowed_scopes='["test.write"]';
 select * into strict r from invocation_api.resolve_collaboration_projection('re8ch',u,a,t);
 assert r.scopes='["test.read","test.write"]' and r.binding_ref=b and r.account_id='account';
 assert not exists(select from invocation_api.resolve_collaboration_projection('re8ch',u,a,t||'2'));
 assert not exists(select from invocation_api.resolve_collaboration_projection('re8ch',u,a||'2',t));
end $$;
reset role;
create function pg_temp.permitted() returns boolean language sql as $$
 select exists(select from invocation_api.resolve_collaboration_projection(
 're8ch','00000000-0000-0000-0000-000000000001','credential://test/re8ch/123','tool://acme/tools'))
$$;
do $$ begin
 assert pg_temp.permitted();
 update bifurcate.installed_tool_bindings set revision_ref='rev2';
 assert not pg_temp.permitted();
 update bifurcate.installed_tool_bindings set revision_ref='rev1';
 update tenant_runtime.collaboration_connections set subject='other';
 assert not pg_temp.permitted();
 update tenant_runtime.collaboration_connections set subject=workload_subject,account_id='other';
 assert not pg_temp.permitted();
 update tenant_runtime.collaboration_connections set account_id='account',state='Revoked';
 assert not pg_temp.permitted();
 update tenant_runtime.collaboration_connections set state='Ready',expires=1;
 assert not pg_temp.permitted();
 update tenant_runtime.collaboration_connections set expires=extract(epoch from now())::bigint+86400;
 assert pg_temp.permitted();
 update invocation_api.workload_approvals set enabled=false;
 assert not pg_temp.permitted();
end $$;
\ir renew.sql
\ir renew.sql
update invocation_api.workload_approvals set enabled=true where approval_ref='test';
insert into invocation_api.renewal_policy values ('test',14*86400,90*86400,true);
-- A stale request and synthetic expiry must not auto-renew a credential.
update invocation_api.workload_leases set requested_at=now()-interval '30 days';
do $$
declare u uuid:='00000000-0000-0000-0000-000000000001'; t text:='tool://acme/tools';
 b text:='collaboration://'||repeat('a',32); a text:='credential://test/re8ch/123';
 r record; d bigint:=floor(extract(epoch from now()))+45*86400;
begin
 select * into strict r from invocation_api.resolve_collaboration_projection('re8ch',u,a,t);
 assert r.expires=r.renew_until;
 assert not exists(select from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'account',d));
 perform * from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'["test.read"]');
 select * into strict r from invocation_api.resolve_collaboration_projection('re8ch',u,a,t);
 assert r.expires<r.renew_until;
 assert not exists(select from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'other',d));
 assert not exists(select from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'account',r.renew_until+1));
 update invocation_api.workload_approvals set expires_at=now()+interval '10 days' where approval_ref='test';
 assert not exists(select from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'account',d));
 update invocation_api.workload_approvals set expires_at=null where approval_ref='test';
 update tenant_runtime.collaboration_connections set state='Revoked';
 assert not exists(select from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'account',d));
 update tenant_runtime.collaboration_connections set state='Ready';
 update invocation_api.renewal_policy set enabled=false where approval='test';
 assert not exists(select from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'account',d));
 update invocation_api.renewal_policy set enabled=true where approval='test';
 assert (select expires from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'account',d))=d;
 assert (select expires from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'account',d))=d;
 assert not exists(select from invocation_api.renew_collaboration_lease('re8ch',u,a,t,'account',d+1));
 assert (select expires from tenant_runtime.collaboration_connections)=d;
 assert (select expires from invocation_api.workload_leases)=d;
 assert (select scopes::jsonb from tenant_runtime.collaboration_connections)='["mail.read"]';
end $$;
