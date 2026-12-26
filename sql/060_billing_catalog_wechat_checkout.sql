-- One-step WeChat checkout for a fixed-price Catalog service.
-- The order freezes the complete billable dependency graph. Provider access is
-- provisioned asynchronously from the durable entitlement created here.
begin transaction isolation level serializable;

alter table commerce.order_items alter column price_id drop not null;
alter table commerce.order_items add column if not exists catalog_price_version_id uuid references billing.price_versions(id);
alter table commerce.order_items add column if not exists service_ref text references billing.services(service_ref);
alter table commerce.order_items add constraint order_items_product_source_check check (
  (price_id is not null and catalog_price_version_id is null and service_ref is null)
  or (price_id is null and catalog_price_version_id is not null and service_ref is not null)
);

create table commerce.service_order_fulfillments (
  order_id uuid primary key references commerce.orders(id),
  consumer_tenant_ref text not null check (consumer_tenant_ref ~ '^[a-z0-9](?:[-a-z0-9]*[a-z0-9])?$'),
  service_ref text not null references billing.services(service_ref),
  price_version_id uuid not null references billing.price_versions(id),
  rate_id uuid not null references billing.purchase_rates(id),
  amount_minor bigint not null check (amount_minor>0),
  credits_amount bigint not null check (credits_amount>0),
  price_snapshot jsonb not null check (jsonb_typeof(price_snapshot)='array' and jsonb_array_length(price_snapshot)>0),
  status text not null default 'awaiting_payment' check (status in ('awaiting_payment','fulfilled','revoked')),
  quote_id uuid unique references billing.service_quotes(id),
  subscription_id uuid unique references billing.subscriptions(id),
  entitlement_id uuid unique references billing.entitlements(id),
  fulfilled_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default now()
);

create table billing.entitlement_fulfillment_outbox (
  entitlement_id uuid primary key references billing.entitlements(id),
  service_ref text not null references billing.services(service_ref),
  consumer_tenant_ref text not null,
  operation text not null check (operation in ('provision','revoke')),
  status text not null default 'pending' check (status in ('pending','processing','succeeded','failed')),
  attempt_count integer not null default 0 check (attempt_count>=0),
  next_attempt_at timestamptz not null default now(),
  last_error text,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Standard Catalog declaration. It remains paused and unpriced until a
-- pricing administrator publishes a CNY price and the LiteLLM resource probe
-- marks the provider healthy.
insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,description,endpoint_ref,
  pricing_mode,lifecycle,provider_healthy,created_by)
values('fast-inference-starter','re8ch','software','Fast Inference Starter',
  'Managed fast inference through the RE8CH gateway; no upstream API key is resold.',
  'litellm:model/fast-inference','fixed','paused',false,null)
on conflict(service_ref) do nothing;
insert into billing.service_resources(service_ref,provider_kind,provider_ref,resource_class)
values('fast-inference-starter','bifurcate','bifurcate://re8ch/ai-model-gateway/fast-inference','ai.model-gateway.v1')
on conflict(provider_kind,provider_ref) do nothing;

create or replace function billing.entitlement_fulfillment_claim(p_limit integer default 25)
returns jsonb language plpgsql security definer
set search_path=billing,pg_catalog,pg_temp as $$
declare v_items jsonb;
begin
  if p_limit not between 1 and 100 then raise exception 'invalid claim limit'; end if;
  with claimed as (
    select entitlement_id from billing.entitlement_fulfillment_outbox
    where status in ('pending','failed') and next_attempt_at<=now()
    order by next_attempt_at,created_at for update skip locked limit p_limit
  ), updated as (
    update billing.entitlement_fulfillment_outbox o set status='processing',attempt_count=attempt_count+1,
      updated_at=now(),last_error=null from claimed c where o.entitlement_id=c.entitlement_id
    returning o.*
  ) select coalesce(jsonb_agg(to_jsonb(updated) order by created_at),'[]'::jsonb) into v_items from updated;
  return jsonb_build_object('items',v_items);
end $$;

