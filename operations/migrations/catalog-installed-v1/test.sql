begin;
set local role re8ch_billing_migrator;
do $$
declare v text:='tool://8iops/stalwart-agent-tools';
begin
 assert (select count(*)=1 from bifurcate.installed_tool_bindings
   where active_org_ref='re8ch' and tool_ref=v and owner_org_ref='8iops' and provider_kind='stalwart'
   and provider_audience='https://tools.service.re8ch.com/stalwart/mcp'
   and allowed_scopes='["contacts.read","contacts.write","calendar.read","calendar.subscribe"]'::jsonb);
 assert not has_table_privilege('billing_commerce_runtime','bifurcate.installed_tool_bindings','select');
 assert not has_table_privilege('billing_commerce_runtime','bifurcate.installed_tool_revisions','insert');
 update bifurcate.installed_tool_revisions set valid_from=now()-interval '2 day',valid_until=now()-interval '1 day' where tool_ref=v;
 assert not exists(select from bifurcate.installed_tool_bindings where tool_ref=v);
 update bifurcate.installed_tool_revisions set valid_until='infinity',revoked_at=now() where tool_ref=v;
 assert not exists(select from bifurcate.installed_tool_bindings where tool_ref=v);
end $$;
rollback;
