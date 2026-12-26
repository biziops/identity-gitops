-- Target re8ch_billing only, after 050 and the payment-registry snapshot.
-- Migration owner only: import the frozen Identity metadata CSV in this order:
-- purchase_rate, service_price, topup, refund, quote. Wallets and historical
-- transfers must already be imported and reconciled. A topup without a
-- payment binding needs an independently verified tenant_id argument.
begin;

create or replace function billing.import_legacy_identity_record(
  p_record_type text,p_record jsonb,p_tenant_id text default null)
returns text language plpgsql security definer
set search_path=billing,payment,pg_catalog,pg_temp as $$
declare v_id uuid; v_account uuid; v_payment payment.payments;
  v_rate billing.purchase_rates; v_price billing.service_prices;
  v_topup billing.topups; v_refund billing.topup_refunds; v_quote billing.quotes;
  v_expected jsonb; v_tenant text; v_payment_id uuid; v_wallet uuid;
begin
  if p_record is null or jsonb_typeof(p_record)<>'object' then
    raise exception 'legacy record must be an object'; end if;
  if p_record_type='purchase_rate' then
    v_id:=(p_record->>'id')::uuid;
    insert into billing.purchase_rates(id,currency,credits_numerator,minor_denominator,
      source_ref,effective_at,published_at)
    values(v_id,p_record->>'currency',(p_record->>'credits_numerator')::bigint,
      (p_record->>'minor_denominator')::bigint,p_record->>'source_ref',
      (p_record->>'effective_at')::timestamptz,(p_record->>'published_at')::timestamptz)
    on conflict(id) do nothing;
    select * into v_rate from billing.purchase_rates where id=v_id;
    if to_jsonb(v_rate) is distinct from p_record then raise exception 'legacy rate conflict'; end if;
    return v_id::text;
  elsif p_record_type='service_price' then
    v_id:=(p_record->>'id')::uuid;
    insert into billing.service_prices(id,service_ref,credits_amount,source_ref,effective_at,published_at)
    values(v_id,p_record->>'service_ref',(p_record->>'credits_amount')::bigint,
      p_record->>'source_ref',(p_record->>'effective_at')::timestamptz,
      (p_record->>'published_at')::timestamptz)
    on conflict(id) do nothing;
    select * into v_price from billing.service_prices where id=v_id;
    if to_jsonb(v_price) is distinct from p_record then raise exception 'legacy service price conflict'; end if;
    return v_id::text;
  elsif p_record_type='topup' then
    v_id:=(p_record->>'id')::uuid;
    v_wallet:=(p_record->>'wallet_id')::uuid;
    select account_id into v_account from billing.legacy_wallet_map
      where source_system='identity' and legacy_wallet_id=v_wallet;
    if v_account is null then raise exception 'legacy topup wallet unmapped'; end if;
    v_payment_id:=(p_record->>'payment_id')::uuid;
    if v_payment_id is not null then
      select * into v_payment from payment.payments where id=v_payment_id;
      if not found or v_payment.business_reference<>'credits:'||v_id::text
        or v_payment.payer_subject<>'re8ch:user:'||(p_record->>'payer_id')
        or v_payment.amount_minor<>(p_record->>'amount_minor')::bigint
        or v_payment.currency<>p_record->>'currency' then
        raise exception 'legacy topup payment mismatch'; end if;
      v_tenant:=v_payment.tenant_id;
      if p_tenant_id is not null and p_tenant_id<>v_tenant then
        raise exception 'legacy topup tenant conflict'; end if;
    else
      v_tenant:=nullif(trim(p_tenant_id),'');
      if v_tenant is null or p_record->>'credited_at' is not null then
        raise exception 'unbound topup needs verified tenant and cannot be credited'; end if;
    end if;
    if (p_record->>'credited_at' is not null) is distinct from
      (v_payment_id is not null and v_payment.status='succeeded') then
      raise exception 'legacy topup settlement mismatch'; end if;
    if p_record->>'credited_at' is not null and not exists(
      select 1 from billing.legacy_transaction_map m
      join billing.transactions t on t.id=m.billing_transaction_id
      join billing.entries e on e.transaction_id=t.id and e.account_id=v_account
      where m.source_system='identity' and m.legacy_kind='topup'
        and m.legacy_source_ref=v_id::text and m.payment_id=v_payment_id
        and t.amount=(p_record->>'credits_amount')::bigint
        and e.amount=(p_record->>'credits_amount')::bigint
    ) then raise exception 'legacy topup posting missing'; end if;
    insert into billing.topups(id,tenant_id,account_id,payer_subject,amount_minor,currency,
      rate_id,credits_amount,idempotency_key,payment_id,credited_at,created_at)
    values(v_id,v_tenant,v_account,'re8ch:user:'||(p_record->>'payer_id'),
      (p_record->>'amount_minor')::bigint,p_record->>'currency',(p_record->>'rate_id')::uuid,
      (p_record->>'credits_amount')::bigint,p_record->>'idempotency_key',v_payment_id,
      (p_record->>'credited_at')::timestamptz,(p_record->>'created_at')::timestamptz)
    on conflict(id) do nothing;
    select * into v_topup from billing.topups where id=v_id;
    v_expected:=(p_record-'wallet_id'-'payer_id')||jsonb_build_object(
      'tenant_id',v_tenant,'account_id',v_account,
      'payer_subject','re8ch:user:'||(p_record->>'payer_id'));
    if to_jsonb(v_topup) is distinct from v_expected then raise exception 'legacy topup conflict'; end if;
    return v_id::text;
  elsif p_record_type='refund' then
    select * into v_topup from billing.topups where id=(p_record->>'topup_id')::uuid;
    if not found then raise exception 'legacy refund topup missing'; end if;
    if not exists(select 1 from payment.refunds r where r.payment_id=v_topup.payment_id
      and r.idempotency_key=p_record->>'refund_ref' and r.status='succeeded'
      and r.amount_minor=(p_record->>'amount_minor')::bigint) then
      raise exception 'legacy refund payment mismatch'; end if;
    if (p_record->>'credits_reversed')::bigint>0 and not exists(
      select 1 from billing.legacy_transaction_map m
      join billing.transactions t on t.id=m.billing_transaction_id
      where m.source_system='identity' and m.legacy_kind='reversal'
        and m.legacy_source_ref=p_record->>'refund_ref'
        and t.amount=(p_record->>'credits_reversed')::bigint
    ) then raise exception 'legacy refund posting missing'; end if;
    insert into billing.topup_refunds(refund_ref,topup_id,amount_minor,credits_reversed,created_at)
    values(p_record->>'refund_ref',(p_record->>'topup_id')::uuid,
      (p_record->>'amount_minor')::bigint,(p_record->>'credits_reversed')::bigint,
      (p_record->>'created_at')::timestamptz)
    on conflict(refund_ref) do nothing;
    select * into v_refund from billing.topup_refunds where refund_ref=p_record->>'refund_ref';
    if to_jsonb(v_refund) is distinct from p_record then raise exception 'legacy refund conflict'; end if;
    return v_refund.refund_ref;
  elsif p_record_type='quote' then
    v_id:=(p_record->>'id')::uuid;
    select account_id into v_account from billing.legacy_wallet_map
      where source_system='identity' and legacy_wallet_id=(p_record->>'wallet_id')::uuid;
    if v_account is null then raise exception 'legacy quote wallet unmapped'; end if;
    if p_record->>'accepted_at' is not null and not exists(
      select 1 from billing.legacy_transaction_map m
      join billing.transactions t on t.id=m.billing_transaction_id
      join billing.entries e on e.transaction_id=t.id and e.account_id=v_account
      where m.source_system='identity' and m.legacy_kind='spend'
        and m.legacy_source_ref=v_id::text
        and t.amount=(p_record->>'credits_amount')::bigint
        and e.amount=-(p_record->>'credits_amount')::bigint
    ) then raise exception 'accepted legacy quote posting missing'; end if;
    insert into billing.quotes(id,account_id,service_ref,kind,price_id,scope_hash,
      adjustment_reason,credits_amount,expires_at,accepted_at,created_at)
    values(v_id,v_account,p_record->>'service_ref',p_record->>'kind',
      (p_record->>'price_id')::uuid,p_record->>'scope_hash',p_record->>'adjustment_reason',
      (p_record->>'credits_amount')::bigint,(p_record->>'expires_at')::timestamptz,
      (p_record->>'accepted_at')::timestamptz,(p_record->>'created_at')::timestamptz)
    on conflict(id) do nothing;
    select * into v_quote from billing.quotes where id=v_id;
    v_expected:=(p_record-'wallet_id')||jsonb_build_object('account_id',v_account);
    if to_jsonb(v_quote) is distinct from v_expected then raise exception 'legacy quote conflict'; end if;
    return v_id::text;
  end if;
  raise exception 'unsupported legacy identity record type';
