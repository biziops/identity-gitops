begin;
set local role re8ch_billing_migrator;
do $$
declare actor uuid:=gen_random_uuid(); pub text:='toolpub_admindemo';
begin
  insert into bifurcate.tool_publications(publication_ref,owner_org_ref,slug,display_name,created_by_subject)
    values(pub,'admin','demo','Demo',actor);
  insert into bifurcate.tool_audiences(audience_ref,publication_ref,target_org_ref,audience_kind,requested_by_subject)
    values('toolaud_'||repeat('7',32),pub,'admin','admin',actor);
  begin
    perform bifurcate.approve_own_audience('admin',actor,pub);
    raise exception 'unconfigured self approval';
  exception when insufficient_privilege then null; end;
  perform bifurcate.configure_owner_review('admin',actor);
  perform bifurcate.configure_owner_review('other',actor);
  begin
    perform bifurcate.approve_own_audience('other',actor,pub);
    raise exception 'cross-organization approval';
  exception when insufficient_privilege then null; end;
  begin
    perform bifurcate.approve_own_audience('admin',gen_random_uuid(),pub);
    raise exception 'wrong actor';
  exception when insufficient_privilege then null; end;
  assert bifurcate.approve_own_audience('admin',actor,pub)='active';
  assert bifurcate.approve_own_audience('admin',actor,pub)='active';
  assert (select approved_at is not null and approved_by_subject=actor from bifurcate.tool_audiences where publication_ref=pub);
  assert not has_function_privilege('billing_commerce_runtime','bifurcate.configure_owner_review(text,uuid)','execute');
  assert not has_function_privilege('billing_commerce_runtime','bifurcate.approve_own_audience(text,uuid,text)','execute');
end $$;
rollback;
