begin transaction isolation level serializable;

do $$
declare actor uuid:='00000000-0000-4000-8000-000000000060'; started jsonb; fulfilled jsonb;
  v_order_id uuid; v_subscription_id uuid; v_entitlement_id uuid;
begin
  perform payment_api.billing_service_publish_price(actor,array['re8ch'],
    'fast-inference-starter',100,'[]','test:060:price',false);
  update billing.service_resources set healthy=true,verified_at=now()
    where service_ref='fast-inference-starter';
  perform payment_api.billing_service_publish(actor,array['re8ch'],'fast-inference-starter','published');

  started:=commerce_api.service_order_start(actor,'re8ch','fast-inference-starter','test-060-order','merchant-060');
  v_order_id:=(started->>'order_id')::uuid;
  if (started->>'amount_minor')::bigint<>100 or started->>'consumer_tenant_ref'<>'re8ch' then
    raise exception 'service order did not freeze price and tenant'; end if;
  update commerce.orders set status='paid',paid_at=now() where id=v_order_id;
  fulfilled:=billing.fulfill_paid_service_order(v_order_id);
  v_subscription_id:=(fulfilled->>'subscription_id')::uuid;
  v_entitlement_id:=(fulfilled->>'entitlement_id')::uuid;
  if v_subscription_id is null or v_entitlement_id is null then raise exception 'paid service was not fulfilled'; end if;
  if not exists(select 1 from billing.entitlement_fulfillment_outbox
      where entitlement_id=v_entitlement_id and operation='provision' and status='pending') then
    raise exception 'entitlement provisioning was not queued'; end if;
  if (billing.fulfill_paid_service_order(v_order_id)->>'subscription_id')::uuid<>v_subscription_id then
    raise exception 'service fulfillment is not idempotent'; end if;
  if jsonb_array_length(billing.entitlement_fulfillment_claim(1)->'items')<>1 then
    raise exception 'provisioning work was not claimable'; end if;
  perform billing.entitlement_fulfillment_complete(v_entitlement_id,true);
  perform commerce.refund_apply(v_order_id,'refund-060',100);
  if not exists(select 1 from billing.entitlement_fulfillment_outbox where entitlement_id=v_entitlement_id
      and operation='revoke' and status='pending') then raise exception 'refund did not queue revocation'; end if;
  if exists(select 1 from billing.entitlements where id=v_entitlement_id and status='active') then
    raise exception 'refund left entitlement active'; end if;
end $$;

rollback;
