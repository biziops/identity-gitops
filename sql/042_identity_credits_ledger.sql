-- Apply to re8ch_identity as supabase_admin, after the identity core migrations.
-- Credits are service-only accounting units; this schema does not issue a token.
begin;
create extension if not exists pgcrypto with schema public;
create schema if not exists credits;

do $$ begin
  if not exists (select 1 from pg_roles where rolname='credits_worker') then
    create role credits_worker nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname='credits_pricing_admin') then
    create role credits_pricing_admin nologin;
  end if;
end $$;
grant credits_worker to authenticator;
grant credits_worker to identity_ro_authenticator;
grant credits_pricing_admin to authenticator;

create table if not exists credits.wallets (
  id uuid primary key default gen_random_uuid(),
  owner_kind text not null check (owner_kind in ('personal','organization','system')),
  user_id uuid references auth.users(id) on delete restrict,
  tenant_ref text references core.organizations(tenant_ref) on delete restrict,
  system_name text,
  balance bigint not null default 0,
  created_at timestamptz not null default now(),
  check ((owner_kind='personal' and user_id is not null and tenant_ref is null and system_name is null)
      or (owner_kind='organization' and tenant_ref is not null and user_id is null and system_name is null)
      or (owner_kind='system' and system_name is not null and user_id is null and tenant_ref is null))
);
create unique index if not exists credits_wallet_user on credits.wallets(user_id) where owner_kind='personal';
create unique index if not exists credits_wallet_tenant on credits.wallets(tenant_ref) where owner_kind='organization';
create unique index if not exists credits_wallet_system on credits.wallets(system_name) where owner_kind='system';
insert into credits.wallets(owner_kind,system_name) values ('system','issuance'),('system','revenue')
on conflict do nothing;

create table if not exists credits.purchase_rates (
  id uuid primary key default gen_random_uuid(),
  currency text not null check (currency in ('CNY','USD')),
  credits_numerator bigint not null check (credits_numerator between 1 and 1000000000),
  minor_denominator bigint not null check (minor_denominator between 1 and 1000000000),
  source_ref text not null,
  effective_at timestamptz not null,
  published_at timestamptz not null default now(),
  unique(currency,effective_at)
);
create table if not exists credits.topups (
  id uuid primary key default gen_random_uuid(),
  wallet_id uuid not null references credits.wallets(id),
  payer_id uuid not null references auth.users(id),
  amount_minor bigint not null check (amount_minor > 0),
  currency text not null check (currency in ('CNY','USD')),
  rate_id uuid not null references credits.purchase_rates(id),
  credits_amount bigint not null check (credits_amount > 0),
  idempotency_key text not null,
  payment_id uuid unique,
  credited_at timestamptz,
  created_at timestamptz not null default now(),
  unique(payer_id,idempotency_key)
);
create table if not exists credits.refunds (
  refund_ref text primary key,
  topup_id uuid not null references credits.topups(id),
  amount_minor bigint not null check (amount_minor > 0),
  credits_reversed bigint not null check (credits_reversed >= 0),
  created_at timestamptz not null default now()
);
create table if not exists credits.service_prices (
  id uuid primary key default gen_random_uuid(),
  service_ref text not null,
  credits_amount bigint not null check (credits_amount > 0),
  source_ref text not null,
  effective_at timestamptz not null,
  published_at timestamptz not null default now(),
  unique(service_ref,effective_at)
);
create table if not exists credits.quotes (
  id uuid primary key default gen_random_uuid(),
  wallet_id uuid not null references credits.wallets(id),
  service_ref text not null,
  kind text not null check (kind in ('standard','custom')),
  price_id uuid references credits.service_prices(id),
  scope_hash text not null check (scope_hash ~ '^[0-9a-f]{64}$'),
  adjustment_reason text,
  credits_amount bigint not null check (credits_amount > 0),
  expires_at timestamptz not null,
  accepted_at timestamptz,
  created_at timestamptz not null default now(),
  check ((kind='standard' and price_id is not null) or (kind='custom' and adjustment_reason is not null))
);
create table if not exists credits.transactions (
  sequence_no bigint generated always as identity unique,
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('topup','spend','reversal')),
  source_ref text not null,
  payment_id uuid,
  created_at timestamptz not null default now(),
  previous_hash bytea,
  entry_hash bytea not null,
  unique(kind,source_ref)
);
create table if not exists credits.entries (
  transaction_id uuid not null references credits.transactions(id),
  wallet_id uuid not null references credits.wallets(id),
  amount bigint not null check (amount <> 0),
  primary key(transaction_id,wallet_id)
);
create index if not exists credits_entries_wallet on credits.entries(wallet_id,transaction_id);