end $$;

create or replace function billing.verify_legacy_identity_metadata()
returns jsonb language sql stable security definer
set search_path=billing,payment,pg_catalog,pg_temp as $$
  select jsonb_build_object(
    'purchase_rates',(select count(*) from billing.purchase_rates),
    'service_prices',(select count(*) from billing.service_prices),
    'topups',(select count(*) from billing.topups),
    'refunds',(select count(*) from billing.topup_refunds),
    'quotes',(select count(*) from billing.quotes),
    'credited_topups_without_posting',(
      select count(*) from billing.topups u where u.credited_at is not null and not exists(
        select 1 from billing.legacy_transaction_map m
        join billing.transactions t on t.id=m.billing_transaction_id
        join billing.entries e on e.transaction_id=t.id and e.account_id=u.account_id
        where m.source_system='identity' and m.legacy_kind='topup'
          and m.legacy_source_ref=u.id::text and m.payment_id=u.payment_id
          and t.amount=u.credits_amount and e.amount=u.credits_amount)
    ),
    'succeeded_credit_payments_without_topup',(
      select count(*) from payment.payments p where p.status='succeeded'
        and p.business_reference like 'credits:%' and not exists(
          select 1 from billing.topups u where u.payment_id=p.id)
    ),
    'topup_payment_mismatches',(
      select count(*) from billing.topups u left join payment.payments p on p.id=u.payment_id
      where u.payment_id is not null and (p.id is null or
        p.business_reference<>'credits:'||u.id::text or p.tenant_id<>u.tenant_id or
        p.payer_subject<>u.payer_subject or p.amount_minor<>u.amount_minor or
        p.currency<>u.currency or (p.status='succeeded') is distinct from
        (u.credited_at is not null))
    ),
    'refund_payment_mismatches',(
      select count(*) from billing.topup_refunds r join billing.topups u on u.id=r.topup_id
      where not exists(select 1 from payment.refunds p where p.payment_id=u.payment_id
        and p.idempotency_key=r.refund_ref and p.status='succeeded'
        and p.amount_minor=r.amount_minor)
    ),
    'refund_overdraw',(
      select count(*) from billing.topups u where
        (select coalesce(sum(r.amount_minor),0) from billing.topup_refunds r
          where r.topup_id=u.id)>u.amount_minor
    ),
    'refund_credit_mismatches',(
      select count(*) from billing.topups u where
        (select coalesce(sum(r.credits_reversed),0) from billing.topup_refunds r
          where r.topup_id=u.id) <>
        floor((select coalesce(sum(r.amount_minor),0) from billing.topup_refunds r
          where r.topup_id=u.id)::numeric*u.credits_amount/u.amount_minor)::bigint
    ),
    'refund_posting_mismatches',(
      select count(*) from billing.topup_refunds r where r.credits_reversed>0 and not exists(
        select 1 from billing.legacy_transaction_map m
        join billing.transactions t on t.id=m.billing_transaction_id
        join billing.entries e on e.transaction_id=t.id
        join billing.topups u on u.id=r.topup_id and u.account_id=e.account_id
        where m.source_system='identity' and m.legacy_kind='reversal'
          and m.legacy_source_ref=r.refund_ref and m.payment_id=u.payment_id
          and t.amount=r.credits_reversed and e.amount=-r.credits_reversed)
    ),
    'accepted_quotes_without_spend',(
      select count(*) from billing.quotes q where q.accepted_at is not null and not exists(
        select 1 from billing.legacy_transaction_map m
        join billing.transactions t on t.id=m.billing_transaction_id
        join billing.entries e on e.transaction_id=t.id and e.account_id=q.account_id
        where m.source_system='identity' and m.legacy_kind='spend'
          and m.legacy_source_ref=q.id::text and t.amount=q.credits_amount
          and e.amount=-q.credits_amount)
    )
  );
$$;

revoke all on function billing.import_legacy_identity_record(text,jsonb,text) from public;
revoke all on function billing.verify_legacy_identity_metadata() from public;
commit;
