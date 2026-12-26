begin;
set local lock_timeout='3s';

-- Keyset on native UTC posting time and transaction GUID, constrained to the same register.
create or replace function payment_api.credit_journal_page(p_actor uuid,p_tenants text[],p_wallet uuid,p_section text,p_before text)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare result jsonb; decimals integer;
begin
 select u.minor_scale into decimals from billing.accounts a join billing.credit_units u using(unit)
 where a.id=p_wallet and billing.can_use(a.id,p_actor,p_tenants);
 if not found then raise exception 'account access denied' using errcode='42501'; end if;
 if p_section not in ('available','reserved') or p_before is null or
    (p_before<>'start' and p_before!~'^[a-f0-9]{32}$') then raise exception 'invalid page' using errcode='22023';end if;
 with ledgers as (
 select p_wallet id where p_section='available'
 union all select q.escrow_account from bifurcate_metering.quotas q
 where p_section='reserved' and q.consumer_account=p_wallet
 ), entries as materialized (
 select t.guid,t.post_date posted,coalesce(r.kind,'posting') kind,
 -sum(s.quantity_num::numeric*(power(10,decimals)::bigint/s.quantity_denom)) delta
 from ledgers a join billing.gnc_accounts g on g.billing_account_id=a.id
 join gnucash.splits s on s.account_guid=g.account_guid
 join gnucash.transactions t on t.guid=s.tx_guid
 left join billing.gnc_transfer_refs r on r.transaction_guid=t.guid
 group by t.guid,t.post_date,r.kind
 ), page as (
 select *,sum(delta) over(order by posted,guid rows unbounded preceding) running
 from entries where p_before='start' or (posted,guid)<(select posted,guid from entries where guid=p_before)
 order by posted desc,guid desc limit 21
 ), shown as (select * from page order by posted desc,guid desc limit 20)
 select jsonb_build_object('items',coalesce((select jsonb_agg(jsonb_build_object(
 'transaction',guid,'posted',posted at time zone 'UTC','kind',kind,'delta',delta::text,'balance',running::text)
 order by posted desc,guid desc) from shown),'[]'),
 'next',case when (select count(*) from page)>20 then (select guid from shown order by posted,guid limit 1) end,
 'count',(select count(*)::text from entries)) into result;
 return result;
