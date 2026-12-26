-- Native WeChat checkout for the existing billing Credits wallet.
-- The verified callback updates payment.payments in the same transaction as
-- billing.post_paid_topup(), so the existing ledger remains authoritative.
begin;

create or replace function payment_api.billing_native_topup_start(p_topup uuid,p_merchant_id text)
returns jsonb language plpgsql security definer
set search_path=payment,billing,pg_catalog,pg_temp as $$
declare v_topup billing.topups; v_payment payment.payments; v_attempt payment.payment_attempts;
  v_trade_no text;
begin
  if nullif(trim(p_merchant_id),'') is null then raise exception 'merchant missing'; end if;
  select * into v_topup from billing.topups where id=p_topup for update;
  if not found or v_topup.currency<>'CNY' or v_topup.amount_minor>2147483647 then
    raise exception 'native topup unavailable';
  end if;
  if v_topup.payment_id is null then
    insert into payment.payments(tenant_id,business_reference,payer_subject,amount_minor,currency,idempotency_key,expires_at)
      values(v_topup.tenant_id,'credits:'||v_topup.id::text,v_topup.payer_subject,v_topup.amount_minor,
        'CNY','native:'||v_topup.id::text,now()+interval '15 minutes')
      returning * into v_payment;
    update billing.topups set payment_id=v_payment.id where id=v_topup.id;
  else
    select * into v_payment from payment.payments where id=v_topup.payment_id for update;
    if not found or v_payment.tenant_id<>v_topup.tenant_id or
      v_payment.business_reference<>'credits:'||v_topup.id::text or
      v_payment.payer_subject<>v_topup.payer_subject or v_payment.amount_minor<>v_topup.amount_minor or
      v_payment.currency<>'CNY' then raise exception 'topup payment mismatch'; end if;
  end if;
  select * into v_attempt from payment.payment_attempts where payment_id=v_payment.id
    and orchestrator='wechat_native' order by attempt_no desc limit 1;
  if not found and v_payment.status<>'succeeded' then
    if exists(select 1 from payment.payment_attempts where payment_id=v_payment.id
      and orchestrator<>'wechat_native' and orchestrator_id is not null) then
      raise exception 'another provider already owns this payment';
    end if;
    v_trade_no:='BT'||upper(left(replace(v_topup.id::text,'-',''),30));
    update payment.payments set expires_at=now()+interval '15 minutes' where id=v_payment.id returning * into v_payment;
    insert into payment.payment_attempts(payment_id,attempt_no,orchestrator,connector,payment_scene,
      merchant_scope,orchestrator_id)
      values(v_payment.id,coalesce((select max(attempt_no)+1 from payment.payment_attempts where payment_id=v_payment.id),1),
        'wechat_native','wechatpay','credits_topup',p_merchant_id,v_trade_no)
      returning * into v_attempt;
  end if;
  if v_attempt.id is not null and v_attempt.merchant_scope<>p_merchant_id then
    raise exception 'merchant changed for topup';
  end if;
  return jsonb_build_object('orderId',v_topup.id,'paymentId',v_payment.id,'status',v_payment.status,
    'amountMinor',v_topup.amount_minor,'currency','CNY','credits',v_topup.credits_amount,
    'outTradeNo',v_attempt.orchestrator_id,'expiresAt',v_payment.expires_at,
    'client_action',coalesce(v_attempt.client_action,'{}'::jsonb));
end $$;

create or replace function payment_api.billing_native_topup_bind(p_topup uuid,p_code_url text)
returns jsonb language plpgsql security definer set search_path=payment,billing,pg_catalog,pg_temp as $$
declare v_topup billing.topups; v_payment payment.payments; v_attempt payment.payment_attempts;
begin
  if p_code_url not like 'weixin://wxpay/bizpayurl/%' then raise exception 'invalid payment QR'; end if;
  select * into strict v_topup from billing.topups where id=p_topup for update;
  select * into strict v_payment from payment.payments where id=v_topup.payment_id for update;
  select * into strict v_attempt from payment.payment_attempts where payment_id=v_payment.id
    and orchestrator='wechat_native' for update;
  if v_payment.status<>'requires_action' or v_payment.expires_at<=now() then
    raise exception 'topup no longer payable';
  end if;
  if v_attempt.client_action<>'{}'::jsonb and v_attempt.client_action->>'code_url'<>p_code_url then
    raise exception 'payment QR conflict';
  end if;
  update payment.payment_attempts set client_action=jsonb_build_object('code_url',p_code_url),updated_at=now()
    where id=v_attempt.id;
  return jsonb_build_object('orderId',v_topup.id,'paymentId',v_payment.id,'status',v_payment.status,
    'amountMinor',v_topup.amount_minor,'currency','CNY','credits',v_topup.credits_amount,
    'client_action',jsonb_build_object('code_url',p_code_url));
