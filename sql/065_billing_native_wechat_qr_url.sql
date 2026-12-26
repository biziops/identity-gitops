-- WeChat Native code_url is not a fixed path shape. The live API returns
-- weixin://wxpay/bizpayurl?pr=..., while older examples include /up?pr=....
begin;

create or replace function payment_api.billing_native_topup_bind(p_topup uuid,p_code_url text)
returns jsonb language plpgsql security definer set search_path=payment,billing,pg_catalog,pg_temp as $$
declare v_topup billing.topups; v_payment payment.payments; v_attempt payment.payment_attempts;
begin
  if p_code_url is null or length(p_code_url)>2048 or
    p_code_url !~ '^weixin://wxpay/bizpayurl([/?])[^[:space:]]+$' then
    raise exception 'invalid payment QR';
  end if;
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

revoke all on function payment_api.billing_native_topup_bind(uuid,text) from public;
grant execute on function payment_api.billing_native_topup_bind(uuid,text) to payment_app_rw;
notify pgrst,'reload schema';
commit;