end $$;
create or replace function native_ledger.dispatch() returns trigger language plpgsql
security definer set search_path=pg_catalog,pg_temp as $$
declare tenants text[]:=array[]::text[];
begin
 -- During an incremental update, old personal callers still send arrays.
 if jsonb_typeof(new.args)='object' then
  tenants:=array(select jsonb_array_elements_text(new.args->'scope'));
  new.args:=new.args->'params';
 end if;
 if new.actor is null or new.args is null then raise insufficient_privilege; end if;
 case new.op
 when 'my_wallets' then
 select coalesce(jsonb_agg(jsonb_build_object('wallet_id',a.id,'unit',a.unit,
  'minor_scale',u.minor_scale,'available_atoms',billing.gnc_balance(a.id)::text) order by a.unit),'[]')
 into new.result from billing.accounts a join billing.credit_units u on u.unit=a.unit
 where a.owner_kind='personal' and a.owner_ref=new.actor::text;
 when 'my_journal' then
 new.result:=payment_api.credit_journal_page(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::text);
 when 'bifurcate_model_register' then
 new.result:=payment_api.bifurcate_model_register(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::text,(new.args->>3)::text,(new.args->>4)::text,(new.args->>5)::numeric,(new.args->>6)::bigint,(new.args->>7)::boolean);
 when 'bifurcate_model_read' then
 new.result:=payment_api.bifurcate_model_read(new.actor,tenants,(new.args->>0)::uuid);
 when 'bifurcate_quota_create' then
 new.result:=payment_api.bifurcate_quota_create(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::text,(new.args->>3)::numeric,(new.args->>4)::timestamptz,(new.args->>5)::timestamptz,(new.args->>6)::boolean,(new.args->>7)::bigint,(new.args->>8)::text);
 when 'bifurcate_quota_read' then
 new.result:=payment_api.bifurcate_quota_read(new.actor,tenants,(new.args->>0)::uuid);
 when 'bifurcate_measurement_record' then
 new.result:=payment_api.bifurcate_measurement_record(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::numeric,(new.args->>3)::timestamptz,(new.args->>4)::timestamptz,(new.args->>5)::text);
 when 'bifurcate_measurement_settle' then
 new.result:=payment_api.bifurcate_measurement_settle(new.actor,tenants,(new.args->>0)::uuid);
 when 'bifurcate_measurement_refund' then
 new.result:=payment_api.bifurcate_measurement_refund(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::bigint,(new.args->>2)::text);
 when 'bifurcate_quota_close' then
 new.result:=payment_api.bifurcate_quota_close(new.actor,tenants,(new.args->>0)::uuid);
 when 'bifurcate_quota_reconcile' then
 new.result:=payment_api.bifurcate_quota_reconcile(new.actor,tenants,(new.args->>0)::uuid);
 when 'billing_wallets' then
 new.result:=payment_api.billing_wallets(new.actor,tenants);
 when 'credit_wallet_ensure' then
 new.result:=payment_api.credit_wallet_ensure(new.actor,tenants,(new.args->>0)::text,(new.args->>1)::text,(new.args->>2)::text);
 when 'credit_wallet_read' then
 new.result:=payment_api.credit_wallet_read(new.actor,tenants,(new.args->>0)::uuid);
 when 'credit_reconcile' then
 new.result:=payment_api.credit_reconcile(new.actor,tenants,(new.args->>0)::uuid);
 when 'funds_pool_create' then
 new.result:=payment_api.funds_pool_create(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text);
 when 'funds_pool_read' then
 new.result:=payment_api.funds_pool_read(new.actor,tenants,(new.args->>0)::uuid);
 when 'funds_pool_deposit' then
 new.result:=payment_api.funds_pool_deposit(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::bigint,(new.args->>3)::text);
 when 'funds_pool_withdraw' then
 new.result:=payment_api.funds_pool_withdraw(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::bigint,(new.args->>3)::text);
 when 'credit_exchange_quote' then
 new.result:=payment_api.credit_exchange_quote(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::text,(new.args->>3)::bigint,(new.args->>4)::bigint,(new.args->>5)::timestamptz);
 when 'credit_exchange_execute' then
 new.result:=payment_api.credit_exchange_execute(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::uuid,(new.args->>3)::bigint,(new.args->>4)::text);
 when 'bifurcate_resource_quotas' then
 new.result:=payment_api.bifurcate_resource_quotas(tenants);
 when 'bifurcate_resource_usage' then
 declare lo timestamptz:=(new.args->>0)::timestamptz; hi timestamptz:=(new.args->>1)::timestamptz;
 begin
  if lo is null or hi is null or not isfinite(lo) or not isfinite(hi)
     or hi<=lo or hi-lo>interval '31 days' then
   raise exception 'invalid report period' using errcode='22023';
  end if;
  select jsonb_build_object('items',coalesce(jsonb_agg(to_jsonb(x) order by tenant_ref,resource_ref,meter),'[]'))
  into new.result from (
   select tenant_ref,resource_ref,meter,measurement_unit,
    sum(effective_quantity * extract(epoch from least(hi,effective_end)-greatest(lo,effective_start))
        /nullif(extract(epoch from effective_end-effective_start),0))::text quantity
   from bifurcate_metering.effective_occupancy
   where tenant_ref=any(tenants) and effective_start<hi and effective_end>lo and effective_end>effective_start
   group by tenant_ref,resource_ref,meter,measurement_unit
  ) x;
 end;
 else raise insufficient_privilege;
 end case;
 return new;
end$$;
commit;
