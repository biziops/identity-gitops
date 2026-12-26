begin;
-- Disposable PostgreSQL only. Run from this directory.
insert into bifurcate.tool_publications(publication_ref,owner_org_ref,slug,display_name,lifecycle,created_by_subject)
values ('toolpub_demo0001','re8ch','mobile-device','Demo','published',gen_random_uuid());

with spec as (select jsonb_build_object(
  'toolRef','tool://re8ch/mobile-device',
  'providerAudience','https://re8ch-mobile-control-gateway.apps.re8ch.com',
  'endpoint','https://re8ch-mobile-control-gateway.apps.re8ch.com/mcp',
  'allowedScopes',jsonb_build_array('device:control'),
  'protocol','streamable-http','upstreamRevision','sha256:'||repeat('b',64)) as doc)
insert into bifurcate.tool_revisions(revision_ref,publication_ref,revision_number,definition,definition_sha256,lifecycle,created_by_subject)
select 'toolrev_'||repeat('1',32),'toolpub_demo0001',1,doc,encode(sha256(convert_to(doc::text,'UTF8')),'hex'),'published',gen_random_uuid() from spec;
insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,state,requested_by_subject,approved_by_subject,approved_at)
values ('toolaud_'||repeat('2',32),'toolpub_demo0001','re8ch','organization','active',gen_random_uuid(),gen_random_uuid(),now());
insert into bifurcate.tool_installations(installation_ref,audience_ref,publication_ref,installed_org_ref,revision_ref,state,installed_by_subject,installed_at)
values ('toolins_'||repeat('3',32),'toolaud_'||repeat('2',32),'toolpub_demo0001','re8ch','toolrev_'||repeat('1',32),'installed',gen_random_uuid(),now());
insert into bifurcate.tool_bindings(binding_ref,installation_ref,owner_org_ref,service_instance_ref,service_binding_ref,provider_kind,state,ready_at)
values ('toolbind_'||repeat('4',32),'toolins_'||repeat('3',32),'re8ch','service://re8ch/mobile-device','binding://re8ch/mobile-device','mcp','ready',now());

set local role billing_commerce_runtime;
do $$
declare
  b text := 'toolbind_'||repeat('4',32);
begin
  assert (select tool_ref='tool://re8ch/mobile-device' and max_ttl_seconds=300
    and allowed_scopes='["device:control"]'::jsonb
    from bifurcate_api.resolve_tool_invocation(b,'re8ch'));
  assert not exists(select from invocation_api.resolve_tool_invocation(b,'re8ch'));
  perform set_config('request.jwt.claims','{"iss":"other"}',true);
  assert not exists(select from invocation_api.resolve_tool_invocation(b,'re8ch'));
  perform set_config('request.jwt.claims','{"iss":"tenant-invocation-credential-rotator"}',true);
  assert (select count(*)=1 from invocation_api.resolve_tool_invocation(b,'re8ch'));
  assert not exists(select from invocation_api.resolve_tool_invocation(b,'admin'));
  assert not exists(select from bifurcate_api.resolve_tool_invocation(b,'admin'));
  assert not exists(select from bifurcate_api.resolve_tool_invocation(b||'x','re8ch'));
end $$;
reset role;

grant usage on schema bifurcate to re8ch_catalog_migrator;
grant execute on function bifurcate.valid_mcp_upstream_definition(jsonb), bifurcate.mcp_payload_has_no_sensitive_keys(jsonb) to re8ch_catalog_migrator;
grant select on bifurcate.ready_tool_bindings to re8ch_catalog_migrator;
grant select (revision_ref,definition,definition_sha256) on bifurcate.tool_revisions to re8ch_catalog_migrator;
grant select,insert,update on bifurcate.mcp_public_bindings to re8ch_catalog_migrator;
set local role re8ch_catalog_migrator;
do $$
declare
  srv text := 'mcpsrv_'||repeat('9',32);
  b text := 'toolbind_'||repeat('4',32);
  d text := (select definition_sha256 from bifurcate.tool_revisions where revision_ref='toolrev_'||repeat('1',32));
  ref text := 'binding://re8ch/mobile-device';
  bad record;
begin
  assert not has_function_privilege('billing_commerce_runtime',
    'bifurcate.prebind_native_mcp(text,text,text,text,text,text)','EXECUTE');
  for bad in select * from (values
    ('other','mobile-device',ref,d), ('re8ch','other',ref,d),
    ('re8ch','mobile-device','binding://other/mobile-device',d),
    ('re8ch','mobile-device',ref,repeat('0',64))
  ) as x(org,slug,resolver,digest) loop
    begin
      perform bifurcate.prebind_native_mcp(bad.org,srv,bad.slug,b,bad.resolver,bad.digest);
      raise exception 'invalid binding accepted';
    exception when insufficient_privilege then null; end;
  end loop;
  assert bifurcate.prebind_native_mcp('re8ch',srv,'mobile-device',b,ref,d);
  assert not bifurcate.prebind_native_mcp('re8ch',srv,'mobile-device',b,ref,d);
  assert (select definition->>'endpoint'='https://re8ch-mobile-control-gateway.apps.re8ch.com/mcp'
    and definition->>'upstreamRevision'='sha256:'||repeat('b',64)
    from bifurcate.mcp_public_bindings where server_ref=srv);
  update bifurcate.mcp_public_bindings set enabled=false where server_ref=srv;
  begin
    perform bifurcate.prebind_native_mcp('re8ch',srv,'mobile-device',b,ref,d);
    raise exception 'binding reactivated';
  exception when raise_exception then
    if sqlerrm <> 'conflicting or disabled binding' then raise; end if;
  end;
end $$;
rollback;

begin;
set local role re8ch_billing_migrator;
do $$
declare
  m uuid:=gen_random_uuid();
  url text:='https://re8ch-mobile-control-gateway.apps.re8ch.com';
  img text:='sha256:'||repeat('a',64);
  ref text:='binding://re8ch/test-fixture';
  plan jsonb;
  seal text;
  reply jsonb;
begin
  assert not has_function_privilege('billing_commerce_runtime',
    'bifurcate.stage_native_mcp(text,uuid,text,text,text,text,text,text)','EXECUTE');
  plan:=bifurcate.stage_native_mcp('re8ch',m,'mobile-device',url,img,'device:control',ref);
  seal:=plan->>'planSha256';
  assert not exists(select from bifurcate.tool_publications where publication_ref=plan->>'publicationRef');
  begin
    perform bifurcate.stage_native_mcp('re8ch',m,'mobile-device',url,img,'device:admin',ref,seal);
    raise exception 'changed scope accepted';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.stage_native_mcp('re8ch',m,'mobile-device',url,img,'device:control','binding://other/ref');
    raise exception 'cross-organization binding accepted';
  exception when insufficient_privilege then null; end;
  reply:=bifurcate.stage_native_mcp('re8ch',m,'mobile-device',url,img,'device:control',ref,seal);
  assert reply->>'bindingState'='pending' and reply->>'audienceState'='pending_approval';
  perform bifurcate.configure_owner_review('re8ch',m);
  reply:=bifurcate.stage_native_mcp('re8ch',m,'mobile-device',url,img,'device:control',ref,seal);
  assert reply->>'audienceState'='active' and reply->>'bindingState'='pending';
  assert reply=bifurcate.stage_native_mcp('re8ch',m,'mobile-device',url,img,'device:control',ref,seal);
  assert not exists(select from bifurcate.ready_tool_bindings where binding_ref=reply->>'bindingRef');
  assert not exists(select from bifurcate.mcp_public_bindings where slug='mobile-device');
end $$;
rollback;
