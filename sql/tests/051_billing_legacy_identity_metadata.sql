begin;
do $$
declare v_issuance uuid:='11111111-1111-4111-8111-111111111111';
  v_wallet uuid:='22222222-2222-4222-8222-222222222222';
  v_topup uuid:='33333333-3333-4333-8333-333333333333';
  v_payment uuid:='44444444-4444-4444-8444-444444444444';
  v_rate uuid:='55555555-5555-4555-8555-555555555555';
  v_tx uuid:='66666666-6666-4666-8666-666666666666';
  v_reversal uuid:='77777777-7777-4777-8777-777777777777';
  v_price uuid:='88888888-8888-4888-8888-888888888888';
  v_quote uuid:='99999999-9999-4999-8999-999999999999';
  v_at timestamptz:='2024-04-05 06:07:08+00';
  v_hash bytea; v_reversal_hash bytea; v_record jsonb; v_account uuid; v_result jsonb;
begin
  perform billing.map_legacy_wallet('identity',v_issuance,'system','issuance',-100);
  v_account:=billing.map_legacy_wallet('identity',v_wallet,'personal',
    '00000000-0000-0000-0000-000000000001',100);
  insert into payment.payments(id,tenant_id,business_reference,payer_subject,amount_minor,currency,
    status,idempotency_key,created_at,updated_at)
  values(v_payment,'re8ch','credits:'||v_topup::text,
    're8ch:user:00000000-0000-0000-0000-000000000001',100,'CNY','succeeded',
    'legacy-payment-idem',v_at,v_at);
  v_hash:=public.digest('re8ch.credits.v1|'||v_tx::text||'|topup|'||v_topup::text||'|'||
    v_issuance::text||'|'||v_wallet::text||'|100|','sha256');
  perform billing.import_legacy_transfer('identity',v_tx,'topup',v_topup::text,
    v_issuance,v_wallet,100,1,null,v_hash,v_payment,v_at);
  v_record:=jsonb_build_object('id',v_rate,'currency','CNY','credits_numerator',1,
    'minor_denominator',1,'source_ref','legacy','effective_at',v_at,'published_at',v_at);
  perform billing.import_legacy_identity_record('purchase_rate',v_record);
  if billing.import_legacy_identity_record('purchase_rate',v_record)<>v_rate::text then
    raise exception 'rate replay failed'; end if;
  v_record:=jsonb_build_object('id',v_topup,'wallet_id',v_wallet,
    'payer_id','00000000-0000-0000-0000-000000000001','amount_minor',100,
    'currency','CNY','rate_id',v_rate,'credits_amount',100,
    'idempotency_key','legacy-topup-idem','payment_id',v_payment,
    'credited_at',v_at,'created_at',v_at);
  perform billing.import_legacy_identity_record('topup',v_record);
  if billing.import_legacy_identity_record('topup',v_record)<>'33333333-3333-4333-8333-333333333333' then
    raise exception 'topup replay failed'; end if;
  if (select balance from billing.accounts where id=v_account)<>100 then
    raise exception 'metadata import double-posted credits'; end if;
  begin
    perform billing.import_legacy_identity_record('topup',v_record,'wrong-tenant');
    raise exception 'wrong topup tenant accepted';
  exception when others then
    if sqlerrm='wrong topup tenant accepted' then raise; end if;
  end;
  begin
    perform billing.import_legacy_identity_record('topup',v_record||'{"credits_amount":101}'::jsonb);
    raise exception 'changed topup accepted';
  exception when others then
    if sqlerrm='changed topup accepted' then raise; end if;
  end;
  begin
    perform billing.import_legacy_identity_record('topup',v_record-'payment_id');
    raise exception 'credited unbound topup accepted';
  exception when others then
    if sqlerrm='credited unbound topup accepted' then raise; end if;
  end;
  alter table payment.refunds disable trigger billing_refund_succeeded;
  insert into payment.refunds(payment_id,amount_minor,status,idempotency_key)
    values(v_payment,100,'succeeded','legacy-refund-1');
  alter table payment.refunds enable trigger billing_refund_succeeded;
  v_reversal_hash:=public.digest('re8ch.credits.v1|'||v_reversal::text||
    '|reversal|legacy-refund-1|'||v_wallet::text||'|'||v_issuance::text||
    '|100|'||encode(v_hash,'hex'),'sha256');
  perform billing.import_legacy_transfer('identity',v_reversal,'reversal','legacy-refund-1',
    v_wallet,v_issuance,100,2,v_hash,v_reversal_hash,v_payment,v_at);
  v_record:=jsonb_build_object('refund_ref','legacy-refund-1','topup_id',v_topup,
    'amount_minor',100,'credits_reversed',100,'created_at',v_at);
  perform billing.import_legacy_identity_record('refund',v_record);
  if billing.import_legacy_identity_record('refund',v_record)<>'legacy-refund-1' then
    raise exception 'refund replay failed'; end if;
  v_record:=jsonb_build_object('id',v_price,'service_ref','probe-service',
    'credits_amount',5,'source_ref','legacy','effective_at',v_at,'published_at',v_at);
  perform billing.import_legacy_identity_record('service_price',v_record);
  v_record:=jsonb_build_object('id',v_quote,'wallet_id',v_wallet,'service_ref','probe-service',
    'kind','standard','price_id',v_price,'scope_hash',repeat('a',64),
    'adjustment_reason',null,'credits_amount',5,'expires_at',v_at+interval '1 day',
    'accepted_at',null,'created_at',v_at);
  perform billing.import_legacy_identity_record('quote',v_record);
  if billing.import_legacy_identity_record('quote',v_record)<>v_quote::text then
    raise exception 'quote replay failed'; end if;
  v_record:=jsonb_build_object('id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'wallet_id',v_wallet,'payer_id','00000000-0000-0000-0000-000000000001',
    'amount_minor',10,'currency','CNY','rate_id',v_rate,'credits_amount',10,
    'idempotency_key','legacy-pending-idem','payment_id',null,
    'credited_at',null,'created_at',v_at);
  perform billing.import_legacy_identity_record('topup',v_record,'re8ch');
  if (select count(*) from billing.topups where payment_id is null and credited_at is null)<>1 then
    raise exception 'pending unbound topup not imported'; end if;
  v_result:=billing.verify_legacy_identity_metadata();
  if (v_result->>'topups')::bigint<>2 or (v_result->>'refunds')::bigint<>1
    or (v_result->>'purchase_rates')::bigint<>1 or (v_result->>'service_prices')::bigint<>1
    or (v_result->>'quotes')::bigint<>1 or
    (v_result->>'credited_topups_without_posting')::bigint<>0 or
    (v_result->>'succeeded_credit_payments_without_topup')::bigint<>0 or
    (v_result->>'topup_payment_mismatches')::bigint<>0 or
    (v_result->>'refund_payment_mismatches')::bigint<>0 or
    (v_result->>'refund_overdraw')::bigint<>0 or
    (v_result->>'refund_credit_mismatches')::bigint<>0 or
    (v_result->>'refund_posting_mismatches')::bigint<>0 or
    (v_result->>'accepted_quotes_without_spend')::bigint<>0 then
    raise exception 'legacy metadata verification failed: %',v_result; end if;
end $$;
rollback;