create or replace function billing.entitlement_fulfillment_complete(
  p_entitlement_id uuid,p_success boolean,p_error text default null,p_retry_after_seconds integer default 30)
returns jsonb language plpgsql security definer
set search_path=billing,pg_catalog,pg_temp as $$
declare v_item billing.entitlement_fulfillment_outbox;
begin
  if not p_success and (p_retry_after_seconds not between 1 and 86400 or nullif(trim(p_error),'') is null) then
    raise exception 'failed fulfillment requires bounded retry and error';
  end if;
  update billing.entitlement_fulfillment_outbox set
    status=case when p_success then 'succeeded' else 'failed' end,
    completed_at=case when p_success then now() else null end,
    next_attempt_at=case when p_success then next_attempt_at else now()+make_interval(secs=>p_retry_after_seconds) end,
    last_error=case when p_success then null else left(p_error,1000) end,updated_at=now()
  where entitlement_id=p_entitlement_id and status='processing' returning * into v_item;
  if not found then raise exception 'fulfillment is not claimed'; end if;
  return to_jsonb(v_item);
end $$;

create or replace function commerce_api.service_catalog_list() returns jsonb
language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  with current_prices as (
    select distinct on (service_ref) * from billing.price_versions
    where effective_at<=now() order by service_ref,effective_at desc
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'service_ref',s.service_ref,'owner_tenant_ref',s.owner_tenant_ref,'name',s.name,
    'description',s.description,'endpoint_ref',s.endpoint_ref,'pricing_mode',s.pricing_mode,
    'price_version_id',p.id,'currency',p.currency,'amount_minor',p.fixed_amount_minor,
    'effective_at',p.effective_at) order by s.service_ref),'[]'::jsonb)
  from billing.services s join current_prices p on p.service_ref=s.service_ref
  where s.lifecycle='published' and s.provider_healthy and p.fixed_amount_minor is not null
$$;

create or replace function commerce.service_order_start_internal(
  p_subject uuid,p_consumer_tenant_ref text,p_service_ref text,p_idempotency_key text,
  p_merchant_id text,p_scene text)
returns jsonb language plpgsql security definer
set search_path=commerce,billing,pg_catalog,pg_temp as $$
declare v_order commerce.orders; v_intent commerce.payment_intents; v_attempt commerce.payment_attempts;
  v_service billing.services; v_rate billing.purchase_rates; v_primary billing.price_versions;
  v_snapshot jsonb; v_amount bigint; v_credits bigint; v_fulfillment commerce.service_order_fulfillments;