create or replace function credits.no_mutation() returns trigger language plpgsql as $$
begin raise exception 'credits journal is append only'; end $$;
drop trigger if exists credits_transactions_immutable on credits.transactions;
create trigger credits_transactions_immutable before update or delete on credits.transactions
for each row execute function credits.no_mutation();
drop trigger if exists credits_entries_immutable on credits.entries;
create trigger credits_entries_immutable before update or delete on credits.entries
for each row execute function credits.no_mutation();
drop trigger if exists credits_rates_immutable on credits.purchase_rates;
create trigger credits_rates_immutable before update or delete on credits.purchase_rates
for each row execute function credits.no_mutation();
drop trigger if exists credits_prices_immutable on credits.service_prices;
create trigger credits_prices_immutable before update or delete on credits.service_prices
for each row execute function credits.no_mutation();

create or replace function credits.post(p_kind text,p_ref text,p_payment uuid,p_from uuid,p_to uuid,p_amount bigint,p_allow_negative boolean)
returns uuid language plpgsql security definer set search_path=credits,pg_catalog,public,pg_temp as $$
declare v_id uuid; v_prev bytea; v_balance bigint;
begin
  if p_amount<=0 or p_from=p_to then raise exception 'invalid transfer'; end if;
  perform pg_advisory_xact_lock(hashtextextended('re8ch-credits-journal-v1',0));
  select id into v_id from credits.transactions where kind=p_kind and source_ref=p_ref;
  if found then
    if not exists(select 1 from credits.entries where transaction_id=v_id and wallet_id=p_from and amount=-p_amount)
       or not exists(select 1 from credits.entries where transaction_id=v_id and wallet_id=p_to and amount=p_amount)
       or (select payment_id is distinct from p_payment from credits.transactions where id=v_id) then
      raise exception 'transaction idempotency conflict';
    end if;
    return v_id;
  end if;
  perform 1 from credits.wallets where id in (p_from,p_to) order by id for update;
  if (select count(*) from credits.wallets where id in (p_from,p_to))<>2 then raise exception 'wallet missing'; end if;
  select balance into v_balance from credits.wallets where id=p_from;
  if not p_allow_negative and v_balance<p_amount then raise exception 'insufficient credits'; end if;
  select entry_hash into v_prev from credits.transactions order by sequence_no desc limit 1;
  v_id:=gen_random_uuid();
  insert into credits.transactions(id,kind,source_ref,payment_id,previous_hash,entry_hash)
  values(v_id,p_kind,p_ref,p_payment,v_prev,digest(
    're8ch.credits.v1|'||v_id::text||'|'||p_kind||'|'||p_ref||'|'||p_from::text||'|'||p_to::text||'|'||p_amount::text||'|'||encode(coalesce(v_prev,''::bytea),'hex'),'sha256'));
  insert into credits.entries values (v_id,p_from,-p_amount),(v_id,p_to,p_amount);
  update credits.wallets set balance=balance-p_amount where id=p_from;
  update credits.wallets set balance=balance+p_amount where id=p_to;
  return v_id;
end $$;

create or replace function credits.can_use(p_wallet uuid,p_actor uuid,p_manage boolean)
returns boolean language sql stable security definer set search_path=credits,core,pg_catalog,pg_temp as $$
  select exists (
    select 1 from credits.wallets w where w.id=p_wallet and
    ((w.owner_kind='personal' and w.user_id=p_actor) or
     (w.owner_kind='organization' and exists (
       select 1 from core.organization_members m join core.organizations o using(tenant_ref)
       where m.tenant_ref=w.tenant_ref and m.user_id=p_actor and m.status='active' and o.status='active'
         and (not p_manage or m.role in ('owner','admin','billing')))))
  )
$$;

create or replace function api.credits_wallet_ensure(p_owner_kind text,p_tenant_ref text default null)
returns jsonb language plpgsql security definer set search_path=credits,core,pg_catalog,pg_temp as $$
declare v_actor uuid:=auth.uid(); v_wallet credits.wallets;
begin
  if v_actor is null then raise exception 'authentication required'; end if;
  if p_owner_kind='personal' then
    insert into credits.wallets(owner_kind,user_id) values('personal',v_actor)
      on conflict do nothing;
    select * into v_wallet from credits.wallets where owner_kind='personal' and user_id=v_actor;
  elsif p_owner_kind='organization' then
    if not exists(select 1 from core.organization_members m join core.organizations o using(tenant_ref)
      where m.tenant_ref=p_tenant_ref and m.user_id=v_actor and m.status='active'
        and m.role in ('owner','admin','billing') and o.status='active') then
      raise exception 'organization billing access denied';
    end if;
    insert into credits.wallets(owner_kind,tenant_ref) values('organization',p_tenant_ref)
      on conflict do nothing;
    select * into v_wallet from credits.wallets where owner_kind='organization' and tenant_ref=p_tenant_ref;
  else raise exception 'invalid wallet kind'; end if;
  return jsonb_build_object('id',v_wallet.id,'ownerKind',v_wallet.owner_kind,
    'ownerRef',coalesce(v_wallet.user_id::text,v_wallet.tenant_ref),'balance',v_wallet.balance);
