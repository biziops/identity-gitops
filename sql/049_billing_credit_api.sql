-- Target re8ch_billing only, after 048_billing_credit_settlement.sql.
-- The payment Go service derives tenant lists from an authenticated /v2/me response.
begin;

create table if not exists billing.service_prices (
  id uuid primary key default gen_random_uuid(),
  service_ref text not null,
  credits_amount bigint not null check (credits_amount > 0),
  source_ref text not null,
  effective_at timestamptz not null,
  published_at timestamptz not null default now(),
  unique(service_ref,effective_at)
);
create table if not exists billing.quotes (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references billing.accounts(id),
  service_ref text not null,
  kind text not null check (kind in ('standard','custom')),
  price_id uuid references billing.service_prices(id),
  scope_hash text not null check (scope_hash ~ '^[0-9a-f]{64}$'),
  adjustment_reason text,
  credits_amount bigint not null check (credits_amount > 0),
  expires_at timestamptz not null,
  accepted_at timestamptz,
  created_at timestamptz not null default now(),
  check ((kind='standard' and price_id is not null) or
    (kind='custom' and adjustment_reason is not null))
);

create or replace function billing.can_use(p_account uuid,p_actor uuid,p_tenants text[])
returns boolean language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  select exists(select 1 from billing.accounts a where a.id=p_account and
    ((a.owner_kind='personal' and a.owner_ref=p_actor::text) or
     (a.owner_kind='organization' and a.owner_ref=any(coalesce(p_tenants,array[]::text[])))))
$$;

create or replace function payment_api.billing_wallets(p_actor uuid,p_tenants text[])
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  select jsonb_build_object('wallets',coalesce(jsonb_agg(jsonb_build_object(
    'id',a.id,'ownerKind',a.owner_kind,'ownerRef',a.owner_ref,'balance',a.balance)
    order by a.owner_kind,a.created_at),'[]'::jsonb))
  from billing.accounts a where billing.can_use(a.id,p_actor,p_tenants)
$$;

create or replace function payment_api.billing_wallet_history(p_account uuid,p_actor uuid,
  p_tenants text[],p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_rows jsonb;
begin
  if not billing.can_use(p_account,p_actor,p_tenants) then raise exception 'wallet access denied'; end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb) into v_rows from (
    select t.id,t.kind,t.source_ref,t.created_at,e.amount
    from billing.entries e join billing.transactions t on t.id=e.transaction_id
    where e.account_id=p_account order by t.created_at desc
    limit least(greatest(coalesce(p_limit,50),1),100)
  ) x;
  return jsonb_build_object('entries',v_rows);
end $$;

create or replace function payment_api.billing_rate(p_currency text)
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  select coalesce((select to_jsonb(r) from billing.purchase_rates r where r.currency=upper(p_currency)
    and r.effective_at<=now() order by r.effective_at desc limit 1),'{}'::jsonb)
$$;

create or replace function payment_api.billing_publish_rate(p_currency text,p_numerator bigint,
  p_denominator bigint,p_source_ref text,p_effective_at timestamptz)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_rate billing.purchase_rates;
begin
  if upper(p_currency) not in ('CNY','USD') or p_numerator not between 1 and 1000000000
    or p_denominator not between 1 and 1000000000 or nullif(trim(p_source_ref),'') is null
    or p_effective_at<now()-interval '1 minute' then raise exception 'invalid purchase rate'; end if;
  insert into billing.purchase_rates(currency,credits_numerator,minor_denominator,source_ref,effective_at)
    values(upper(p_currency),p_numerator,p_denominator,p_source_ref,p_effective_at) returning * into v_rate;
  return to_jsonb(v_rate);
end $$;

create or replace function payment_api.billing_publish_service_price(p_service_ref text,p_amount bigint,
  p_source_ref text,p_effective_at timestamptz)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_price billing.service_prices;