begin
  if length(coalesce(p_idempotency_key,'')) not between 8 and 128 or p_scene not in ('native','jsapi')
    or nullif(trim(p_merchant_id),'') is null or p_consumer_tenant_ref !~ '^[a-z0-9](?:[-a-z0-9]*[a-z0-9])?$' then
    raise exception 'invalid service order';
  end if;
  select * into v_order from commerce.orders where payer_subject=p_subject and idempotency_key=p_idempotency_key;
  if found then
    select * into strict v_fulfillment from commerce.service_order_fulfillments where order_id=v_order.id;
    if v_fulfillment.service_ref<>p_service_ref or v_fulfillment.consumer_tenant_ref<>p_consumer_tenant_ref then
      raise exception 'idempotency conflict';
    end if;
  else
    select * into strict v_service from billing.services where service_ref=p_service_ref
      and lifecycle='published' and provider_healthy and pricing_mode in ('fixed','fixed_and_metered');
    select * into strict v_rate from billing.purchase_rates where currency='CNY' and effective_at<=now()
      order by effective_at desc limit 1;
    select * into strict v_primary from billing.price_versions where service_ref=p_service_ref
      and effective_at<=now() order by effective_at desc limit 1;
    if v_primary.fixed_amount_minor is null then raise exception 'fixed price unavailable'; end if;
    with recursive graph(service_ref,relationship,depth) as (
      select p_service_ref,'primary'::text,0
      union
      select d.dependency_service_ref,d.relationship,g.depth+1 from graph g
      join billing.service_dependencies d on d.service_ref=g.service_ref
      where d.relationship in ('requires','bundles') and g.depth<32
    ), selected as (
      select distinct on (g.service_ref) g.service_ref,g.relationship,g.depth,p.id price_version_id,
        p.fixed_amount_minor,p.version,p.effective_at,p.currency,s.name
      from graph g join billing.services s on s.service_ref=g.service_ref
      join lateral (select pv.* from billing.price_versions pv where pv.service_ref=g.service_ref
        and pv.effective_at<=now() order by pv.effective_at desc limit 1) p on true
      where s.lifecycle='published' and s.provider_healthy and p.fixed_amount_minor is not null
      order by g.service_ref,g.depth
    ) select jsonb_agg(jsonb_build_object('ordinal',ordinal,'service_ref',service_ref,
        'relationship',relationship,'price_version_id',price_version_id,'amount_minor',fixed_amount_minor,
        'credits_amount',ceil(fixed_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator)::bigint,
        'version',version,'effective_at',effective_at,'currency',currency,'name',name) order by ordinal),
      sum(fixed_amount_minor),sum(ceil(fixed_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator))::bigint
      into v_snapshot,v_amount,v_credits
      from (select selected.*,row_number() over(order by depth,service_ref)-1 ordinal from selected) frozen;
    if v_snapshot is null or v_amount<=0 or v_credits<=0 then raise exception 'service dependency unavailable'; end if;
    insert into commerce.orders(payer_subject,tenant_ref,idempotency_key,amount_minor,currency)
      values(p_subject,p_consumer_tenant_ref,p_idempotency_key,v_amount,'CNY') returning * into v_order;
    insert into commerce.order_items(order_id,line_no,sku,name_snapshot,price_id,catalog_price_version_id,
      service_ref,quantity,amount_minor,credits)
      values(v_order.id,1,p_service_ref,v_service.name,null,v_primary.id,p_service_ref,1,v_amount,v_credits);
    insert into commerce.service_order_fulfillments(order_id,consumer_tenant_ref,service_ref,price_version_id,
      rate_id,amount_minor,credits_amount,price_snapshot)
      values(v_order.id,p_consumer_tenant_ref,p_service_ref,v_primary.id,v_rate.id,v_amount,v_credits,v_snapshot)
      returning * into v_fulfillment;
  end if;
  select * into v_intent from commerce.payment_intents where order_id=v_order.id;
  if not found then insert into commerce.payment_intents(order_id,amount_minor,currency)
    values(v_order.id,v_order.amount_minor,v_order.currency) returning * into v_intent; end if;
  select * into v_attempt from commerce.payment_attempts where intent_id=v_intent.id and attempt_no=1;
  if not found then insert into commerce.payment_attempts(intent_id,attempt_no,provider,scene,merchant_id,out_trade_no,expires_at)
    values(v_intent.id,1,'wechat',p_scene,p_merchant_id,'RC'||upper(left(replace(v_order.id::text,'-',''),30)),now()+interval '15 minutes')
    returning * into v_attempt; end if;
  if v_attempt.merchant_id<>p_merchant_id or v_attempt.scene<>p_scene then raise exception 'checkout scene conflict'; end if;
  return jsonb_build_object('order_id',v_order.id,'status',v_order.status,'service_ref',v_fulfillment.service_ref,
    'consumer_tenant_ref',v_fulfillment.consumer_tenant_ref,'amount_minor',v_order.amount_minor,
    'currency',v_order.currency,'credits',v_fulfillment.credits_amount,'out_trade_no',v_attempt.out_trade_no,
    'code_url',v_attempt.code_url,'prepay_id',v_attempt.prepay_id,'expires_at',v_attempt.expires_at);
end $$;

create or replace function commerce_api.service_order_start(p_subject uuid,p_consumer_tenant_ref text,
  p_service_ref text,p_idempotency_key text,p_merchant_id text)
returns jsonb language sql security definer set search_path=commerce,pg_catalog,pg_temp as $$
  select commerce.service_order_start_internal(p_subject,p_consumer_tenant_ref,p_service_ref,p_idempotency_key,p_merchant_id,'native')
$$;