end $$;

create or replace function api.credits_wallets() returns jsonb
language sql stable security definer set search_path=credits,core,pg_catalog,pg_temp as $$
  select jsonb_build_object('wallets',coalesce(jsonb_agg(jsonb_build_object('id',w.id,'ownerKind',w.owner_kind,
    'ownerRef',coalesce(w.user_id::text,w.tenant_ref),'balance',w.balance) order by w.owner_kind,w.created_at),'[]'::jsonb))
  from credits.wallets w where credits.can_use(w.id,auth.uid(),false)
$$;
create or replace function api.credits_history(p_wallet uuid,p_limit integer default 50) returns jsonb
language plpgsql stable security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_rows jsonb;
begin
  if not credits.can_use(p_wallet,auth.uid(),false) then raise exception 'wallet access denied'; end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb) into v_rows from (
    select t.id,t.kind,t.source_ref,t.payment_id,t.created_at,e.amount,
      encode(t.entry_hash,'hex') as entry_hash
    from credits.entries e join credits.transactions t on t.id=e.transaction_id
    where e.wallet_id=p_wallet order by t.created_at desc limit least(greatest(coalesce(p_limit,50),1),100)
  ) x;
  return jsonb_build_object('entries',v_rows);
end $$;
create or replace function api.credits_rate(p_currency text) returns jsonb
language sql stable security definer set search_path=credits,pg_catalog,pg_temp as $$
  select to_jsonb(r) from credits.purchase_rates r
  where r.currency=upper(p_currency) and r.effective_at<=now()
  order by r.effective_at desc limit 1
$$;
create or replace function api.credits_publish_rate(p_currency text,p_numerator bigint,p_denominator bigint,
  p_source_ref text,p_effective_at timestamptz) returns jsonb
language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_rate credits.purchase_rates;
begin
  if current_setting('request.jwt.claim.role',true)<>'credits_pricing_admin' then raise exception 'pricing admin only'; end if;
  if upper(p_currency) not in ('CNY','USD') or p_numerator not between 1 and 1000000000
    or p_denominator not between 1 and 1000000000
    or nullif(trim(p_source_ref),'') is null or p_effective_at<now()-interval '1 minute' then
    raise exception 'invalid purchase rate';
  end if;
  insert into credits.purchase_rates(currency,credits_numerator,minor_denominator,source_ref,effective_at)
    values(upper(p_currency),p_numerator,p_denominator,p_source_ref,p_effective_at)
    returning * into v_rate;
  return to_jsonb(v_rate);
end $$;
create or replace function api.credits_publish_service_price(p_service_ref text,p_amount bigint,p_source_ref text,
  p_effective_at timestamptz) returns jsonb
language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_price credits.service_prices;
begin
  if current_setting('request.jwt.claim.role',true)<>'credits_pricing_admin' then raise exception 'pricing admin only'; end if;
  if nullif(trim(p_service_ref),'') is null or p_amount<=0 or nullif(trim(p_source_ref),'') is null
    or p_effective_at<now()-interval '1 minute' then raise exception 'invalid service price'; end if;
  insert into credits.service_prices(service_ref,credits_amount,source_ref,effective_at)
    values(p_service_ref,p_amount,p_source_ref,p_effective_at) returning * into v_price;
  return to_jsonb(v_price);
