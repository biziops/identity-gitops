begin isolation level serializable;
insert into billing.purchase_rates(currency,credits_numerator,minor_denominator,source_ref,effective_at)
  values('CNY',1,1,'native-topup-test',now()-interval '1 second');
do $$
declare v_wallet jsonb; v_topup jsonb; v_start jsonb; v_applied jsonb; v_trade text;
begin
  v_wallet:=payment_api.billing_wallet_ensure('personal','00000000-0000-0000-0000-000000000064');
  v_topup:=payment_api.billing_topup_prepare('re8ch',(v_wallet->>'id')::uuid,
    're8ch:user:00000000-0000-0000-0000-000000000064',100,'CNY','native-topup-test-064');
  v_start:=payment_api.billing_native_topup_start((v_topup->>'orderId')::uuid,'merchant-test');
  v_trade:=v_start->>'outTradeNo';
  if v_trade not like 'BT%' or v_start->>'amountMinor'<>'100' or
    payment_api.billing_native_topup_start((v_topup->>'orderId')::uuid,'merchant-test')->>'outTradeNo'<>v_trade then
    raise exception 'native checkout is not fixed and idempotent';
  end if;
  perform payment_api.billing_native_topup_bind((v_topup->>'orderId')::uuid,
    'weixin://wxpay/bizpayurl/test');
  v_applied:=payment_api.billing_native_topup_apply('native-event-064','TRANSACTION.SUCCESS',
    'merchant-test',v_trade,v_topup->>'orderId','native-transaction-064','SUCCESS',100,'CNY',
    repeat('a',64),true);
  if v_applied->>'credited'<>'true' or v_applied->>'status'<>'succeeded' then
    raise exception 'native payment did not credit billing wallet';
  end if;
  perform payment_api.billing_native_topup_apply('native-event-064','TRANSACTION.SUCCESS',
    'merchant-test',v_trade,v_topup->>'orderId','native-transaction-064','SUCCESS',100,'CNY',
    repeat('a',64),true);
  if (select count(*) from billing.omni_transfer_refs
      where source_ref='credits-topup:'||(v_topup->>'orderId'))<>1 then
    raise exception 'native callback posted duplicate Credits';
  end if;
  begin
    perform payment_api.billing_native_topup_apply('native-event-invalid-064','TRANSACTION.SUCCESS',
      'merchant-test',v_trade,v_topup->>'orderId','native-transaction-064','SUCCESS',101,'CNY',
      repeat('b',64),true);
    raise exception 'wrong provider amount accepted';
  exception when others then
    if sqlerrm='wrong provider amount accepted' then raise; end if;
  end;
end $$;
rollback;
