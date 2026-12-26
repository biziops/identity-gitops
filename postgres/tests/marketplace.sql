begin isolation level serializable;
do $$
declare wallet uuid;provider uuid;issuance uuid;rate uuid;price uuid;r jsonb;again jsonb;actor uuid:=gen_random_uuid();
begin
 insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','test-buyer','CREDITS') returning id into wallet;
 insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','test-provider','CREDITS') returning id into provider;
 insert into marketplace_test.accounts values(wallet,'test-buyer'),(provider,'test-provider');
 select id into strict issuance from billing.accounts where owner_kind='system' and owner_ref='issuance';
 perform billing.gnc_post('purchase','marketplace-fixture-fund',issuance,wallet,100);
 insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode,provider_healthy) values('test.fixed','test-provider','software','test','test.invalid','fixed',true);
 insert into billing.price_versions(service_ref,fixed_amount_minor,source_ref) values('test.fixed',11,'test-price') returning id into price;
 insert into marketplace_test.rates(numerator,denominator) values(3,2) returning id into rate;
 r:=payment_api.marketplace_test_buy(actor,array['test-buyer'],'test-buyer','once','test.fixed',wallet,provider,rate);
 again:=payment_api.marketplace_test_buy(actor,array['test-buyer'],'test-buyer','once','test.fixed',wallet,provider,rate);
 if r is distinct from again or (r->>'credits_amount')::bigint<>17 or (r->>'price_version_id')::uuid<>price then raise exception 'quote snapshot/replay failed';end if;
 begin
 perform payment_api.marketplace_test_buy(actor,array['test-buyer'],'test-buyer','once',null,wallet,provider,rate);
 raise exception 'NULL replay allowed';exception when raise_exception then if sqlerrm<>'request conflict' then raise;end if;end;
 if billing.gnc_balance(wallet)<>83 or billing.gnc_balance(provider)<>17 then raise exception 'fixed settlement balances';end if;
 if (select count(*) from billing.gnc_transfer_refs where transfer_id=(r->>'transfer_id')::uuid)<>1 then raise exception 'missing transfer';end if;
 begin
 perform payment_api.marketplace_test_buy(actor,array['foreign'],'test-buyer','forged','test.fixed',wallet,provider,rate);
 raise exception 'forged tenant allowed';exception when insufficient_privilege then null;end;
end$$;
commit;