end $$;
create or replace function api.credits_topup_prepare(p_wallet uuid,p_amount_minor bigint,p_currency text,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_rate credits.purchase_rates; v_order credits.topups; v_actor uuid:=auth.uid();
begin
  if v_actor is null or not credits.can_use(p_wallet,v_actor,true) then raise exception 'wallet access denied'; end if;
  if p_amount_minor<=0 or p_amount_minor>100000000 or length(p_idempotency_key)<8 then raise exception 'invalid topup'; end if;
  select * into v_rate from credits.purchase_rates where currency=upper(p_currency)
    and effective_at<=now() order by effective_at desc limit 1;
  if not found then raise exception 'purchase rate unavailable'; end if;
  insert into credits.topups(wallet_id,payer_id,amount_minor,currency,rate_id,credits_amount,idempotency_key)
  values(p_wallet,v_actor,p_amount_minor,v_rate.currency,v_rate.id,
    floor(p_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator)::bigint,p_idempotency_key)
  on conflict(payer_id,idempotency_key) do nothing;
  select * into v_order from credits.topups where payer_id=v_actor and idempotency_key=p_idempotency_key;
  if v_order.wallet_id<>p_wallet or v_order.amount_minor<>p_amount_minor or v_order.currency<>upper(p_currency) then
    raise exception 'idempotency conflict';
  end if;
  return jsonb_build_object('orderId',v_order.id,'walletId',v_order.wallet_id,'amountMinor',v_order.amount_minor,
    'currency',v_order.currency,'credits',v_order.credits_amount,'rateId',v_order.rate_id,
    'paymentId',v_order.payment_id,'status',case when v_order.credited_at is not null then 'credited' else 'pending' end);
end $$;
create or replace function api.credits_topup_bind(p_order uuid,p_payment uuid)
returns void language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
begin
  if current_setting('request.jwt.claim.role',true)<>'credits_worker' then raise exception 'worker only'; end if;
  update credits.topups set payment_id=p_payment where id=p_order and (payment_id is null or payment_id=p_payment);
  if not found then raise exception 'topup binding conflict'; end if;
end $$;
create or replace function api.credits_topup_post(p_order uuid,p_payment uuid,p_payer uuid,p_amount_minor bigint,p_currency text)
returns jsonb language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_order credits.topups; v_issuance uuid; v_tx uuid;
begin
  if current_setting('request.jwt.claim.role',true)<>'credits_worker' then raise exception 'worker only'; end if;
  select * into v_order from credits.topups where id=p_order for update;
  if not found or v_order.payment_id is distinct from p_payment or v_order.payer_id<>p_payer
    or v_order.amount_minor<>p_amount_minor or v_order.currency<>upper(p_currency) then raise exception 'payment mismatch'; end if;
  update credits.topups set payment_id=p_payment where id=p_order;
  select id into v_issuance from credits.wallets where system_name='issuance';
  v_tx:=credits.post('topup',p_order::text,p_payment,v_issuance,v_order.wallet_id,v_order.credits_amount,true);
  update credits.topups set credited_at=coalesce(credited_at,now()) where id=p_order;
  return jsonb_build_object('transactionId',v_tx,'credits',v_order.credits_amount,'walletId',v_order.wallet_id);
end $$;
create or replace function api.credits_topup_reverse(p_order uuid,p_payment uuid,p_ref text,p_refund_minor bigint)
returns uuid language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_order credits.topups; v_issuance uuid; v_prior_minor bigint; v_prior_credits bigint; v_delta bigint; v_tx uuid;
begin
  if current_setting('request.jwt.claim.role',true)<>'credits_worker' then raise exception 'worker only'; end if;
  select * into v_order from credits.topups where id=p_order for update;
  if not found or v_order.payment_id<>p_payment or v_order.credited_at is null then raise exception 'topup not credited'; end if;
  if p_refund_minor<=0 or nullif(p_ref,'') is null then raise exception 'invalid reversal'; end if;
  if exists(select 1 from credits.refunds where refund_ref=p_ref) then
    if not exists(select 1 from credits.refunds where refund_ref=p_ref and topup_id=p_order and amount_minor=p_refund_minor) then
      raise exception 'refund idempotency conflict';
    end if;
    select id into v_tx from credits.transactions where kind='reversal' and source_ref=p_ref;
    return v_tx;
  end if;
  select coalesce(sum(amount_minor),0),coalesce(sum(credits_reversed),0) into v_prior_minor,v_prior_credits
    from credits.refunds where topup_id=p_order;
  if v_prior_minor+p_refund_minor>v_order.amount_minor then raise exception 'refund exceeds payment'; end if;
  v_delta:=floor((v_prior_minor+p_refund_minor)::numeric*v_order.credits_amount/v_order.amount_minor)::bigint-v_prior_credits;
  insert into credits.refunds(refund_ref,topup_id,amount_minor,credits_reversed)
    values(p_ref,p_order,p_refund_minor,v_delta);
  if v_delta=0 then return null; end if;
  select id into v_issuance from credits.wallets where system_name='issuance';
  v_tx:=credits.post('reversal',p_ref,p_payment,v_order.wallet_id,v_issuance,v_delta,true);
  return v_tx;
end $$;
create or replace function api.credits_quote_create(p_wallet uuid,p_service text,p_kind text,p_scope_hash text,
  p_amount bigint,p_expires timestamptz,p_reason text default null)
returns jsonb language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_price credits.service_prices; v_quote credits.quotes; v_actor uuid:=auth.uid();
begin
  if p_kind='custom' and current_setting('request.jwt.claim.role',true)='credits_worker' then
    v_actor:=nullif(current_setting('request.jwt.claim.actor_id',true),'')::uuid;
  end if;
  if v_actor is null or not credits.can_use(p_wallet,v_actor,true) then raise exception 'wallet access denied'; end if;
  if p_expires<=now() or p_expires>now()+interval '30 days' or p_scope_hash !~ '^[0-9a-f]{64}$' then raise exception 'invalid quote'; end if;
  if p_kind='standard' then
    select * into v_price from credits.service_prices where service_ref=p_service and effective_at<=now()
      order by effective_at desc limit 1;
    if not found then raise exception 'service price unavailable'; end if;
    p_amount:=v_price.credits_amount;
  elsif p_kind='custom' then
    if current_setting('request.jwt.claim.role',true)<>'credits_worker' or p_amount<=0 or nullif(trim(p_reason),'') is null then
      raise exception 'custom quote requires approved service';
    end if;
  else raise exception 'invalid quote kind'; end if;
  insert into credits.quotes(wallet_id,service_ref,kind,price_id,scope_hash,adjustment_reason,credits_amount,expires_at)
    values(p_wallet,p_service,p_kind,v_price.id,p_scope_hash,p_reason,p_amount,p_expires) returning * into v_quote;
  return to_jsonb(v_quote);
end $$;
create or replace function api.credits_quote_accept(p_quote uuid) returns jsonb
language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_quote credits.quotes; v_revenue uuid; v_tx uuid;
begin
  select * into v_quote from credits.quotes where id=p_quote for update;
  if not found or not credits.can_use(v_quote.wallet_id,auth.uid(),true) then raise exception 'quote access denied'; end if;
  if v_quote.expires_at<=now() and v_quote.accepted_at is null then raise exception 'quote expired'; end if;
  select id into v_revenue from credits.wallets where system_name='revenue';
  v_tx:=credits.post('spend',p_quote::text,null,v_quote.wallet_id,v_revenue,v_quote.credits_amount,false);
  update credits.quotes set accepted_at=coalesce(accepted_at,now()) where id=p_quote;
  return jsonb_build_object('quoteId',p_quote,'transactionId',v_tx,'credits',v_quote.credits_amount);
end $$;

revoke all on schema credits from public,anon,authenticated;
revoke all on all tables in schema credits from public,anon,authenticated,credits_worker;
revoke all on all functions in schema credits from public,anon,authenticated,credits_worker;
revoke all on function api.credits_wallets(),api.credits_history(uuid,integer),api.credits_rate(text),
  api.credits_wallet_ensure(text,text),
  api.credits_publish_rate(text,bigint,bigint,text,timestamptz),
  api.credits_publish_service_price(text,bigint,text,timestamptz),
  api.credits_topup_prepare(uuid,bigint,text,text),api.credits_topup_bind(uuid,uuid),
  api.credits_topup_post(uuid,uuid,uuid,bigint,text),api.credits_topup_reverse(uuid,uuid,text,bigint),
  api.credits_quote_create(uuid,text,text,text,bigint,timestamptz,text),api.credits_quote_accept(uuid)
  from public,anon;
grant usage on schema api to authenticated,credits_worker;
grant execute on function api.credits_wallets(),api.credits_history(uuid,integer),api.credits_rate(text),
  api.credits_wallet_ensure(text,text),
  api.credits_topup_prepare(uuid,bigint,text,text),api.credits_quote_create(uuid,text,text,text,bigint,timestamptz,text),
  api.credits_quote_accept(uuid) to authenticated;
grant execute on function api.credits_topup_bind(uuid,uuid),api.credits_topup_post(uuid,uuid,uuid,bigint,text),
  api.credits_topup_reverse(uuid,uuid,text,bigint),
  api.credits_quote_create(uuid,text,text,text,bigint,timestamptz,text) to credits_worker;
grant execute on function api.credits_publish_rate(text,bigint,bigint,text,timestamptz),
  api.credits_publish_service_price(text,bigint,text,timestamptz) to credits_pricing_admin;
grant execute on function credits.can_use(uuid,uuid,boolean) to authenticated,credits_worker;
grant execute on function credits.post(text,text,uuid,uuid,uuid,bigint,boolean) to credits_worker;
alter schema credits owner to supabase_admin;
notify pgrst,'reload schema';
commit;
