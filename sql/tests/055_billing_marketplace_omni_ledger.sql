begin transaction isolation level serializable;

do $$
declare v_actor uuid:='00000000-0000-4000-8000-000000000055'; v_wallet uuid;
  v_issuance uuid; v_service jsonb; v_quote jsonb; v_event jsonb; v_result jsonb; v_price uuid;
begin
  select (payment_api.billing_wallet_ensure('personal',v_actor::text)->>'id')::uuid into v_wallet;
  insert into billing.accounts(owner_kind,owner_ref) values('system','issuance')
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into v_issuance from billing.accounts where owner_kind='system' and owner_ref='issuance';
  perform billing.post_transfer('purchase','test:topup',v_issuance,v_wallet,1000,true);
  if billing.omni_balance(v_wallet)<>1000 then raise exception 'OmniLedger topup balance mismatch'; end if;
  perform billing.post_transfer('purchase','test:topup',v_issuance,v_wallet,1000,true);
  if (select count(*) from billing.omni_transfer_refs where source_ref='test:topup')<>1 then
    raise exception 'OmniLedger idempotency failed';
  end if;

  v_service:=payment_api.billing_service_register(v_actor,array['org-test'],'org-test',
    'org-test/example','Example','','service:example','fixed_and_metered');
  perform payment_api.billing_service_publish_price(v_actor,array['org-test'],'org-test/example',10,
    '[{"meter_code":"request","display_unit":"request","bundle_quantity":"1","amount_minor":10}]'::jsonb,
    'test-price',false);
  update billing.services set provider_healthy=true where service_ref='org-test/example';
  v_quote:=payment_api.billing_service_quote_reserve(v_wallet,v_actor,array['org-test'],
    'org-test/example',repeat('a',64),now()+interval '10 minutes');
  perform payment_api.billing_service_quote_finish_internal((v_quote->>'id')::uuid,true);
  if billing.omni_balance(v_wallet)<>990 then raise exception 'fixed quote settlement mismatch'; end if;

  insert into billing.purchase_rates(currency,credits_numerator,minor_denominator,source_ref,effective_at)
    values('CNY',1,1,'test-past-rate',date_trunc('hour',now())-interval '3 hours');
  insert into billing.price_versions(service_ref,source_ref,effective_at)
    values('org-test/example','test-past-price',date_trunc('hour',now())-interval '3 hours') returning id into v_price;
  insert into billing.price_components values(v_price,'request','request',1,10);
  v_event:=payment_api.billing_usage_record('test:usage','org-test/example',v_wallet,'request',2,
    date_trunc('hour',now())-interval '2 hours',date_trunc('hour',now())-interval '1 hour',
    repeat('b',64),'platform_gateway');
  v_result:=payment_api.billing_usage_settle_hour(date_trunc('hour',now()),100);
  if (v_result->>'settled')::integer<>1 or billing.omni_balance(v_wallet)<>970 then
    raise exception 'hourly usage settlement mismatch: %',v_result;
  end if;
  if (payment_api.billing_services_list(v_actor,array['org-test'])->'items') is null then
    raise exception 'service catalog missing';
  end if;
end $$;

rollback;
