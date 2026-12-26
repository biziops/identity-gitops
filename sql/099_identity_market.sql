begin;
set local lock_timeout='3s';
create foreign table native_ledger.market(actor uuid,tenant text,op text,args jsonb,result jsonb)
 server biziops_ledger_writer options(schema_name 'native_ledger',table_name 'market');
create function native_ledger.market_call(operation text,params jsonb) returns jsonb
language plpgsql set search_path=pg_catalog,pg_temp as $$
declare uid uuid:=native_ledger.session_actor(); org text; response jsonb;
begin
 if uid is null then raise insufficient_privilege; end if;
 select m.tenant_ref into org from core.user_active_organizations u
 join core.organization_members m using(user_id,tenant_ref)
 join core.organizations o using(tenant_ref)
 where u.user_id=uid and m.status='active' and o.status='active'
 and (operation not in ('reserve','confirm') or
     (m.role in ('owner','admin','billing') and core.can_access_tenant_resources(uid,m.tenant_ref)));
 if org is null and operation in ('subscriptions','usage','earnings') then raise insufficient_privilege; end if;
 insert into native_ledger.market(actor,tenant,op,args) values(uid,org,operation,params)
 returning result into response;
 return response;
end$$;
revoke all on function native_ledger.market_call(text,jsonb) from public,anon,authenticated,service_role;
create function api.catalog_orders() returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.market_call('orders',jsonb_build_array())
$$;
revoke all on function api.catalog_orders() from public,anon,authenticated,service_role;
grant execute on function api.catalog_orders() to authenticated;
create function api.catalog_order(p_order_id uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.market_call('order',jsonb_build_array(p_order_id))
$$;
revoke all on function api.catalog_order(uuid) from public,anon,authenticated,service_role;
grant execute on function api.catalog_order(uuid) to authenticated;
create function api.catalog_services() returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.market_call('services',jsonb_build_array())
$$;
revoke all on function api.catalog_services() from public,anon,authenticated,service_role;
grant execute on function api.catalog_services() to authenticated;
create function api.catalog_subscriptions() returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.market_call('subscriptions',jsonb_build_array())
$$;
revoke all on function api.catalog_subscriptions() from public,anon,authenticated,service_role;
grant execute on function api.catalog_subscriptions() to authenticated;
create function api.catalog_usage() returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.market_call('usage',jsonb_build_array())
$$;
revoke all on function api.catalog_usage() from public,anon,authenticated,service_role;
grant execute on function api.catalog_usage() to authenticated;
create function api.catalog_earnings() returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.market_call('earnings',jsonb_build_array())
$$;
revoke all on function api.catalog_earnings() from public,anon,authenticated,service_role;
grant execute on function api.catalog_earnings() to authenticated;
create function api.catalog_reserve(p_account uuid,p_service_ref text,p_scope_hash text,p_expires timestamptz,p_idempotency_key text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.market_call('reserve',jsonb_build_array(p_account,p_service_ref,p_scope_hash,p_expires,p_idempotency_key))
$$;
revoke all on function api.catalog_reserve(uuid,text,text,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function api.catalog_reserve(uuid,text,text,timestamptz,text) to authenticated;
create function api.catalog_confirm(p_quote uuid) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.market_call('confirm',jsonb_build_array(p_quote))
$$;
revoke all on function api.catalog_confirm(uuid) from public,anon,authenticated,service_role;
grant execute on function api.catalog_confirm(uuid) to authenticated;
notify pgrst,'reload schema';
commit;
