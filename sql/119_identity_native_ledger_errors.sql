-- Apply in re8ch_identity after 117_identity_book_read.sql (biziops/identity-gitops#517).
-- Schemathesis on the native ledger contract (openapi/native-ledger.json) found that an unknown
-- model, quota or measurement id answered HTTP 500 (SQLSTATE P0002 from a strict lookup in
-- billing). native_ledger.call now maps that to PostgREST's PT404, i.e. HTTP 404. Everything else
-- is the 117 definition unchanged.
begin;
set local lock_timeout='3s';
create or replace function native_ledger.call(op_name text,params jsonb) returns jsonb
language plpgsql set search_path=pg_catalog,pg_temp as $$
declare uid uuid:=native_ledger.session_actor(); result_value jsonb; tenants text[];
begin
 if uid is null then raise insufficient_privilege using message='active session required'; end if;
 select coalesce(array_agg(m.tenant_ref order by m.tenant_ref),array[]::text[]) into tenants
 from core.organization_members m join core.organizations o using(tenant_ref)
 where m.user_id=uid and m.status='active' and o.status='active'
 and (op_name in ('billing_wallets','my_journal','credit_wallet_read','credit_reconcile',
                  'funds_pool_read','bifurcate_model_read','bifurcate_quota_read',
                  'bifurcate_quota_reconcile','bifurcate_resource_quotas','bifurcate_resource_usage',
                  'book_accounts','book_register','book_transaction','book_report','book_quotas')
      or (core.can_access_tenant_resources(uid,m.tenant_ref)
          and (m.role in ('owner','admin') or (m.role='billing' and op_name in
           ('credit_wallet_ensure','credit_exchange_execute','bifurcate_quota_create',
            'bifurcate_measurement_record','bifurcate_measurement_settle','bifurcate_quota_close')))));
 begin
  insert into native_ledger.calls(actor,op,args)
  values(uid,op_name,jsonb_build_object('scope',tenants,'params',params))
  returning result into result_value;
 exception when no_data_found then
  -- A strict lookup in billing found no row: an unknown id, not a server fault.
  raise sqlstate 'PT404' using message='not found';
 end;
 if op_name='billing_wallets' then
  return result_value||jsonb_build_object('context',jsonb_build_object(
   'userId',uid,'activeTenantRef',(select tenant_ref from core.user_active_organizations
     where user_id=uid and tenant_ref=any(tenants)),
   'memberships',coalesce((select jsonb_agg(jsonb_build_object(
     'tenantRef',o.tenant_ref,'role',m.role,'status',m.status,'displayName',o.display_name)
     order by o.tenant_ref) from core.organizations o join core.organization_members m using(tenant_ref)
     where m.user_id=uid and o.tenant_ref=any(tenants)),'[]'::jsonb)));
 end if;
 return result_value;
end$$;
notify pgrst,'reload schema';
commit;
