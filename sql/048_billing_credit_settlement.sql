-- Target re8ch_billing only, after payment 021/040-044 and commerce 046-047.
-- These triggers make payment status and Credits posting one database transaction.
begin;

create table if not exists billing.purchase_rates (
  id uuid primary key default gen_random_uuid(),
  currency text not null check (currency in ('CNY','USD')),
  credits_numerator bigint not null check (credits_numerator between 1 and 1000000000),
  minor_denominator bigint not null check (minor_denominator between 1 and 1000000000),
  source_ref text not null,
  effective_at timestamptz not null,
  published_at timestamptz not null default now(),
  unique(currency,effective_at)
);
create table if not exists billing.topups (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null,
  account_id uuid not null references billing.accounts(id),
  payer_subject text not null,
  amount_minor bigint not null check (amount_minor > 0),
  currency text not null check (currency in ('CNY','USD')),
  rate_id uuid not null references billing.purchase_rates(id),
  credits_amount bigint not null check (credits_amount > 0),
  idempotency_key text not null,
  payment_id uuid unique references payment.payments(id),
  credited_at timestamptz,
  created_at timestamptz not null default now(),
  unique(tenant_id,payer_subject,idempotency_key)
);
create table if not exists billing.topup_refunds (
  refund_ref text primary key,
  topup_id uuid not null references billing.topups(id),
  amount_minor bigint not null check (amount_minor > 0),
  credits_reversed bigint not null check (credits_reversed >= 0),
  created_at timestamptz not null default now()
);

create or replace function payment_api.billing_ready()
returns jsonb language sql stable security definer set search_path=billing,payment,pg_catalog,pg_temp as $$
  select jsonb_build_object('ok',to_regclass('billing.accounts') is not null
    and to_regclass('billing.topups') is not null
    and to_regclass('billing.quotes') is not null
    and to_regclass('payment.payments') is not null);
$$;