create or replace function commerce_api.service_order_start_jsapi(p_subject uuid,p_consumer_tenant_ref text,
  p_service_ref text,p_idempotency_key text,p_merchant_id text)
returns jsonb language sql security definer set search_path=commerce,pg_catalog,pg_temp as $$
  select commerce.service_order_start_internal(p_subject,p_consumer_tenant_ref,p_service_ref,p_idempotency_key,p_merchant_id,'jsapi')
$$;

create or replace function billing.fulfill_paid_service_order(p_order_id uuid)
returns jsonb language plpgsql security definer
set search_path=billing,commerce,pg_catalog,pg_temp as $$
declare v_f commerce.service_order_fulfillments; v_order commerce.orders; v_account uuid; v_issuance uuid; v_escrow uuid;
  v_reserve uuid; v_quote billing.service_quotes; v_item jsonb; v_subscription uuid; v_entitlement uuid;
begin
  select * into strict v_f from commerce.service_order_fulfillments where order_id=p_order_id for update;
  if v_f.status='fulfilled' then return to_jsonb(v_f); end if;
  select * into strict v_order from commerce.orders where id=p_order_id and status='paid';
  insert into billing.accounts(owner_kind,owner_ref) values('organization',v_f.consumer_tenant_ref),('system','issuance'),('system','escrow')
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into strict v_account from billing.accounts where owner_kind='organization' and owner_ref=v_f.consumer_tenant_ref and unit='CREDITS';
  select id into strict v_issuance from billing.accounts where owner_kind='system' and owner_ref='issuance' and unit='CREDITS';
  select id into strict v_escrow from billing.accounts where owner_kind='system' and owner_ref='escrow' and unit='CREDITS';
  v_reserve:=billing.omni_post('purchase','service-order-reserve:'||p_order_id::text,v_issuance,v_escrow,v_f.credits_amount);
  insert into billing.service_quotes(account_id,service_ref,price_version_id,rate_id,scope_hash,amount_minor,
    credits_amount,reserve_transfer_id,expires_at)
    values(v_account,v_f.service_ref,v_f.price_version_id,v_f.rate_id,
      encode(public.digest(p_order_id::text,'sha256'),'hex'),v_f.amount_minor,v_f.credits_amount,v_reserve,now()+interval '1 hour')
    returning * into v_quote;
  for v_item in select value from jsonb_array_elements(v_f.price_snapshot) loop
    insert into billing.quote_items(quote_id,ordinal,service_ref,price_version_id,relationship,amount_minor,credits_amount,snapshot)
      values(v_quote.id,(v_item->>'ordinal')::integer,v_item->>'service_ref',(v_item->>'price_version_id')::uuid,
        v_item->>'relationship',(v_item->>'amount_minor')::bigint,(v_item->>'credits_amount')::bigint,
        v_item - array['ordinal','service_ref','price_version_id','relationship','amount_minor','credits_amount']);
  end loop;
  perform billing.service_quote_finish(v_quote.id,true);
  select id into strict v_subscription from billing.subscriptions where quote_id=v_quote.id;
  select id into strict v_entitlement from billing.entitlements where subscription_id=v_subscription and service_ref=v_f.service_ref;
  insert into billing.entitlement_fulfillment_outbox(entitlement_id,service_ref,consumer_tenant_ref,operation)
    values(v_entitlement,v_f.service_ref,v_f.consumer_tenant_ref,'provision') on conflict(entitlement_id) do nothing;
  update commerce.service_order_fulfillments set status='fulfilled',quote_id=v_quote.id,
    subscription_id=v_subscription,entitlement_id=v_entitlement,fulfilled_at=now() where order_id=p_order_id returning * into v_f;
  return to_jsonb(v_f);
end $$;

-- Service refunds are full-only in v1. Revoke access before recording the
-- successful provider refund; revenue reversal is deliberately handled by the
-- settlement worker rather than posting to a personal Credits account.
create or replace function commerce.refund_apply(p_order_id uuid,p_refund_ref text,p_amount_minor bigint)
returns void language plpgsql security definer set search_path=commerce,billing,pg_catalog,pg_temp as $$
declare v_order commerce.orders; v_f commerce.service_order_fulfillments; v_allocation billing.revenue_allocations;
  v_issuance uuid;
  v_credits bigint; v_previous_amount bigint; v_previous_credits bigint; v_to_reverse bigint;
