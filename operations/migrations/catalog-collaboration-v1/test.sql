begin;
-- Disposable PostgreSQL only. Run from this directory.
insert into bifurcate.tool_publications(publication_ref,owner_org_ref,slug,display_name,lifecycle,created_by_subject)
values ('toolpub_demo0001','re8ch','mail-provider','Demo','published',gen_random_uuid());

with spec as (select jsonb_build_object(
  'toolRef','tool://re8ch/mail-provider',
  'providerAudience','https://re8ch-mail-provider.apps.re8ch.com',
  'endpoint','https://re8ch-mail-provider.apps.re8ch.com/mcp',
  'allowedScopes',jsonb_build_array('contacts.read','contacts.write','calendar.read','calendar.subscribe'),
  'protocol','streamable-http','upstreamRevision','sha256:'||repeat('b',64)) as doc)
insert into bifurcate.tool_revisions(revision_ref,publication_ref,revision_number,definition,definition_sha256,lifecycle,created_by_subject)
select 'toolrev_'||repeat('1',32),'toolpub_demo0001',1,doc,encode(sha256(convert_to(doc::text,'UTF8')),'hex'),'published',gen_random_uuid() from spec;
insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,state,requested_by_subject,approved_by_subject,approved_at)
values ('toolaud_'||repeat('2',32),'toolpub_demo0001','re8ch','organization','active',gen_random_uuid(),gen_random_uuid(),now());
insert into bifurcate.tool_installations(installation_ref,audience_ref,publication_ref,installed_org_ref,revision_ref,state,installed_by_subject,installed_at)
values ('toolins_'||repeat('3',32),'toolaud_'||repeat('2',32),'toolpub_demo0001','re8ch','toolrev_'||repeat('1',32),'installed',gen_random_uuid(),now());
insert into bifurcate.tool_bindings(binding_ref,installation_ref,owner_org_ref,service_instance_ref,service_binding_ref,provider_kind,state,ready_at)
values ('toolbind_'||repeat('4',32),'toolins_'||repeat('3',32),'re8ch','service://re8ch/mail-provider','binding://re8ch/mail-provider','stalwart','ready',now());
insert into tenant_runtime.collaboration_connections values (
 'collaboration://'||repeat('1',32),'re8ch','00000000-0000-0000-0000-000000000001',
 '00000000-0000-0000-0000-000000000002','["contacts.read","contacts.write","calendar.read"]',
 'Ready',extract(epoch from statement_timestamp())::bigint+90,'credential://stalwart/re8ch/'||repeat('2',32));
set local role billing_commerce_runtime;
do $$
declare
 b text:='collaboration://'||repeat('1',32);
 t text:='tool://re8ch/mail-provider';
 u uuid:='00000000-0000-0000-0000-000000000002';
 s jsonb:='["contacts.read","contacts.write"]';
 result record;
begin
 assert not has_function_privilege('public','invocation_api.resolve_collaboration_invocation(text,text,uuid,text,jsonb)','execute');
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,s));
 perform set_config('request.jwt.claims','{"iss":"tenant-invocation-credential-rotator"}',true);
 select * into strict result from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,s);
 assert result.max_ttl_seconds between 1 and 91 and result.allowed_scopes=s and result.binding_ref=b;
 assert (select count(*) from jsonb_object_keys(to_jsonb(result)))=7;
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',gen_random_uuid(),t,s));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'other',u,t,s));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'["calendar.subscribe"]'));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'["contacts.read","contacts.read"]'));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'[]'));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t,'[null]'));
 assert not exists(select from invocation_api.resolve_collaboration_invocation(b,'re8ch',u,t||'2',s));
end $$;
reset role;
create function pg_temp.permitted() returns boolean language sql as $$
 select exists(select from invocation_api.resolve_collaboration_invocation(
  'collaboration://'||repeat('1',32),'re8ch','00000000-0000-0000-0000-000000000002',
  'tool://re8ch/mail-provider','["contacts.write"]'));
$$;
do $$
begin
 assert pg_temp.permitted();
 update tenant_runtime.collaboration_connections set state='Revoked';
 assert not pg_temp.permitted();
 update tenant_runtime.collaboration_connections set state='Ready',expires=0;
 assert not pg_temp.permitted();
 update tenant_runtime.collaboration_connections set expires=4102444800,scopes='junk';
 assert not pg_temp.permitted();
 update tenant_runtime.collaboration_connections set scopes='["contacts.write"]';
 assert pg_temp.permitted();
 update bifurcate.tool_bindings set state='pending';
 assert not pg_temp.permitted();
end $$;
rollback;
