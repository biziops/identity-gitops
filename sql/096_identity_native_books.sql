begin;
set local lock_timeout='3s';
-- Never accept actor or membership from request bodies. Report reads can
-- span active memberships. All mutations require the selected organization.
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
                  'bifurcate_quota_reconcile','bifurcate_resource_quotas','bifurcate_resource_usage')
      or (core.can_access_tenant_resources(uid,m.tenant_ref)
          and (m.role in ('owner','admin') or (m.role='billing' and op_name in
           ('credit_wallet_ensure','credit_exchange_execute','bifurcate_quota_create',
            'bifurcate_measurement_record','bifurcate_measurement_settle','bifurcate_quota_close')))));
 insert into native_ledger.calls(actor,op,args)
 values(uid,op_name,jsonb_build_object('scope',tenants,'params',params))
 returning result into result_value;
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
create function api.billing_wallets() returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('billing_wallets',jsonb_build_array())
$$;
revoke all on function api.billing_wallets() from public,anon,authenticated,service_role;
grant execute on function api.billing_wallets() to authenticated;
create function api.credit_wallet_ensure(p_owner_kind text,p_owner_ref text,p_unit text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('credit_wallet_ensure',jsonb_build_array(p_owner_kind,p_owner_ref,p_unit))
$$;
revoke all on function api.credit_wallet_ensure(text,text,text) from public,anon,authenticated,service_role;
grant execute on function api.credit_wallet_ensure(text,text,text) to authenticated;
create function api.credit_wallet_read(p_wallet uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('credit_wallet_read',jsonb_build_array(p_wallet))
$$;
revoke all on function api.credit_wallet_read(uuid) from public,anon,authenticated,service_role;
grant execute on function api.credit_wallet_read(uuid) to authenticated;
create function api.credit_reconcile(p_wallet uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('credit_reconcile',jsonb_build_array(p_wallet))
$$;
revoke all on function api.credit_reconcile(uuid) from public,anon,authenticated,service_role;
grant execute on function api.credit_reconcile(uuid) to authenticated;
create function api.funds_pool_create(p_owner_account uuid,p_name text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('funds_pool_create',jsonb_build_array(p_owner_account,p_name))
$$;
revoke all on function api.funds_pool_create(uuid,text) from public,anon,authenticated,service_role;
grant execute on function api.funds_pool_create(uuid,text) to authenticated;
create function api.funds_pool_read(p_pool uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('funds_pool_read',jsonb_build_array(p_pool))
$$;
revoke all on function api.funds_pool_read(uuid) from public,anon,authenticated,service_role;
grant execute on function api.funds_pool_read(uuid) to authenticated;
create function api.funds_pool_deposit(p_pool uuid,p_wallet uuid,p_amount bigint,p_key text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('funds_pool_deposit',jsonb_build_array(p_pool,p_wallet,p_amount,p_key))
$$;
revoke all on function api.funds_pool_deposit(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
grant execute on function api.funds_pool_deposit(uuid,uuid,bigint,text) to authenticated;
create function api.funds_pool_withdraw(p_pool uuid,p_wallet uuid,p_amount bigint,p_key text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('funds_pool_withdraw',jsonb_build_array(p_pool,p_wallet,p_amount,p_key))
$$;
revoke all on function api.funds_pool_withdraw(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
grant execute on function api.funds_pool_withdraw(uuid,uuid,bigint,text) to authenticated;
create function api.credit_exchange_quote(p_pool uuid,p_from text,p_to text,p_numerator bigint,p_denominator bigint,p_expires timestamptz) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('credit_exchange_quote',jsonb_build_array(p_pool,p_from,p_to,p_numerator,p_denominator,p_expires))
$$;
revoke all on function api.credit_exchange_quote(uuid,text,text,bigint,bigint,timestamptz) from public,anon,authenticated,service_role;
grant execute on function api.credit_exchange_quote(uuid,text,text,bigint,bigint,timestamptz) to authenticated;
create function api.credit_exchange_execute(p_quote uuid,p_from_account uuid,p_to_account uuid,p_amount bigint,p_key text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('credit_exchange_execute',jsonb_build_array(p_quote,p_from_account,p_to_account,p_amount,p_key))
$$;
revoke all on function api.credit_exchange_execute(uuid,uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
grant execute on function api.credit_exchange_execute(uuid,uuid,uuid,bigint,text) to authenticated;
create function api.bifurcate_resource_quotas() returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_resource_quotas',jsonb_build_array())
$$;
revoke all on function api.bifurcate_resource_quotas() from public,anon,authenticated,service_role;
grant execute on function api.bifurcate_resource_quotas() to authenticated;
create function api.bifurcate_resource_usage(p_start timestamptz,p_end timestamptz) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('bifurcate_resource_usage',jsonb_build_array(p_start,p_end))
$$;
revoke all on function api.bifurcate_resource_usage(timestamptz,timestamptz) from public,anon,authenticated,service_role;
grant execute on function api.bifurcate_resource_usage(timestamptz,timestamptz) to authenticated;
create or replace function api.credits_wallets() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare actor uuid:=native_ledger.session_actor(); active_org text;
begin
 if actor is null then
  return jsonb_build_object('wallets','[]'::jsonb);
 end if;
 select a.tenant_ref into active_org from core.user_active_organizations a
 where a.user_id=actor and core.can_access_tenant_resources(actor,a.tenant_ref);
 return (select jsonb_build_object('wallets',coalesce(jsonb_agg(jsonb_build_object(
  'id',w.id,'ownerKind',w.owner_kind,'ownerRef',w.owner_ref,'unit',w.unit,'balance',w.balance)
  order by w.owner_kind,w.unit,w.id),'[]'::jsonb))
 from biziops_billing_projection.wallet_positions w
 where (w.owner_kind='personal' and w.owner_ref=actor::text)
    or (w.owner_kind='organization' and w.owner_ref=active_org));
end $$;
revoke all on function api.credits_wallets() from public,anon,service_role;
grant execute on function api.credits_wallets() to authenticated;
notify pgrst,'reload schema';
commit;