begin
  select * into v_order from commerce.orders where id=p_order_id for update;
  if not found or v_order.status<>'paid' or p_amount_minor<=0 or nullif(p_refund_ref,'') is null then raise exception 'invalid refund'; end if;
  if exists(select 1 from commerce.refunds where provider_ref=p_refund_ref) then
    if not exists(select 1 from commerce.refunds where provider_ref=p_refund_ref
      and order_id=p_order_id and amount_minor=p_amount_minor and status='succeeded') then raise exception 'refund idempotency conflict'; end if;
    return;
  end if;
  select * into v_f from commerce.service_order_fulfillments where order_id=p_order_id for update;
  if found then
    if p_amount_minor<>v_order.amount_minor or v_f.status<>'fulfilled' then raise exception 'service orders require a full active refund'; end if;
    select id into strict v_issuance from billing.accounts
      where owner_kind='system' and owner_ref='issuance' and unit='CREDITS';
    for v_allocation in
      select r.* from billing.revenue_allocations r join billing.quote_items qi
        on r.source_ref='quote-settle:'||qi.quote_id::text||':'||qi.ordinal::text
      where qi.quote_id=v_f.quote_id and r.status='settled' order by r.source_ref,r.recipient_kind
      for update of r
    loop
      if v_allocation.credits_amount>0 then
        perform billing.omni_post('refund','service-refund:'||p_refund_ref||':'||v_allocation.source_ref||':'||v_allocation.recipient_kind,
          v_allocation.account_id,v_issuance,v_allocation.credits_amount);
      end if;
      update billing.revenue_allocations set status='refunded'
        where source_ref=v_allocation.source_ref and recipient_kind=v_allocation.recipient_kind;
    end loop;
    update billing.entitlements set status='revoked',ends_at=greatest(now(),starts_at+interval '1 microsecond')
      where id=v_f.entitlement_id and status='active';
    update billing.subscriptions set status='cancelled',ends_at=greatest(now(),starts_at+interval '1 microsecond')
      where id=v_f.subscription_id and status='active';
    insert into commerce.refunds(order_id,provider_ref,amount_minor,credits_reversed,status)
      values(p_order_id,p_refund_ref,p_amount_minor,0,'succeeded');
    insert into billing.entitlement_fulfillment_outbox(entitlement_id,service_ref,consumer_tenant_ref,operation,status,
      attempt_count,next_attempt_at,last_error,completed_at,created_at,updated_at)
      values(v_f.entitlement_id,v_f.service_ref,v_f.consumer_tenant_ref,'revoke','pending',0,now(),null,null,now(),now())
      on conflict(entitlement_id) do update set operation='revoke',status='pending',attempt_count=0,
        next_attempt_at=now(),last_error=null,completed_at=null,updated_at=now();
    update commerce.service_order_fulfillments set status='revoked',revoked_at=now() where order_id=p_order_id;
    return;
  end if;
  select coalesce(sum(amount_minor),0),coalesce(sum(credits_reversed),0) into v_previous_amount,v_previous_credits
    from commerce.refunds where order_id=p_order_id and status='succeeded';
  if v_previous_amount+p_amount_minor>v_order.amount_minor then raise exception 'refund exceeds payment'; end if;
  select credits into strict v_credits from commerce.order_items where order_id=p_order_id and line_no=1;
  v_to_reverse:=((v_previous_amount+p_amount_minor)*v_credits/v_order.amount_minor)-v_previous_credits;
  insert into commerce.refunds(order_id,provider_ref,amount_minor,credits_reversed,status)
    values(p_order_id,p_refund_ref,p_amount_minor,v_to_reverse,'succeeded');
  if v_to_reverse>0 then perform billing.post_credit('refund','refund:'||p_refund_ref,v_order.payer_subject,v_to_reverse); end if;
