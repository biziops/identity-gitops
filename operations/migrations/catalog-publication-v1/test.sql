begin;
set local role re8ch_billing_migrator;
select set_config('test.directory', :'document', true) as doc \gset
do $$
declare
  d jsonb:=current_setting('test.directory')::jsonb;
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
  begin
    perform bifurcate.directory_publication('example',u,s,b,d,'approve',h);
    raise exception 'accepted self approval';
  exception when insufficient_privilege then null; end;
  result:=bifurcate.directory_publication('example',v,s,b,d,'approve',h);
  assert result->>'audienceState'='active';
  assert result=bifurcate.directory_publication('example',v,s,b,d,'approve',h);
  assert not exists(select 1 from bifurcate.ready_tool_bindings where binding_ref=result->>'bindingRef');
end $$;
rollback;
