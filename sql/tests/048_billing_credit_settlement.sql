begin;
do $$ begin
  if payment_api.billing_ready()->>'ok'<>'true' then raise exception 'billing not ready'; end if;
end $$;
insert into billing.purchase_rates(currency,credits_numerator,minor_denominator,source_ref,effective_at)
  values('CNY',1,1,'test-rate',now()-interval '1 day');
do $$
declare v_wallet jsonb; v_topup jsonb; v_payment uuid; v_account uuid; v_orphan uuid;
begin
  v_wallet:=payment_api.billing_wallet_ensure('personal','00000000-0000-0000-0000-000000000001');
  v_account:=(v_wallet->>'id')::uuid;
  v_topup:=payment_api.billing_topup_prepare('re8ch',v_account,
    're8ch:user:00000000-0000-0000-0000-000000000001',100,'CNY','billing-test-1');
  if payment_api.billing_topup_prepare('re8ch',v_account,
    're8ch:user:00000000-0000-0000-0000-000000000001',100,'CNY','billing-test-1')->>'orderId'
      <>v_topup->>'orderId' then raise exception 'topup prepare not idempotent'; end if;
  insert into payment.payments(tenant_id,business_reference,payer_subject,amount_minor,currency,idempotency_key)
    values('re8ch','credits:'||(v_topup->>'orderId'),
      're8ch:user:00000000-0000-0000-0000-000000000001',100,'CNY','payment-test-1')
    returning id into v_payment;
  perform payment_api.billing_topup_bind((v_topup->>'orderId')::uuid,v_payment);
  insert into payment.payment_attempts(payment_id,attempt_no,connector,payment_scene,merchant_scope,orchestrator_id)
    values(v_payment,1,'wechatpay','credits_topup','re8ch','orchestrator-test-1');
  perform payment_api.payment_apply_webhook('orchestrator-test-1','event-test-1','succeeded',
    'payment_succeeded',now(),jsonb_build_object('payment_id','orchestrator-test-1',
      'amount',100,'currency','CNY'),repeat('a',64),true);
  update payment.payments set status='succeeded' where id=v_payment;
  if (select balance from billing.accounts where id=v_account)<>100 then
    raise exception 'payment was not credited exactly once'; end if;
  perform payment_api.refund_apply_webhook('orchestrator-test-1','refund-test-1',
    'refund-event-1',40,'CNY','succeeded',repeat('b',64),true);
  if (select balance from billing.accounts where id=v_account)<>60 then
    raise exception 'partial refund not reversed'; end if;
  perform payment_api.refund_apply_webhook('orchestrator-test-1','refund-test-2',
    'refund-event-2',60,'CNY','succeeded',repeat('c',64),true);
  if (select balance from billing.accounts where id=v_account)<>0 then
    raise exception 'full refund not reversed'; end if;
  if (select count(*) from billing.transactions where source_ref like 'credits-%')<>3
    or (select coalesce(sum(amount),0) from billing.entries)<>0 then
    raise exception 'unbalanced or duplicate topup journal'; end if;
  if exists(select 1 from billing.accounts a where a.balance is distinct from
    (select coalesce(sum(e.amount),0) from billing.entries e where e.account_id=a.id)) then
    raise exception 'topup balance diverged from journal'; end if;
  begin
    insert into payment.refunds(payment_id,amount_minor,status,idempotency_key)
      values(v_payment,1,'succeeded','refund-test-3');
    raise exception 'excess refund accepted';
  exception when others then
    if sqlerrm='excess refund accepted' then raise; end if;
  end;
  insert into payment.payments(tenant_id,business_reference,payer_subject,amount_minor,currency,idempotency_key)
    values('re8ch','credits:99999999-9999-4999-8999-999999999999',
      're8ch:user:00000000-0000-0000-0000-000000000001',100,'CNY','orphan-payment-test')
    returning id into v_orphan;
  insert into payment.payment_attempts(payment_id,attempt_no,connector,payment_scene,merchant_scope,orchestrator_id)
    values(v_orphan,1,'wechatpay','credits_topup','re8ch','orchestrator-orphan');
  begin
    perform payment_api.payment_apply_webhook('orchestrator-orphan','orphan-event','succeeded',
      'payment_succeeded',now(),jsonb_build_object('payment_id','orchestrator-orphan',
        'amount',100,'currency','CNY'),repeat('d',64),true);
    raise exception 'unbound payment credited';
  exception when others then
    if sqlerrm='unbound payment credited' then raise; end if;
  end;
  if (select status from payment.payments where id=v_orphan)<>'requires_action' then
    raise exception 'unbound payment status was committed';
  end if;
end $$;
rollback;