end $$;

-- Preserve verified callback idempotency while selecting the correct fulfillment.
create or replace function commerce_api.wechat_apply(p_event_id text,p_event_type text,p_merchant_id text,
  p_out_trade_no text,p_transaction_id text,p_trade_state text,p_amount_minor bigint,p_currency text,p_raw_sha256 text)
returns jsonb language plpgsql security definer set search_path=commerce,pg_temp as $$
declare v_attempt commerce.payment_attempts; v_intent commerce.payment_intents; v_order commerce.orders;
  v_credits bigint; v_event commerce.provider_events;
begin
  if nullif(p_event_id,'') is null then raise exception 'missing event id'; end if;
  select * into v_attempt from commerce.payment_attempts where out_trade_no=p_out_trade_no for update;
  if not found then raise exception 'unknown order'; end if;
  select * into v_intent from commerce.payment_intents where id=v_attempt.intent_id for update;
  select * into v_order from commerce.orders where id=v_intent.order_id for update;
  if v_attempt.provider<>'wechat' or v_attempt.merchant_id<>p_merchant_id or
    v_intent.amount_minor<>p_amount_minor or v_intent.currency<>p_currency then raise exception 'payment mismatch'; end if;
  if p_trade_state='SUCCESS' and (nullif(p_transaction_id,'') is null or
    (v_attempt.provider_trade_no is not null and v_attempt.provider_trade_no<>p_transaction_id)) then
    raise exception 'provider transaction conflict'; end if;
  insert into commerce.provider_events(provider,merchant_id,event_id,attempt_id,event_type,raw_sha256)
    values('wechat',p_merchant_id,p_event_id,v_attempt.id,p_event_type,p_raw_sha256) on conflict(provider,merchant_id,event_id) do nothing;
  select * into v_event from commerce.provider_events where provider='wechat' and merchant_id=p_merchant_id and event_id=p_event_id;
  if v_event.attempt_id<>v_attempt.id or v_event.event_type<>p_event_type or v_event.raw_sha256<>p_raw_sha256 then
    raise exception 'provider event idempotency conflict'; end if;
  if p_trade_state='SUCCESS' and v_order.status<>'paid' then
    update commerce.orders set status='paid',paid_at=now() where id=v_order.id;
    update commerce.payment_intents set status='succeeded' where id=v_intent.id;
    update commerce.payment_attempts set status='succeeded',provider_trade_no=p_transaction_id where id=v_attempt.id;
    if exists(select 1 from commerce.service_order_fulfillments where order_id=v_order.id) then
      perform billing.fulfill_paid_service_order(v_order.id);
    else
      select credits into v_credits from commerce.order_items where order_id=v_order.id and line_no=1;
      perform billing.post_credit('purchase','order:'||v_order.id::text,v_order.payer_subject,v_credits);
    end if;
  elsif p_trade_state in ('CLOSED','PAYERROR','REVOKED') and v_order.status='pending' then
    update commerce.orders set status='closed' where id=v_order.id;
    update commerce.payment_intents set status='failed' where id=v_intent.id;
    update commerce.payment_attempts set status='closed' where id=v_attempt.id;
  elsif p_trade_state='NOTPAY' and v_order.status='pending' and v_attempt.expires_at<now()-interval '1 hour' then
    update commerce.orders set status='closed' where id=v_order.id;
    update commerce.payment_intents set status='failed' where id=v_intent.id;
    update commerce.payment_attempts set status='closed' where id=v_attempt.id;
  end if;
  return commerce_api.order_get(v_order.payer_subject,v_order.id);
end $$;

grant execute on function commerce_api.service_catalog_list(),
  commerce_api.service_order_start(uuid,text,text,text,text),
  commerce_api.service_order_start_jsapi(uuid,text,text,text,text) to billing_commerce_runtime;

revoke all on billing.entitlement_fulfillment_outbox from public;
revoke all on function billing.entitlement_fulfillment_claim(integer),
  billing.entitlement_fulfillment_complete(uuid,boolean,text,integer) from public;
notify pgrst,'reload schema';
commit;