begin
  if nullif(trim(p_service_ref),'') is null or p_amount<=0
    or nullif(trim(p_source_ref),'') is null or p_effective_at<now()-interval '1 minute' then
    raise exception 'invalid service price';
  end if;
  insert into billing.service_prices(service_ref,credits_amount,source_ref,effective_at)
    values(p_service_ref,p_amount,p_source_ref,p_effective_at) returning * into v_price;
  return to_jsonb(v_price);
end $$;

create or replace function payment_api.billing_quote_create(p_account uuid,p_actor uuid,p_tenants text[],
  p_service text,p_kind text,p_scope_hash text,p_amount bigint,p_expires timestamptz,
  p_reason text default null,p_pricing_admin boolean default false)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_price billing.service_prices; v_quote billing.quotes;
begin
  if not billing.can_use(p_account,p_actor,p_tenants) then raise exception 'wallet access denied'; end if;
  if p_expires<=now() or p_expires>now()+interval '30 days'
    or p_scope_hash !~ '^[0-9a-f]{64}$' then raise exception 'invalid quote'; end if;
  if p_kind='standard' then
    select * into v_price from billing.service_prices where service_ref=p_service
      and effective_at<=now() order by effective_at desc limit 1;
    if not found then raise exception 'service price unavailable'; end if;
    p_amount:=v_price.credits_amount;
  elsif p_kind='custom' then
    if not p_pricing_admin or p_amount<=0 or nullif(trim(p_reason),'') is null then
      raise exception 'custom quote requires pricing admin';
    end if;
  else raise exception 'invalid quote kind'; end if;
  insert into billing.quotes(account_id,service_ref,kind,price_id,scope_hash,
    adjustment_reason,credits_amount,expires_at)
    values(p_account,p_service,p_kind,v_price.id,p_scope_hash,p_reason,p_amount,p_expires)
    returning * into v_quote;
  return to_jsonb(v_quote);
end $$;

create or replace function payment_api.billing_quote_accept(p_quote uuid,p_actor uuid,p_tenants text[])
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_quote billing.quotes; v_revenue uuid; v_tx uuid;
begin
  select * into v_quote from billing.quotes where id=p_quote for update;
  if not found or not billing.can_use(v_quote.account_id,p_actor,p_tenants) then
    raise exception 'quote access denied';
  end if;
  if v_quote.expires_at<=now() and v_quote.accepted_at is null then raise exception 'quote expired'; end if;
  insert into billing.accounts(owner_kind,owner_ref) values('system','revenue')
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into v_revenue from billing.accounts where owner_kind='system'
    and owner_ref='revenue' and unit='CREDITS';
  v_tx:=billing.post_transfer('spend','quote:'||p_quote::text,v_quote.account_id,v_revenue,
    v_quote.credits_amount,false);
  update billing.quotes set accepted_at=coalesce(accepted_at,now()) where id=p_quote;
  return jsonb_build_object('quoteId',p_quote,'transactionId',v_tx,'credits',v_quote.credits_amount);
end $$;

revoke all on all tables in schema billing from public;
revoke all on all functions in schema billing from public;
revoke all on function payment_api.billing_wallets(uuid,text[]),
  payment_api.billing_wallet_history(uuid,uuid,text[],integer),
  payment_api.billing_rate(text),
  payment_api.billing_publish_rate(text,bigint,bigint,text,timestamptz),
  payment_api.billing_publish_service_price(text,bigint,text,timestamptz),
  payment_api.billing_quote_create(uuid,uuid,text[],text,text,text,bigint,timestamptz,text,boolean),
  payment_api.billing_quote_accept(uuid,uuid,text[]) from public;
grant execute on function payment_api.billing_wallets(uuid,text[]),
  payment_api.billing_wallet_history(uuid,uuid,text[],integer),
  payment_api.billing_rate(text) to payment_app_ro;
grant execute on function payment_api.billing_publish_rate(text,bigint,bigint,text,timestamptz),
  payment_api.billing_publish_service_price(text,bigint,text,timestamptz),
  payment_api.billing_quote_create(uuid,uuid,text[],text,text,text,bigint,timestamptz,text,boolean),
  payment_api.billing_quote_accept(uuid,uuid,text[]) to payment_app_rw;
notify pgrst,'reload schema';
commit;
