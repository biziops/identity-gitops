begin;
set local role re8ch_billing_migrator;
select set_config('test.directory', :'document', true) as doc \gset
select set_config('test.catalog', :'catalog_document', true) as catalog_doc \gset
do $$
declare
  d jsonb:=current_setting('test.directory')::jsonb;
  catalog_doc jsonb:=current_setting('test.catalog')::jsonb;
  u uuid:=gen_random_uuid();
  v uuid:=gen_random_uuid();
  s text:='example';
  b text:='binding://example';
  h text;
  result jsonb;
begin
  assert not has_function_privilege('billing_commerce_runtime',
    'bifurcate.directory_publication(text,uuid,text,text,jsonb,text,text)','EXECUTE');
  h:=bifurcate.directory_publication('example',u,s,b,d,'plan')->>'planSha256';
  assert h is not null;
  begin
    perform bifurcate.directory_publication('example',u,s,b,d-'openapi','plan');
    raise exception 'accepted modified definition';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.directory_publication('other',u,s,b,d,'apply',h);
    raise exception 'accepted tenant change';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.directory_publication('example',v,s,b,d,'apply',h);
    raise exception 'accepted actor change';
  exception when insufficient_privilege then null; end;
  result:=bifurcate.directory_publication('example',u,s,b,d,'apply',h);
  assert result->>'audienceState'='pending_approval';
  assert result=bifurcate.directory_publication('example',u,s,b,d,'apply',h);
  result:=bifurcate.directory_publication('example',v,s,b,d,'approve',h);
  assert result->>'audienceState'='active';
  assert result=bifurcate.directory_publication('example',v,s,b,d,'approve',h);
  assert exists(select from bifurcate.tool_audiences where publication_ref=result->>'publicationRef'
    and approved_by_subject=v and approved_at is not null and requested_by_subject=u);
  begin
    perform bifurcate.directory_publication('example',u,s,b,d,'approve',h);
    raise exception 'replaced the recorded approver';
  exception when insufficient_privilege then null; end;

  h:=bifurcate.directory_publication('other',u,s,b,d,'plan')->>'planSha256';
  result:=bifurcate.directory_publication('other',u,s,b,d,'apply',h);
  assert result->>'audienceState'='pending_approval';
  begin
    perform bifurcate.directory_publication('example',u,s,b,d,'approve',h);
    raise exception 'accepted cross-organization seal';
  exception when insufficient_privilege then null; end;
  result:=bifurcate.directory_publication('other',u,s,b,d,'approve',h);
  assert result->>'audienceState'='active' and result->>'bindingState'='pending';
  assert result=bifurcate.directory_publication('other',u,s,b,d,'approve',h);
  assert exists(select from bifurcate.tool_audiences where publication_ref=result->>'publicationRef'
    and audience_kind='organization' and target_org_ref='other'
    and approved_by_subject=u and approved_at is not null and requested_by_subject=u);
  assert not exists(select 1 from bifurcate.ready_tool_bindings where binding_ref=result->>'bindingRef');
  assert not has_function_privilege('billing_commerce_runtime',
    'bifurcate.tool_catalog_publication(text,uuid,text,text,jsonb,text,text)','EXECUTE');
  assert not has_function_privilege('billing_commerce_runtime',
    'bifurcate.readonly_publication(boolean,text,uuid,text,text,jsonb,text,text)','EXECUTE');
  begin
    perform bifurcate.tool_catalog_publication('example',u,s,b,d,'plan');
    raise exception 'accepted directory scope as tool catalog';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.directory_publication('example',u,s,b,catalog_doc,'plan');
    raise exception 'accepted tool catalog scope as directory';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.tool_catalog_publication('example',u,s,b,catalog_doc,'plan');
    raise exception 'accepted directory resolver for catalog';
  exception when insufficient_privilege then null; end;
  b:='binding://example/catalog';
  s:='example-catalog';
  result:=bifurcate.tool_catalog_publication('example',u,s,b,catalog_doc,'plan');
  assert result->>'tool'='tool://8iops/tool-catalog' and result->>'scope'='catalog.read';
  h:=result->>'planSha256';
  begin
    perform bifurcate.tool_catalog_publication('other',u,s,b,catalog_doc,'apply',h);
    raise exception 'accepted another organization';
  exception when insufficient_privilege then null; end;
  result:=bifurcate.tool_catalog_publication('example',u,s,b,catalog_doc,'apply',h);
  assert result->>'audienceState'='pending_approval';
  result:=bifurcate.tool_catalog_publication('example',u,s,b,catalog_doc,'approve',h);
  assert result->>'audienceState'='active' and result->>'bindingState'='pending';
  assert result=bifurcate.tool_catalog_publication('example',u,s,b,catalog_doc,'approve',h);
  assert (select count(*)=1 and bool_and(target_org_ref='example' and audience_kind='organization'
    and approved_by_subject=u and requested_by_subject=u and approved_at is not null)
    from bifurcate.tool_audiences where publication_ref=result->>'publicationRef');
  assert not exists(select from bifurcate.ready_tool_bindings where binding_ref=result->>'bindingRef');
  assert not exists(select from bifurcate.active_mcp_catalog where audience_org_ref='other');
end $$;
rollback;
