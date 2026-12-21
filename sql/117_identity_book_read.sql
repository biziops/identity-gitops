-- Apply in re8ch_identity after 116_billing_book_read.sql. Session-bound book reads for Catalog
-- (contracts/book-read.md). The browser names only the scope kind; the organization is the live
-- active organization and the distributor scope needs an active owner/admin of re8ch.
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

create function native_ledger.book_scope(p_scope text) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare uid uuid:=native_ledger.session_actor(); org text; platform boolean:=false;
begin
 if uid is null then raise insufficient_privilege using message='active session required'; end if;
 if p_scope not in ('personal','organization','distributor') then
  raise exception 'invalid book scope' using errcode='22023';
 end if;
 select a.tenant_ref into org from core.user_active_organizations a
 join core.organization_members m on m.user_id=a.user_id and m.tenant_ref=a.tenant_ref
 join core.organizations o on o.tenant_ref=a.tenant_ref
 where a.user_id=uid and m.status='active' and o.status='active';
 select exists(select from core.organization_members m join core.organizations o using(tenant_ref)
  where m.user_id=uid and m.tenant_ref='re8ch' and m.status='active' and o.status='active'
  and m.role in ('owner','admin') and core.can_access_tenant_resources(uid,'re8ch')) into platform;
 if p_scope='organization' and org is null then raise insufficient_privilege using message='no active organization'; end if;
 if p_scope='distributor' and not platform then raise insufficient_privilege using message='platform operators only'; end if;
 return jsonb_build_array(p_scope,case when p_scope='organization' then org end,p_scope='distributor' and platform);
end $$;
revoke all on function native_ledger.book_scope(text) from public,anon,authenticated,service_role;

create function api.book_accounts(p_scope text,p_start timestamptz,p_end timestamptz) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('book_accounts',native_ledger.book_scope(p_scope)||jsonb_build_array(p_start,p_end))
$$;
create function api.book_register(p_scope text,p_account text default null,p_start timestamptz default null,
 p_end timestamptz default null,p_filter jsonb default null,p_cursor text default null,p_limit integer default 50) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('book_register',native_ledger.book_scope(p_scope)||
  jsonb_build_array(p_account,p_start,p_end,p_filter,p_cursor,p_limit))
$$;
create function api.book_transaction(p_scope text,p_transaction text) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('book_transaction',native_ledger.book_scope(p_scope)||jsonb_build_array(p_transaction))
$$;
create function api.book_report(p_scope text,p_kind text,p_start timestamptz,p_end timestamptz,p_pivot text default 'account') returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('book_report',native_ledger.book_scope(p_scope)||jsonb_build_array(p_kind,p_start,p_end,p_pivot))
$$;
create function api.book_quotas(p_scope text,p_filter jsonb default null,p_cursor text default null,p_limit integer default 50) returns jsonb
language sql volatile security definer set default_transaction_isolation='serializable'
set search_path=pg_catalog,pg_temp as $$
 select native_ledger.call('book_quotas',native_ledger.book_scope(p_scope)||jsonb_build_array(p_filter,p_cursor,p_limit))
$$;
revoke all on function api.book_accounts(text,timestamptz,timestamptz),
 api.book_register(text,text,timestamptz,timestamptz,jsonb,text,integer),
 api.book_transaction(text,text),api.book_report(text,text,timestamptz,timestamptz,text),
 api.book_quotas(text,jsonb,text,integer)
 from public,anon,authenticated,service_role;
grant execute on function api.book_accounts(text,timestamptz,timestamptz),
 api.book_register(text,text,timestamptz,timestamptz,jsonb,text,integer),
 api.book_transaction(text,text),api.book_report(text,text,timestamptz,timestamptz,text),
 api.book_quotas(text,jsonb,text,integer) to authenticated;
notify pgrst,'reload schema';
commit;