end $$;

create or replace function payment_api.billing_native_topup_apply(
  p_event_id text,p_event_type text,p_merchant_id text,p_out_trade_no text,p_attach text,
  p_transaction_id text,p_trade_state text,p_amount_minor bigint,p_currency text,
  p_raw_sha256 text,p_signature_verified boolean)
returns jsonb language plpgsql security definer
set search_path=payment,billing,pg_catalog,pg_temp
set default_transaction_isolation='serializable' as $$
declare v_attempt payment.payment_attempts; v_payment payment.payments; v_topup billing.topups;
  v_event payment.payment_events;
begin
  if not p_signature_verified or nullif(p_event_id,'') is null or p_raw_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'unverified provider event';
  end if;
  select * into strict v_attempt from payment.payment_attempts where orchestrator='wechat_native'
    and orchestrator_id=p_out_trade_no and merchant_scope=p_merchant_id for update;
  select * into strict v_payment from payment.payments where id=v_attempt.payment_id for update;
  select * into strict v_topup from billing.topups where payment_id=v_payment.id for update;
  if p_attach<>v_topup.id::text or v_payment.business_reference<>'credits:'||v_topup.id::text or
    v_payment.amount_minor<>p_amount_minor or v_topup.amount_minor<>p_amount_minor or
    v_payment.currency<>'CNY' or p_currency<>'CNY' or
    (p_trade_state='SUCCESS' and (p_event_type not in ('TRANSACTION.SUCCESS','QUERY.SUCCESS')
      or nullif(p_transaction_id,'') is null)) then raise exception 'provider payment mismatch'; end if;
  if v_attempt.provider_trade_no is not null and v_attempt.provider_trade_no<>p_transaction_id
    and p_trade_state='SUCCESS' then raise exception 'provider transaction conflict'; end if;
  select * into v_event from payment.payment_events where source='wechat_native'
    and merchant_scope=p_merchant_id and source_event_id=p_event_id;
  if found and (v_event.payment_id<>v_payment.id or v_event.raw_payload_hash<>decode(p_raw_sha256,'hex')) then
    raise exception 'provider event replay mismatch';
  end if;
  v_event:=payment.append_event(v_payment.id,v_attempt.id,'wechat_native',p_merchant_id,p_event_id,
    p_event_type,now(),jsonb_build_object('out_trade_no',p_out_trade_no,'transaction_id',p_transaction_id,
      'trade_state',p_trade_state,'amount_minor',p_amount_minor,'currency','CNY'),p_raw_sha256,null,true);
  if p_trade_state='SUCCESS' and v_payment.status<>'succeeded' then
    update payment.payment_attempts set status='succeeded',provider_trade_no=p_transaction_id,
      provider_updated_at=now(),updated_at=now() where id=v_attempt.id;
    update payment.payments set status='succeeded',version=version+1,updated_at=now()
      where id=v_payment.id returning * into v_payment;
    insert into payment.outbox_events(tenant_id,payment_id,business_reference,event_type,payload)
      values(v_payment.tenant_id,v_payment.id,v_payment.business_reference,'payment.succeeded',
        jsonb_build_object('payment_id',v_payment.id,'status','succeeded','amount_minor',v_payment.amount_minor,
          'currency','CNY','merchant_scope',p_merchant_id)) on conflict do nothing;
  elsif p_trade_state in ('CLOSED','REVOKED','PAYERROR') and v_payment.status='requires_action' then
    update payment.payment_attempts set status='cancelled',provider_updated_at=now(),updated_at=now()
      where id=v_attempt.id;
    update payment.payments set status='cancelled',version=version+1,updated_at=now()
      where id=v_payment.id returning * into v_payment;
  end if;
  select * into v_topup from billing.topups where id=v_topup.id;
  return jsonb_build_object('orderId',v_topup.id,'paymentId',v_payment.id,'status',v_payment.status,
    'credited',v_topup.credited_at is not null,'eventSequence',v_event.sequence_no);
end $$;

revoke all on function payment_api.billing_native_topup_start(uuid,text),
  payment_api.billing_native_topup_bind(uuid,text),
  payment_api.billing_native_topup_apply(text,text,text,text,text,text,text,bigint,text,text,boolean) from public;
grant execute on function payment_api.billing_native_topup_start(uuid,text),
  payment_api.billing_native_topup_bind(uuid,text),
  payment_api.billing_native_topup_apply(text,text,text,text,text,text,text,bigint,text,text,boolean) to payment_app_rw;
notify pgrst,'reload schema';
commit;
