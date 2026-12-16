begin;
set local role re8ch_billing_migrator;
select set_config('test.eighti_meta', :'meta_document', true) as doc \gset
do $$
declare
  d jsonb:=current_setting('test.eighti_meta')::jsonb;
  u uuid:=gen_random_uuid();
  v uuid:=gen_random_uuid();
  s text:='example';
  b text:='binding://example';
  h text;
  result jsonb;
begin
  assert not has_function_privilege('billing_commerce_runtime',
    'bifurcate.eighti_meta_publication(text,uuid,text,text,jsonb,text,text)','EXECUTE');
  begin
    perform bifurcate.directory_publication('example',u,s,b,d,'plan');
    raise exception 'directory accepted meta definition';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.eighti_meta_publication('example',u,s,b,
      jsonb_set(d,'{allowedScopes,0}','"agents.admin"'),'plan');
    raise exception 'accepted scope change';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.eighti_meta_publication('example',u,s,b,
      jsonb_set(d,'{openapi,paths,/v1/meta/operations,post,requestBody,content,application/json,schema,oneOf,1,properties,operation,properties,toolName,const}',
                '"access.grant"'),'plan');
    raise exception 'accepted authority expansion';
  exception when insufficient_privilege then null; end;
  h:=bifurcate.eighti_meta_publication('example',u,s,b,d,'plan')->>'planSha256';
  assert h is not null;
  begin
    perform bifurcate.eighti_meta_publication('example',u,s,b,d-'openapi','plan');
    raise exception 'accepted modified definition';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.eighti_meta_publication('other',u,s,b,d,'apply',h);
    raise exception 'accepted tenant change';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.eighti_meta_publication('example',v,s,b,d,'apply',h);
    raise exception 'accepted actor change';
  exception when insufficient_privilege then null; end;
  result:=bifurcate.eighti_meta_publication('example',u,s,b,d,'apply',h);
  assert result->>'audienceState'='pending_approval';
  assert result=bifurcate.eighti_meta_publication('example',u,s,b,d,'apply',h);
  begin
    perform bifurcate.eighti_meta_publication('admin',u,s,b,d,'approve',h);
    raise exception 'accepted admin approval';
  exception when insufficient_privilege then null; end;
  result:=bifurcate.eighti_meta_publication('example',v,s,b,d,'approve',h);
  assert result->>'audienceState'='active';
  assert result=bifurcate.eighti_meta_publication('example',v,s,b,d,'approve',h);
  assert not exists(select 1 from bifurcate.ready_tool_bindings where binding_ref=result->>'bindingRef');
  assert exists(select from bifurcate.tool_audiences where publication_ref=result->>'publicationRef'
    and approved_by_subject=v and approved_at is not null and requested_by_subject=u);
  begin
    perform bifurcate.eighti_meta_publication('example',u,s,b,d,'approve',h);
    raise exception 'replaced the recorded approver';
  exception when insufficient_privilege then null; end;

  h:=bifurcate.eighti_meta_publication('other',u,s,b,d,'plan')->>'planSha256';
  result:=bifurcate.eighti_meta_publication('other',u,s,b,d,'apply',h);
  assert result->>'audienceState'='pending_approval';
  begin
    perform bifurcate.eighti_meta_publication('example',u,s,b,d,'approve',h);
    raise exception 'accepted cross-organization seal';
  exception when insufficient_privilege then null; end;
  result:=bifurcate.eighti_meta_publication('other',u,s,b,d,'approve',h);
  assert result->>'audienceState'='active' and result->>'bindingState'='pending';
  assert result=bifurcate.eighti_meta_publication('other',u,s,b,d,'approve',h);
  assert exists(select from bifurcate.tool_audiences where publication_ref=result->>'publicationRef'
    and audience_kind='organization' and target_org_ref='other'
    and approved_by_subject=u and approved_at is not null and requested_by_subject=u);
end $$;
rollback;
