begin transaction isolation level serializable;
create function payment_api.funds_pool_read(p_actor uuid,p_tenants text[],p_pool uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='repeatable read'
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare pool billing.funds_pools; account record; actual bigint; expected numeric; missing bigint;
 items jsonb:='[]'::jsonb; balanced boolean:=true;
begin
 select * into strict pool from billing.funds_pools where id=p_pool;
 if not billing.can_use(pool.owner_account_id,p_actor,p_tenants) then raise exception 'pool access denied' using errcode='42501'; end if;
 for account in select f.account_id,f.unit,u.minor_scale from billing.funds_pool_accounts f join billing.credit_units u using(unit) where f.pool_id=p_pool order by f.unit loop
  actual:=billing.omni_balance(account.account_id);
  select coalesce(sum(case when credit_billing_account_id=account.account_id then amount else -amount end),0)
   into expected from billing.omni_transfer_refs where account.account_id in(debit_billing_account_id,credit_billing_account_id);
  select count(*) into missing from billing.omni_transfer_refs r left join omni_ledger.transfers t on t.id::uuid=r.transfer_id
   where account.account_id in(r.debit_billing_account_id,r.credit_billing_account_id) and t.id is null;
  balanced:=balanced and actual=expected and missing=0;
  items:=items||jsonb_build_array(jsonb_build_object('account_id',account.account_id,'unit',account.unit,'minor_scale',account.minor_scale,
   'balance_atoms',actual,'journal_balance_atoms',expected,'difference_atoms',actual-expected,'balanced',actual=expected and missing=0,'missing_transfers',missing));
 end loop;
 return jsonb_build_object('pool',to_jsonb(pool),'accounts',items,'balanced',balanced,'external_cash_exchange_enabled',false);
end $$;

create or replace function payment_api.funds_pool_deposit(p_actor uuid,p_tenants text[],p_pool uuid,p_wallet uuid,p_amount bigint,p_key text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable'
set search_path=billing,pg_catalog,pg_temp as $$
declare pool billing.funds_pools; owner billing.accounts; wallet billing.accounts; account uuid; transfer uuid;
begin
 select * into strict pool from billing.funds_pools where id=p_pool for update;
 if not billing.can_use(pool.owner_account_id,p_actor,p_tenants) or not billing.can_use(p_wallet,p_actor,p_tenants) then
  raise exception 'pool liquidity deposit denied' using errcode='42501'; end if;
 select * into strict owner from billing.accounts where id=pool.owner_account_id;
 select * into strict wallet from billing.accounts where id=p_wallet;
 if (owner.owner_kind,owner.owner_ref) is distinct from (wallet.owner_kind,wallet.owner_ref) then
  raise exception 'pool liquidity deposit must retain the same owner' using errcode='42501'; end if;
 if p_key is null or length(p_key) not between 8 and 100 then raise exception 'invalid idempotency key' using errcode='22023'; end if;
 account:=billing.pool_account(p_pool,wallet.unit);
 transfer:=billing.omni_post('adjustment','pool-deposit:'||p_pool||':'||p_actor||':'||p_key,p_wallet,account,p_amount);
 return jsonb_build_object('transfer_id',transfer,'unit',wallet.unit,'amount',p_amount);
end $$;

create function payment_api.funds_pool_withdraw(p_actor uuid,p_tenants text[],p_pool uuid,p_wallet uuid,p_amount bigint,p_key text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable'
set search_path=billing,pg_catalog,pg_temp as $$
declare pool billing.funds_pools; owner billing.accounts; wallet billing.accounts; account uuid; transfer uuid;
begin
 select * into strict pool from billing.funds_pools where id=p_pool for update;
 if not billing.can_use(pool.owner_account_id,p_actor,p_tenants) or not billing.can_use(p_wallet,p_actor,p_tenants) then
  raise exception 'pool withdrawal denied' using errcode='42501'; end if;
 select * into strict owner from billing.accounts where id=pool.owner_account_id;
 select * into strict wallet from billing.accounts where id=p_wallet;
 if (owner.owner_kind,owner.owner_ref) is distinct from (wallet.owner_kind,wallet.owner_ref) then
  raise exception 'pool withdrawal must retain the same owner' using errcode='42501'; end if;
 if p_key is null or length(p_key) not between 8 and 100 then raise exception 'invalid idempotency key' using errcode='22023'; end if;
 account:=billing.pool_account(p_pool,wallet.unit);
 transfer:=billing.omni_post('release','pool-withdrawal:'||p_pool||':'||p_actor||':'||p_key,account,p_wallet,p_amount);
 return jsonb_build_object('transfer_id',transfer,'unit',wallet.unit,'amount',p_amount);
end $$;
alter function payment_api.funds_pool_read(uuid,text[],uuid) owner to re8ch_billing_owner;
alter function payment_api.funds_pool_withdraw(uuid,text[],uuid,uuid,bigint,text) owner to re8ch_billing_owner;
revoke all on function payment_api.funds_pool_read(uuid,text[],uuid),payment_api.funds_pool_withdraw(uuid,text[],uuid,uuid,bigint,text) from public;
grant execute on function payment_api.funds_pool_read(uuid,text[],uuid) to payment_app_ro;
grant execute on function payment_api.funds_pool_withdraw(uuid,text[],uuid,uuid,bigint,text) to payment_app_rw;
notify pgrst,'reload schema';
commit;
