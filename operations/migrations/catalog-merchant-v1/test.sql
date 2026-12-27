-- Disposable cluster only. Model one actual installation, leave B absent.
begin isolation level serializable;
insert into bifurcate.tool_publications(publication_ref,owner_org_ref,slug,display_name,lifecycle,created_by_subject)
values ('toolpub_merchant1','re8ch','merchant-a','Merchant A','published',gen_random_uuid());
with spec as (select jsonb_build_object(
  'toolRef','tool://re8ch/merchant-a',
  'providerAudience','https://re8ch-catalog-70a230eea603701676e42dd8.apps.re8ch.com',
  'endpoint','https://re8ch-catalog-70a230eea603701676e42dd8.apps.re8ch.com/mcp',
  'allowedScopes',jsonb_build_array('merchant.a.control'),
  'protocol','streamable-http','upstreamRevision','sha256:'||repeat('a',64)) as doc)
insert into bifurcate.tool_revisions(revision_ref,publication_ref,revision_number,definition,definition_sha256,lifecycle,created_by_subject)
select 'toolrev_'||repeat('1',32),'toolpub_merchant1',1,doc,encode(sha256(convert_to(doc::text,'UTF8')),'hex'),'published',gen_random_uuid() from spec;
insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,state,requested_by_subject,approved_by_subject,approved_at)
values ('toolaud_'||repeat('2',32),'toolpub_merchant1','re8ch','organization','active',gen_random_uuid(),gen_random_uuid(),now());
insert into bifurcate.tool_installations(installation_ref,audience_ref,publication_ref,installed_org_ref,revision_ref,state,installed_by_subject,installed_at)
values ('toolins_'||repeat('3',32),'toolaud_'||repeat('2',32),'toolpub_merchant1','re8ch','toolrev_'||repeat('1',32),'installed',gen_random_uuid(),now());
insert into bifurcate.tool_bindings(binding_ref,installation_ref,owner_org_ref,service_instance_ref,service_binding_ref,provider_kind,state,ready_at)
values ('toolbind_'||repeat('4',32),'toolins_'||repeat('3',32),'re8ch','service://re8ch/merchant-a','binding://re8ch/fixture-a','mcp','ready',now());
grant usage on schema bifurcate to re8ch_catalog_migrator;
grant execute on function bifurcate.valid_mcp_upstream_definition(jsonb), bifurcate.mcp_payload_has_no_sensitive_keys(jsonb) to re8ch_catalog_migrator;
grant select on bifurcate.ready_tool_bindings to re8ch_catalog_migrator;
grant select (revision_ref,definition,definition_sha256) on bifurcate.tool_revisions to re8ch_catalog_migrator;
grant select,insert,update on bifurcate.mcp_public_bindings to re8ch_catalog_migrator;
set local role re8ch_catalog_migrator;
\ir guard.sql
do $$
declare
  srv text := 'mcpsrv_'||repeat('5',32);
  b text := 'toolbind_'||repeat('4',32);
  d text := (select definition_sha256 from bifurcate.tool_revisions where revision_ref='toolrev_'||repeat('1',32));
  img text := 'sha256:'||repeat('a',64);
  ref text := 'binding://re8ch/fixture-a';
  bad record;
begin
  for bad in select * from (values
    ('b',b,ref,img,d), ('a',b,'binding://admin/fixture-a',img,d),
    ('a',b,'binding://re8ch/fixture-b',img,d), ('a',b,ref,'sha256:'||repeat('b',64),d),
    ('a','toolbind_'||repeat('5',32),ref,img,d), ('a',b,ref,img,repeat('0',64))
  ) as x(slot,binding,resolver,digest,rev) loop
    begin
      perform pg_temp.prebind_merchant(bad.slot,srv,bad.binding,bad.resolver,bad.digest,bad.rev);
      raise exception 'invalid merchant receipt accepted';
    exception when insufficient_privilege then null; end;
  end loop;
  assert pg_temp.prebind_merchant('a',srv,b,ref,img,d);
  assert not pg_temp.prebind_merchant('a',srv,b,ref,img,d);
  assert (select count(*)=1 from bifurcate.mcp_public_bindings where server_ref=srv);
end $$;
rollback;
