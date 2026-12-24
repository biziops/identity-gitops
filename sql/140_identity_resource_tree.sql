-- Apply in re8ch_identity after 096_identity_native_books.sql. It does not depend on 117 or 119.
-- An owner or admin of an organization reads the resource quotas of every organization below it.
-- Same reach as api.credits_spend_report (045): below admin it needs the administrator step-up.
-- Other people's personal organizations are left out. Read-only; memberships do not change, and
-- api.bifurcate_resource_quotas() keeps answering for direct memberships only, because its callers
-- add up everything it returns.
begin;
set local lock_timeout='3s';
create function api.bifurcate_resource_tree() returns jsonb
language plpgsql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
declare uid uuid:=native_ledger.session_actor(); verified boolean:=true; tenants text[]; result_value jsonb;
begin
 if uid is null then raise insufficient_privilege using message='active session required'; end if;
 begin
  perform core.require_admin_step_up();
 exception when insufficient_privilege then verified:=false;
 end;
 with recursive own as (
  select o.tenant_ref,o.kind,m.role from core.organization_members m join core.organizations o using(tenant_ref)
  where m.user_id=uid and m.status='active' and o.status='active'
 ), managed(tenant_ref,depth) as (
  select tenant_ref,0 from own where role in ('owner','admin') and kind<>'personal'
   and (tenant_ref<>'admin' or verified)
  union
  select o.tenant_ref,p.depth+1 from core.organizations o join managed p on o.parent_ref=p.tenant_ref
  where o.status='active' and o.kind<>'personal' and p.depth<50
 )
 select coalesce(array_agg(tenant_ref order by tenant_ref),array[]::text[]) into tenants
 from (select tenant_ref from own union select tenant_ref from managed) readable;
 insert into native_ledger.calls(actor,op,args)
 values(uid,'bifurcate_resource_quotas',jsonb_build_object('scope',tenants,'params',jsonb_build_array()))
 returning result into result_value;
 -- An organization listed here without items has no readings; one that is absent is not readable.
 return result_value||jsonb_build_object('organizations',to_jsonb(tenants));
end$$;
revoke all on function api.bifurcate_resource_tree() from public,anon,authenticated,service_role;
grant execute on function api.bifurcate_resource_tree() to authenticated;
-- The billing connection belongs to the role that owns the existing read, so this function needs the
-- same owner. That role must be able to check the step-up; otherwise administrators would silently
-- read less than intended.
do $$declare owner_name name:=(select proowner::regrole::text from pg_proc
 where oid='api.bifurcate_resource_quotas()'::regprocedure);
begin
 execute format('alter function api.bifurcate_resource_tree() owner to %s',owner_name);
 if not has_function_privilege(owner_name,'core.require_admin_step_up()','execute')
  or not has_table_privilege(owner_name,'core.organizations','select')
  or not has_table_privilege(owner_name,'core.organization_members','select')
  or not has_table_privilege(owner_name,'native_ledger.calls','insert') then
  raise exception 'the ledger owner lacks a privilege this function needs';
 end if;
end$$;
notify pgrst,'reload schema';
commit;
