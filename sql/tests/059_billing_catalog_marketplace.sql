begin transaction isolation level serializable;

do $$
declare actor uuid:='00000000-0000-4000-8000-000000000059'; wallet uuid; issuance uuid;
  service jsonb; quote jsonb; provider_wallet uuid; summary jsonb; cycle_rejected boolean:=false;
begin
  select (payment_api.billing_wallet_ensure('organization','buyer-org')->>'id')::uuid into wallet;
  insert into billing.accounts(owner_kind,owner_ref) values('system','issuance') on conflict do nothing;
  select id into issuance from billing.accounts where owner_kind='system' and owner_ref='issuance';
  perform billing.omni_post('purchase','test:059:topup',issuance,wallet,1000);

  service:=payment_api.billing_service_register(actor,array['seller-org'],'seller-org',
    'seller-org/catalog-test','Catalog test','','bifurcate:service/test','fixed');
  perform payment_api.billing_service_publish_price(actor,array['seller-org'],
    'seller-org/catalog-test',100,'[]','test:059:price',false);
  perform payment_api.billing_service_resource_put(actor,array['seller-org'],
    'seller-org/catalog-test','bifurcate','bifurcate://seller-org/service/test','custom.compute.v1');
  update billing.services set provider_healthy=true where service_ref='seller-org/catalog-test';
  quote:=payment_api.billing_service_quote_reserve(wallet,actor,array['buyer-org'],
    'seller-org/catalog-test',repeat('a',64),now()+interval '10 minutes');
  perform payment_api.billing_service_quote_finish_internal((quote->>'id')::uuid,true);
  -- Delivery retries must not debit or allocate a second time.
  perform payment_api.billing_service_quote_finish_internal((quote->>'id')::uuid,true);
  select id into provider_wallet from billing.accounts where owner_kind='organization' and owner_ref='seller-org';
  if billing.omni_balance(wallet)<>900 or billing.omni_balance(provider_wallet)<>100 then
    raise exception 'organization revenue split mismatch'; end if;
  if not exists(select 1 from billing.revenue_allocations where
      source_ref='quote-settle:'||(quote->>'id')||':0' and tenant_ref='seller-org' and credits_amount=100) then
    raise exception 'provider allocation missing'; end if;
  if (select count(*) from billing.revenue_allocations where
      source_ref='quote-settle:'||(quote->>'id')||':0' and recipient_kind='provider')<>1 then
    raise exception 'replayed quote duplicated provider allocation'; end if;
  if exists(select 1 from billing.revenue_allocations r where
      r.source_ref='quote-settle:'||(quote->>'id')||':0'
      and (r.transfer_id is null or r.status<>'settled')) then
    raise exception 'settlement missing traceable transfer'; end if;

  perform payment_api.billing_service_register(actor,array['seller-org'],'seller-org',
    'seller-org/dependency','Dependency','','bifurcate:dependency','fixed');
  perform payment_api.billing_service_dependency_put(actor,array['seller-org'],
    'seller-org/catalog-test','seller-org/dependency','requires');
  begin
    perform payment_api.billing_service_dependency_put(actor,array['seller-org'],
      'seller-org/dependency','seller-org/catalog-test','requires');
  exception when others then cycle_rejected:=true; end;
  if not cycle_rejected then raise exception 'dependency cycle accepted'; end if;

  summary:=payment_api.billing_catalog_summary(actor,array['buyer-org'],'buyer-org');
  if (summary->>'subscriptions')::integer<>1 then raise exception 'catalog summary missing subscription'; end if;
end $$;

rollback;
