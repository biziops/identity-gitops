begin transaction isolation level serializable;

do $$
declare actor uuid:='00000000-0000-4000-8000-000000000059'; wallet uuid; issuance uuid;
  service jsonb; quote jsonb; provider_wallet uuid; summary jsonb; cycle_rejected boolean:=false;
begin
  if exists(select from billing.accounts where owner_ref in ('hc-market-buyer','hc-market-seller')) then raise exception 'fixture collision'; end if;
  select (payment_api.billing_wallet_ensure('organization','hc-market-buyer')->>'id')::uuid into wallet;
  insert into billing.accounts(owner_kind,owner_ref) values('system','issuance') on conflict do nothing;
  select id into strict issuance from billing.accounts where unit='CREDITS' and owner_kind='system' and owner_ref='issuance';
  perform billing.gnc_post('purchase','hotcheck:market:topup',issuance,wallet,1000);

  service:=payment_api.billing_service_register(actor,array['hc-market-seller'],'hc-market-seller',
    'hc-market-seller/catalog-test','Catalog test','','bifurcate:service/test','fixed');
  perform payment_api.billing_service_publish_price(actor,array['hc-market-seller'],
    'hc-market-seller/catalog-test',100,'[]','hotcheck:market:price',false);
  perform payment_api.billing_service_resource_put(actor,array['hc-market-seller'],
    'hc-market-seller/catalog-test','bifurcate','bifurcate://hc-market-seller/service/test','custom.compute.v1');
  update billing.services set provider_healthy=true,lifecycle='published' where service_ref='hc-market-seller/catalog-test';
  for i in 1..2 loop
  insert into native_ledger.market(actor,tenant,op,args)
 values(actor,'hc-market-buyer','reserve',jsonb_build_array(wallet,'hc-market-seller/catalog-test',repeat('a',64),now()+interval '10 minutes','hc-market-order')) returning result into quote;
 end loop;
 if (select count(*) from billing.service_quotes where account_id=wallet)<>1 then raise exception 'duplicate order'; end if;
 for i in 1..2 loop
 insert into native_ledger.market(actor,tenant,op,args)
 values(actor,'hc-market-buyer','confirm',jsonb_build_array(quote->>'id')) returning result into summary;
 end loop;
 insert into native_ledger.market(actor,tenant,op,args)
 values(actor,'hc-market-buyer','subscriptions','[]') returning result into summary;
 if jsonb_array_length(summary->'items') is distinct from 1 or jsonb_array_length(summary#>'{items,0,entitlements}') is distinct from 1 then raise exception 'missing subscription';end if;
end$$;
select 'purchase-subscription-pass';
rollback;