create or replace function payment_api.billing_wallet_ensure(p_owner_kind text,p_owner_ref text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_account billing.accounts;
begin
  if p_owner_kind not in ('personal','organization') or nullif(trim(p_owner_ref),'') is null then
    raise exception 'invalid billing owner';
  end if;
  if p_owner_kind='personal' and p_owner_ref !~
    '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'invalid personal owner';
  end if;
  insert into billing.accounts(owner_kind,owner_ref) values(p_owner_kind,p_owner_ref)
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select * into v_account from billing.accounts where owner_kind=p_owner_kind
    and owner_ref=p_owner_ref and unit='CREDITS';
  return jsonb_build_object('id',v_account.id,'ownerKind',v_account.owner_kind,
    'ownerRef',v_account.owner_ref,'balance',v_account.balance);
end $$;

create or replace function payment_api.billing_wallet_get(p_account uuid)
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  select coalesce((select jsonb_build_object('id',a.id,'ownerKind',a.owner_kind,
    'ownerRef',a.owner_ref,'balance',a.balance)
  from billing.accounts a where a.id=p_account and a.owner_kind in ('personal','organization')),'{}'::jsonb);
$$;

create or replace function payment_api.billing_topup_prepare(p_tenant_id text,p_account uuid,p_payer_subject text,
  p_amount_minor bigint,p_currency text,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_rate billing.purchase_rates; v_topup billing.topups;
begin
  if not exists(select 1 from billing.accounts where id=p_account and owner_kind in ('personal','organization'))
    or nullif(trim(p_tenant_id),'') is null
    or p_payer_subject !~ '^re8ch:user:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    or p_amount_minor not between 1 and 100000000 or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'invalid topup';
  end if;
  select * into v_rate from billing.purchase_rates where currency=upper(p_currency)
    and effective_at<=now() order by effective_at desc limit 1;
  if not found then raise exception 'purchase rate unavailable'; end if;
  insert into billing.topups(tenant_id,account_id,payer_subject,amount_minor,currency,rate_id,credits_amount,idempotency_key)
    values(p_tenant_id,p_account,p_payer_subject,p_amount_minor,v_rate.currency,v_rate.id,
      floor(p_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator)::bigint,p_idempotency_key)
    on conflict(tenant_id,payer_subject,idempotency_key) do nothing;
  select * into v_topup from billing.topups where tenant_id=p_tenant_id and payer_subject=p_payer_subject
    and idempotency_key=p_idempotency_key;
  if v_topup.account_id<>p_account or v_topup.amount_minor<>p_amount_minor
    or v_topup.currency<>upper(p_currency) then raise exception 'topup idempotency conflict'; end if;
  return jsonb_build_object('orderId',v_topup.id,'walletId',v_topup.account_id,
    'amountMinor',v_topup.amount_minor,'currency',v_topup.currency,
    'credits',v_topup.credits_amount,'rateId',v_topup.rate_id,
    'paymentId',v_topup.payment_id,
    'status',case when v_topup.credited_at is null then 'pending' else 'credited' end);
end $$;

create or replace function payment_api.billing_topup_bind(p_topup uuid,p_payment uuid)
returns jsonb language plpgsql security definer set search_path=billing,payment,pg_catalog,pg_temp as $$
declare v_topup billing.topups; v_payment payment.payments;
begin
  select * into v_topup from billing.topups where id=p_topup for update;
  select * into v_payment from payment.payments where id=p_payment;
  if not found or v_topup.id is null or v_payment.tenant_id<>v_topup.tenant_id
    or v_payment.business_reference<>'credits:'||p_topup::text
    or v_payment.payer_subject<>v_topup.payer_subject or v_payment.amount_minor<>v_topup.amount_minor
    or v_payment.currency<>v_topup.currency or
    (v_topup.payment_id is not null and v_topup.payment_id<>p_payment) then
    raise exception 'topup payment mismatch';
  end if;
  update billing.topups set payment_id=p_payment where id=p_topup;
  return jsonb_build_object('bound',true);
end $$;

create or replace function billing.post_paid_topup() returns trigger
language plpgsql security definer set search_path=billing,payment,pg_catalog,pg_temp as $$
declare v_topup billing.topups; v_issuance uuid;
begin
  if new.business_reference not like 'credits:%' then return new; end if;
  select * into v_topup from billing.topups where payment_id=new.id for update;
  if not found or new.tenant_id<>v_topup.tenant_id
    or new.business_reference<>'credits:'||v_topup.id::text
    or new.payer_subject<>v_topup.payer_subject or new.amount_minor<>v_topup.amount_minor
    or new.currency<>v_topup.currency then raise exception 'paid topup mismatch'; end if;
  insert into billing.accounts(owner_kind,owner_ref) values('system','issuance')
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into v_issuance from billing.accounts where owner_kind='system'
    and owner_ref='issuance' and unit='CREDITS';
  perform billing.post_transfer('purchase','credits-topup:'||v_topup.id::text,
    v_issuance,v_topup.account_id,v_topup.credits_amount,true);
  update billing.topups set credited_at=coalesce(credited_at,now()) where id=v_topup.id;
  return new;
end $$;
create trigger billing_payment_succeeded after update of status on payment.payments
  for each row when (old.status is distinct from new.status and new.status='succeeded')
  execute function billing.post_paid_topup();

create or replace function billing.post_refunded_topup() returns trigger
language plpgsql security definer set search_path=billing,payment,pg_catalog,pg_temp as $$
declare v_payment payment.payments; v_topup billing.topups; v_prior_minor bigint;
  v_prior_credits bigint; v_delta bigint; v_issuance uuid; v_existing billing.topup_refunds;
begin
  select * into v_payment from payment.payments where id=new.payment_id;
  if v_payment.business_reference not like 'credits:%' then return new; end if;
  select * into v_topup from billing.topups where payment_id=new.payment_id for update;
  if not found or v_topup.credited_at is null then raise exception 'refund topup not credited'; end if;
  select * into v_existing from billing.topup_refunds where refund_ref=new.idempotency_key;
  if found then
    if v_existing.topup_id<>v_topup.id or v_existing.amount_minor<>new.amount_minor then
      raise exception 'refund idempotency conflict';
    end if;
    return new;
  end if;
  select coalesce(sum(amount_minor),0),coalesce(sum(credits_reversed),0)
    into v_prior_minor,v_prior_credits from billing.topup_refunds where topup_id=v_topup.id;
  if v_prior_minor+new.amount_minor>v_topup.amount_minor then raise exception 'refund exceeds payment'; end if;
  v_delta:=floor((v_prior_minor+new.amount_minor)::numeric*v_topup.credits_amount/v_topup.amount_minor)::bigint-v_prior_credits;
  insert into billing.topup_refunds(refund_ref,topup_id,amount_minor,credits_reversed)
    values(new.idempotency_key,v_topup.id,new.amount_minor,v_delta);
  if v_delta>0 then
    select id into v_issuance from billing.accounts where owner_kind='system'
      and owner_ref='issuance' and unit='CREDITS';
    perform billing.post_transfer('refund','credits-refund:'||new.idempotency_key,
      v_topup.account_id,v_issuance,v_delta,true);
  end if;
  return new;
end $$;
create trigger billing_refund_succeeded after insert or update of status on payment.refunds
  for each row when (new.status='succeeded')
  execute function billing.post_refunded_topup();

revoke all on all tables in schema billing from public;
revoke all on all functions in schema billing from public;
revoke all on function payment_api.billing_wallet_ensure(text,text),
  payment_api.billing_ready(),
  payment_api.billing_wallet_get(uuid),
  payment_api.billing_topup_prepare(text,uuid,text,bigint,text,text),
  payment_api.billing_topup_bind(uuid,uuid) from public;
grant execute on function payment_api.billing_wallet_ensure(text,text),
  payment_api.billing_topup_prepare(text,uuid,text,bigint,text,text),
  payment_api.billing_topup_bind(uuid,uuid) to payment_app_rw;
grant execute on function payment_api.billing_wallet_get(uuid) to payment_app_ro;
grant execute on function payment_api.billing_ready() to payment_app_ro;
notify pgrst,'reload schema';
commit;
