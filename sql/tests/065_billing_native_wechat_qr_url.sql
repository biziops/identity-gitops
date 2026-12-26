begin;
insert into billing.purchase_rates(currency,credits_numerator,minor_denominator,source_ref,effective_at)
  values('CNY',1,1,'native-qr-test',now()-interval '1 second');
do $$
declare v_wallet jsonb; v_topup jsonb; v_bound jsonb;
begin
  v_wallet:=payment_api.billing_wallet_ensure('personal','00000000-0000-0000-0000-000000000065');
  v_topup:=payment_api.billing_topup_prepare('re8ch',(v_wallet->>'id')::uuid,
    're8ch:user:00000000-0000-0000-0000-000000000065',100,'CNY','native-qr-test-065');
  perform payment_api.billing_native_topup_start((v_topup->>'orderId')::uuid,'merchant-test');
  v_bound:=payment_api.billing_native_topup_bind((v_topup->>'orderId')::uuid,
    'weixin://wxpay/bizpayurl?pr=NativeTest');
  if v_bound->'client_action'->>'code_url'<>'weixin://wxpay/bizpayurl?pr=NativeTest' then
    raise exception 'query form QR was not persisted';
  end if;
  begin
    perform payment_api.billing_native_topup_bind((v_topup->>'orderId')::uuid,
      'https://example.com/redirect');
    raise exception 'external QR was accepted';
  exception when others then
    if sqlerrm='external QR was accepted' then raise; end if;
  end;
end $$;
rollback;
