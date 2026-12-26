-- Target re8ch_billing after 054. Requires a PG18-compatible omni_ledger build
-- to be installed on every database node before this migration is applied.
-- The fresh billing rollout must still have no native journal rows: this
-- migration deliberately establishes OmniLedger as the only balance authority.
begin transaction isolation level serializable;

-- omni_ledger links against the core omni runtime but its generated control
-- file does not declare that runtime extension as a SQL-level requirement.
create extension if not exists omni cascade;
create extension if not exists omni_ledger cascade;

-- identity_type publishes operators in public by default. Security-definer
-- billing functions intentionally exclude public from search_path, so publish
-- the account identity equality operator alongside the ledger objects too.
do $$
begin
  if to_regoperator('omni_ledger.=(omni_ledger.account_id,omni_ledger.account_id)') is null then
    execute 'create operator omni_ledger.= (
      leftarg=omni_ledger.account_id,
      rightarg=omni_ledger.account_id,
      function=omni_ledger.account_id_eq
    )';
  end if;
end $$;

-- PostgREST starts one transaction per RPC. The login role setting makes the
-- outer transaction Serializable before OmniLedger sees its first statement.
alter role payment_pgrst set default_transaction_isolation='serializable';
alter role re8ch_commerce_pgrst set default_transaction_isolation='serializable';

do $$
begin
  if exists(select 1 from billing.transactions) or exists(select 1 from billing.entries) then
    raise exception 'native billing journal is not empty; reconcile before OmniLedger cutover';
  end if;
end $$;

create table billing.omni_ledgers (
  unit text primary key check (unit = 'CREDITS'),
  -- Keep extension identity types behind the adapter boundary. OmniLedger's
  -- generated identity types are binary-compatible with UUID, but their
  -- installation namespace is an implementation detail of the pinned build.
  ledger_id uuid not null unique
);

insert into omni_ledger.ledgers default values;
insert into billing.omni_ledgers(unit,ledger_id)
select 'CREDITS',id::uuid from omni_ledger.ledgers order by id desc limit 1
on conflict(unit) do nothing;

create table billing.omni_accounts (
  billing_account_id uuid primary key references billing.accounts(id),
  omni_account_id uuid not null unique,
  created_at timestamptz not null default now()
);

create table billing.omni_transfer_refs (
  source_ref text primary key,
  kind text not null check (kind in ('purchase','refund','reserve','settle','release','usage','adjustment')),
  transfer_id uuid not null unique,
  debit_billing_account_id uuid not null references billing.accounts(id),
  credit_billing_account_id uuid not null references billing.accounts(id),
  amount bigint not null check (amount > 0),
  created_at timestamptz not null default now()
);

create or replace function billing.ensure_omni_account(p_account uuid)
returns uuid
language plpgsql security definer
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare v_ledger uuid; v_omni uuid; v_owner_kind text; v_owner_ref text;
begin
  select omni_account_id into v_omni from billing.omni_accounts where billing_account_id=p_account;
  if found then return v_omni; end if;
  select owner_kind,owner_ref into v_owner_kind,v_owner_ref from billing.accounts where id=p_account and unit='CREDITS' for update;
  if not found then raise exception 'billing account missing'; end if;
  select ledger_id into v_ledger from billing.omni_ledgers where unit='CREDITS';
  if v_owner_kind='system' and v_owner_ref='issuance' then
    insert into omni_ledger.accounts(ledger_id,debits_allowed_to_exceed_credits,credits_allowed_to_exceed_debits)
      select id,true,false from omni_ledger.ledgers where id::uuid=v_ledger
      returning id::uuid into v_omni;
  else
    insert into omni_ledger.accounts(ledger_id,debits_allowed_to_exceed_credits,credits_allowed_to_exceed_debits)
      select id,false,true from omni_ledger.ledgers where id::uuid=v_ledger
      returning id::uuid into v_omni;
  end if;
  insert into billing.omni_accounts values(p_account,v_omni,now());
  return v_omni;
end $$;

create or replace function billing.omni_balance(p_account uuid)
returns bigint language sql stable security definer
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
  select coalesce((select b.balance::bigint
    from billing.omni_accounts m join omni_ledger.account_balances b on b.account_id::uuid=m.omni_account_id
    where m.billing_account_id=p_account),0)
$$;

create or replace function billing.omni_post(p_kind text,p_source_ref text,p_from uuid,p_to uuid,p_amount bigint)
returns uuid language plpgsql security definer
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare v_existing billing.omni_transfer_refs; v_from uuid; v_to uuid;
  v_transfer uuid;
begin
  if current_setting('transaction_isolation')<>'serializable' then
    raise exception 'OmniLedger postings require a serializable transaction';
  end if;
  if p_kind not in ('purchase','refund','reserve','settle','release','usage','adjustment')
    or nullif(trim(p_source_ref),'') is null or p_from is null or p_to is null or p_from=p_to or p_amount<=0 then
    raise exception 'invalid OmniLedger transfer';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billing-omni:'||p_source_ref,0));
  select * into v_existing from billing.omni_transfer_refs where source_ref=p_source_ref;
  if found then
    if v_existing.kind<>p_kind or v_existing.debit_billing_account_id<>p_from
      or v_existing.credit_billing_account_id<>p_to or v_existing.amount<>p_amount then
      raise exception 'OmniLedger transfer idempotency conflict';
    end if;
    return v_existing.transfer_id::uuid;
  end if;
  v_from:=billing.ensure_omni_account(p_from); v_to:=billing.ensure_omni_account(p_to);
  insert into omni_ledger.transfers(debit_account_id,credit_account_id,amount)
    select debit_account.id,credit_account.id,p_amount
    from omni_ledger.accounts debit_account, omni_ledger.accounts credit_account
    where debit_account.id::uuid=v_from and credit_account.id::uuid=v_to
    returning id::uuid into v_transfer;
  insert into billing.omni_transfer_refs(source_ref,kind,transfer_id,debit_billing_account_id,credit_billing_account_id,amount)
    values(p_source_ref,p_kind,v_transfer,p_from,p_to,p_amount);
  return v_transfer::uuid;
end $$;

-- Preserve the existing RPC contract while changing its sole authority.
create or replace function billing.post_transfer(p_kind text,p_source_ref text,p_from uuid,p_to uuid,
  p_amount bigint,p_allow_negative boolean default false,p_created_at timestamptz default null)
returns uuid language plpgsql security definer
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
begin
  -- OmniLedger account policy, rather than a caller-controlled flag, decides
  -- whether a debit may exceed available credits. Only the issuance account
  -- is created with that ability; customer and tenant accounts never are.
  return billing.omni_post(case
      when p_kind in ('purchase','refund') then p_kind
      when p_kind='spend' then 'settle'
      else 'adjustment'
    end,
    p_source_ref,p_from,p_to,p_amount);
end $$;

create or replace function payment_api.billing_ready()
returns jsonb language sql stable security definer
set search_path=billing,omni_ledger,payment,pg_catalog,pg_temp as $$
  select jsonb_build_object('ok',to_regclass('billing.accounts') is not null
    and to_regclass('billing.omni_transfer_refs') is not null
    and to_regclass('omni_ledger.transfers') is not null
    and to_regclass('billing.services') is not null
    and to_regclass('payment.payments') is not null)
$$;

create or replace function payment_api.billing_wallet_ensure(p_owner_kind text,p_owner_ref text)
returns jsonb language plpgsql security definer
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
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
  perform billing.ensure_omni_account(v_account.id);
  return jsonb_build_object('id',v_account.id,'ownerKind',v_account.owner_kind,
    'ownerRef',v_account.owner_ref,'balance',billing.omni_balance(v_account.id));
end $$;

create or replace function payment_api.billing_wallet_get(p_account uuid)
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  select coalesce((select jsonb_build_object('id',a.id,'ownerKind',a.owner_kind,
    'ownerRef',a.owner_ref,'balance',billing.omni_balance(a.id))
  from billing.accounts a where a.id=p_account and a.owner_kind in ('personal','organization')),'{}'::jsonb)
$$;

create or replace function payment_api.billing_wallets(p_actor uuid,p_tenants text[])
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  select jsonb_build_object('wallets',coalesce(jsonb_agg(jsonb_build_object(
    'id',a.id,'ownerKind',a.owner_kind,'ownerRef',a.owner_ref,'balance',billing.omni_balance(a.id))
    order by a.owner_kind,a.created_at),'[]'::jsonb))
  from billing.accounts a where billing.can_use(a.id,p_actor,p_tenants)
$$;

create or replace function payment_api.billing_wallet_history(p_account uuid,p_actor uuid,
  p_tenants text[],p_limit integer default 50)
returns jsonb language plpgsql stable security definer
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare v_rows jsonb;
begin
  if not billing.can_use(p_account,p_actor,p_tenants) then raise exception 'wallet access denied'; end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb) into v_rows from (
    select r.transfer_id::uuid as id,r.kind,r.source_ref,r.created_at,
      case when r.credit_billing_account_id=p_account then r.amount else -r.amount end as amount
    from billing.omni_transfer_refs r
    where r.debit_billing_account_id=p_account or r.credit_billing_account_id=p_account
    order by r.created_at desc
    limit least(greatest(coalesce(p_limit,50),1),100)
  ) x;
  return jsonb_build_object('entries',v_rows);
end $$;

create table billing.services (
  service_ref text primary key check (service_ref ~ '^[a-z0-9][a-z0-9._/-]{2,127}$'),
  owner_tenant_ref text not null,
  service_kind text not null check (service_kind in ('platform','software')),
  name text not null check (length(trim(name)) between 1 and 120),
  description text not null default '' check (length(description)<=2000),
  endpoint_ref text not null check (length(endpoint_ref) between 1 and 500),
  pricing_mode text not null check (pricing_mode in ('fixed','metered','fixed_and_metered')),
  lifecycle text not null default 'published' check (lifecycle in ('published','paused','retired')),
  provider_healthy boolean not null default false,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table billing.price_versions (
  id uuid primary key default gen_random_uuid(),
  service_ref text not null references billing.services(service_ref),
  version bigint generated always as identity,
  currency text not null default 'CNY' check (currency='CNY'),
  fixed_amount_minor bigint check (fixed_amount_minor is null or fixed_amount_minor>0),
  source_ref text not null,
  -- now() is the transaction timestamp, so a freshly published price is
  -- immediately selectable by another RPC invoked in the same transaction.
  effective_at timestamptz not null default now(),
  published_by uuid,
  published_at timestamptz not null default now(),
  unique(service_ref,effective_at)
);

create table billing.price_components (
  price_version_id uuid not null references billing.price_versions(id),
  meter_code text not null check (meter_code ~ '^[a-z][a-z0-9_]{1,63}$'),
  display_unit text not null check (length(display_unit) between 1 and 80),
  bundle_quantity numeric(30,9) not null check (bundle_quantity>0),
  amount_minor bigint not null check (amount_minor>0),
  primary key(price_version_id,meter_code)
);

create or replace function billing.reject_pricing_mutation() returns trigger
language plpgsql as $$ begin raise exception 'published price versions are immutable'; end $$;
create trigger price_versions_immutable before update or delete on billing.price_versions
  for each row execute function billing.reject_pricing_mutation();
create trigger price_components_immutable before update or delete on billing.price_components
  for each row execute function billing.reject_pricing_mutation();

create table billing.service_quotes (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references billing.accounts(id),
  service_ref text not null references billing.services(service_ref),
  price_version_id uuid not null references billing.price_versions(id),
  rate_id uuid not null references billing.purchase_rates(id),
  scope_hash text not null check (scope_hash ~ '^[0-9a-f]{64}$'),
  amount_minor bigint not null check (amount_minor>0),
  credits_amount bigint not null check (credits_amount>0),
  status text not null default 'reserved' check (status in ('reserved','settled','released','expired')),
  reserve_transfer_id uuid not null,
  terminal_transfer_id uuid,
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);

create table billing.usage_events (
  event_id text primary key,
  service_ref text not null references billing.services(service_ref),
  account_id uuid not null references billing.accounts(id),
  meter_code text not null,
  quantity numeric(30,9) not null check (quantity>0),
  period_start timestamptz not null,
  period_end timestamptz not null,
  evidence_sha256 text not null check (evidence_sha256 ~ '^[0-9a-f]{64}$'),
  source_kind text not null check (source_kind in ('platform_gateway','signed_provider')),
  received_at timestamptz not null default now(),
  settled_at timestamptz,
  settlement_attempted_at timestamptz,
  settlement_error text,
  check (period_end>period_start and period_end<=now()+interval '5 minutes')
);

create table billing.usage_charges (
  event_id text primary key references billing.usage_events(event_id),
  price_version_id uuid not null references billing.price_versions(id),
  rate_id uuid not null references billing.purchase_rates(id),
  amount_minor bigint not null check (amount_minor>0),
  credits_amount bigint not null check (credits_amount>0),
  transfer_id uuid not null,
  created_at timestamptz not null default now()
);

create or replace function billing.tenant_can_manage(p_owner text,p_tenants text[])
returns boolean language sql immutable as $$ select p_owner=any(coalesce(p_tenants,array[]::text[])) $$;

create or replace function payment_api.billing_service_register(p_actor uuid,p_manage_tenants text[],p_owner_tenant text,
  p_service_ref text,p_name text,p_description text,p_endpoint_ref text,p_pricing_mode text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services;
begin
  if not billing.tenant_can_manage(p_owner_tenant,p_manage_tenants) then raise exception 'service owner access denied'; end if;
  insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,description,endpoint_ref,pricing_mode,created_by)
    values(p_service_ref,p_owner_tenant,'software',p_name,coalesce(p_description,''),p_endpoint_ref,p_pricing_mode,p_actor)
    returning * into v_service;
  return to_jsonb(v_service);
end $$;

create or replace function payment_api.billing_service_update(p_actor uuid,p_manage_tenants text[],p_service_ref text,
  p_name text,p_description text,p_endpoint_ref text,p_pricing_mode text,p_lifecycle text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services;
begin
  select * into v_service from billing.services where service_ref=p_service_ref for update;
  if not found or not billing.tenant_can_manage(v_service.owner_tenant_ref,p_manage_tenants) then raise exception 'service owner access denied'; end if;
  if v_service.service_kind<>'software' then raise exception 'platform service is pricing-admin managed'; end if;
  update billing.services set name=p_name,description=coalesce(p_description,''),endpoint_ref=p_endpoint_ref,
    pricing_mode=p_pricing_mode,lifecycle=p_lifecycle,updated_at=now() where service_ref=p_service_ref returning * into v_service;
  return to_jsonb(v_service);
end $$;

create or replace function payment_api.billing_service_publish_price(p_actor uuid,p_manage_tenants text[],
  p_service_ref text,p_fixed_amount_minor bigint,p_components jsonb,p_source_ref text,p_pricing_admin boolean default false)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services; v_price billing.price_versions; v_component jsonb;
begin
  select * into v_service from billing.services where service_ref=p_service_ref for update;
  if not found or (not p_pricing_admin and not billing.tenant_can_manage(v_service.owner_tenant_ref,p_manage_tenants)) then
    raise exception 'service pricing access denied';
  end if;
  if nullif(trim(p_source_ref),'') is null or (p_fixed_amount_minor is null and jsonb_array_length(coalesce(p_components,'[]'))=0) then
    raise exception 'price requires a fixed or metered component';
  end if;
  if (v_service.pricing_mode='fixed' and (p_fixed_amount_minor is null or jsonb_array_length(coalesce(p_components,'[]'))<>0))
    or (v_service.pricing_mode='metered' and (p_fixed_amount_minor is not null or jsonb_array_length(coalesce(p_components,'[]'))=0))
    or (v_service.pricing_mode='fixed_and_metered' and (p_fixed_amount_minor is null or jsonb_array_length(coalesce(p_components,'[]'))=0)) then
    raise exception 'price does not match service pricing mode';
  end if;
  insert into billing.price_versions(service_ref,fixed_amount_minor,source_ref,published_by)
    values(p_service_ref,p_fixed_amount_minor,p_source_ref,p_actor) returning * into v_price;
  for v_component in select value from jsonb_array_elements(coalesce(p_components,'[]')) loop
    insert into billing.price_components(price_version_id,meter_code,display_unit,bundle_quantity,amount_minor)
    values(v_price.id,v_component->>'meter_code',v_component->>'display_unit',
      (v_component->>'bundle_quantity')::numeric,(v_component->>'amount_minor')::bigint);
  end loop;
  return jsonb_build_object('price',to_jsonb(v_price),'components',coalesce(p_components,'[]'::jsonb));
end $$;

create or replace function payment_api.billing_service_set_health(p_service_ref text,p_healthy boolean)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services;
begin
  update billing.services set provider_healthy=p_healthy,updated_at=now()
    where service_ref=p_service_ref returning * into v_service;
  if not found then raise exception 'service not found'; end if;
  return to_jsonb(v_service);
end $$;

create or replace function payment_api.billing_services_list(p_actor uuid,p_tenants text[])
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  with current_prices as (
    select distinct on (service_ref) * from billing.price_versions where effective_at<=now()
    order by service_ref,effective_at desc
  )
  select jsonb_build_object('items',coalesce(jsonb_agg(jsonb_build_object(
    'service_ref',s.service_ref,'owner_tenant_ref',s.owner_tenant_ref,'service_kind',s.service_kind,
    'name',s.name,'description',s.description,'endpoint_ref',s.endpoint_ref,'pricing_mode',s.pricing_mode,
    'lifecycle',s.lifecycle,'provider_healthy',s.provider_healthy,'purchasable',s.lifecycle='published' and s.provider_healthy,
    'can_manage',billing.tenant_can_manage(s.owner_tenant_ref,p_tenants),
    'price',case when p.id is null then null else jsonb_build_object('id',p.id,'version',p.version,
      'currency',p.currency,'fixed_amount_minor',p.fixed_amount_minor,'effective_at',p.effective_at,
      'components',coalesce((select jsonb_agg(to_jsonb(c) - 'price_version_id' order by c.meter_code)
        from billing.price_components c where c.price_version_id=p.id),'[]'::jsonb)) end)
    order by s.service_kind,s.service_ref),'[]'::jsonb))
  from billing.services s left join current_prices p on p.service_ref=s.service_ref
  where s.lifecycle<>'retired' or billing.tenant_can_manage(s.owner_tenant_ref,p_tenants)
$$;

create or replace function payment_api.billing_service_quote_reserve(p_account uuid,p_actor uuid,p_tenants text[],
  p_service_ref text,p_scope_hash text,p_expires timestamptz)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services; v_price billing.price_versions; v_rate billing.purchase_rates;
  v_escrow uuid; v_quote billing.service_quotes; v_credits bigint; v_transfer uuid;
begin
  if not billing.can_use(p_account,p_actor,p_tenants) then raise exception 'wallet access denied'; end if;
  select * into v_service from billing.services where service_ref=p_service_ref;
  if not found or v_service.lifecycle<>'published' or not v_service.provider_healthy then raise exception 'service unavailable'; end if;
  select * into v_price from billing.price_versions where service_ref=p_service_ref and effective_at<=now() order by effective_at desc limit 1;
  if not found or v_price.fixed_amount_minor is null then raise exception 'fixed price unavailable'; end if;
  select * into v_rate from billing.purchase_rates where currency='CNY' and effective_at<=now() order by effective_at desc limit 1;
  if not found then raise exception 'CNY Credits rate unavailable'; end if;
  if p_expires<=now() or p_expires>now()+interval '1 hour' or p_scope_hash !~ '^[0-9a-f]{64}$' then raise exception 'invalid quote'; end if;
  v_credits:=ceil(v_price.fixed_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator)::bigint;
  insert into billing.accounts(owner_kind,owner_ref) values('system','escrow') on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into v_escrow from billing.accounts where owner_kind='system' and owner_ref='escrow' and unit='CREDITS';
  insert into billing.service_quotes(account_id,service_ref,price_version_id,rate_id,scope_hash,amount_minor,credits_amount,
    reserve_transfer_id,expires_at) values(p_account,p_service_ref,v_price.id,v_rate.id,p_scope_hash,v_price.fixed_amount_minor,
    v_credits,'00000000-0000-0000-0000-000000000000',p_expires) returning * into v_quote;
  v_transfer:=billing.omni_post('reserve','quote-reserve:'||v_quote.id::text,p_account,v_escrow,v_credits);
  update billing.service_quotes set reserve_transfer_id=v_transfer where id=v_quote.id returning * into v_quote;
  return to_jsonb(v_quote);
end $$;

create or replace function billing.service_quote_finish(p_quote uuid,p_success boolean)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_quote billing.service_quotes; v_escrow uuid; v_target uuid; v_transfer uuid; v_kind text;
begin
  select * into v_quote from billing.service_quotes where id=p_quote for update;
  if not found then raise exception 'quote not found'; end if;
  if v_quote.status in ('settled','released') then return to_jsonb(v_quote); end if;
  if v_quote.status<>'reserved' then raise exception 'quote is not reserved'; end if;
  select id into v_escrow from billing.accounts where owner_kind='system' and owner_ref='escrow' and unit='CREDITS';
  if p_success then
    insert into billing.accounts(owner_kind,owner_ref) values('system','revenue') on conflict(owner_kind,owner_ref,unit) do nothing;
    select id into v_target from billing.accounts where owner_kind='system' and owner_ref='revenue' and unit='CREDITS'; v_kind:='settle';
  else v_target:=v_quote.account_id; v_kind:='release'; end if;
  v_transfer:=billing.omni_post(v_kind,'quote-'||v_kind||':'||p_quote::text,v_escrow,v_target,v_quote.credits_amount);
  update billing.service_quotes set status=case when p_success then 'settled' else 'released' end,
    terminal_transfer_id=v_transfer where id=p_quote returning * into v_quote;
  return to_jsonb(v_quote);
end $$;

create or replace function payment_api.billing_service_quote_finish(p_quote uuid,p_actor uuid,p_tenants text[],p_success boolean)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_account uuid;
begin
  select account_id into v_account from billing.service_quotes where id=p_quote;
  if not found or not billing.can_use(v_account,p_actor,p_tenants) then raise exception 'quote access denied'; end if;
  return billing.service_quote_finish(p_quote,p_success);
end $$;

create or replace function payment_api.billing_service_quote_finish_internal(p_quote uuid,p_success boolean)
returns jsonb language sql security definer set search_path=billing,pg_catalog,pg_temp as $$
  select billing.service_quote_finish(p_quote,p_success)
$$;

create or replace function payment_api.billing_service_can_consume(p_account uuid,p_service_ref text)
returns jsonb language sql stable security definer
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
  select jsonb_build_object(
    'allowed',coalesce((select s.lifecycle='published' and s.provider_healthy
      and billing.omni_balance(p_account)>0
      from billing.services s
      where s.service_ref=p_service_ref),false),
    'balance',billing.omni_balance(p_account),
    'service_ref',p_service_ref)
$$;

create or replace function payment_api.billing_usage_record(p_event_id text,p_service_ref text,p_account uuid,
  p_meter_code text,p_quantity numeric,p_period_start timestamptz,p_period_end timestamptz,
  p_evidence_sha256 text,p_source_kind text)
returns jsonb language plpgsql security definer
set search_path=billing,pg_catalog,pg_temp as $$
declare v_existing billing.usage_events; v_price billing.price_versions;
begin
  if nullif(trim(p_event_id),'') is null or length(p_event_id)>200
    or p_quantity<=0 or p_period_end<=p_period_start
    or p_period_end>now()+interval '5 minutes'
    or p_evidence_sha256 !~ '^[0-9a-f]{64}$'
    or p_source_kind not in ('platform_gateway','signed_provider') then
    raise exception 'invalid usage event';
  end if;
  select * into v_existing from billing.usage_events where event_id=p_event_id;
  if found then
    if v_existing.service_ref<>p_service_ref or v_existing.account_id<>p_account
      or v_existing.meter_code<>p_meter_code or v_existing.quantity<>p_quantity
      or v_existing.period_start<>p_period_start or v_existing.period_end<>p_period_end
      or v_existing.evidence_sha256<>p_evidence_sha256 or v_existing.source_kind<>p_source_kind then
      raise exception 'usage event idempotency conflict';
    end if;
    return to_jsonb(v_existing);
  end if;
  if not exists(select 1 from billing.services where service_ref=p_service_ref
    and lifecycle='published' and provider_healthy) then raise exception 'service unavailable'; end if;
  select p.* into v_price from billing.price_versions p
    where p.service_ref=p_service_ref and p.effective_at<=p_period_start
    order by p.effective_at desc limit 1;
  if not found or not exists(select 1 from billing.price_components c
    where c.price_version_id=v_price.id and c.meter_code=p_meter_code) then
    raise exception 'meter price unavailable';
  end if;
  insert into billing.usage_events(event_id,service_ref,account_id,meter_code,quantity,
    period_start,period_end,evidence_sha256,source_kind)
  values(p_event_id,p_service_ref,p_account,p_meter_code,p_quantity,
    p_period_start,p_period_end,p_evidence_sha256,p_source_kind)
  returning * into v_existing;
  return to_jsonb(v_existing);
end $$;

create or replace function payment_api.billing_usage_settle_hour(p_before timestamptz,p_limit integer default 500)
returns jsonb language plpgsql security definer
set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare v_event billing.usage_events; v_price billing.price_versions; v_component billing.price_components;
  v_rate billing.purchase_rates; v_revenue uuid; v_amount_minor bigint; v_credits bigint;
  v_transfer uuid; v_settled integer:=0; v_rejected integer:=0;
begin
  if current_setting('transaction_isolation')<>'serializable' then
    raise exception 'usage settlement requires a serializable transaction';
  end if;
  if p_before>date_trunc('hour',now()) or p_before<now()-interval '31 days' then
    raise exception 'invalid settlement window';
  end if;
  insert into billing.accounts(owner_kind,owner_ref) values('system','revenue')
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into v_revenue from billing.accounts where owner_kind='system'
    and owner_ref='revenue' and unit='CREDITS';
  for v_event in select * from billing.usage_events
    where settled_at is null and period_end<=p_before
    order by period_end,event_id
    for update skip locked limit least(greatest(coalesce(p_limit,500),1),2000)
  loop
    begin
      select p.* into strict v_price from billing.price_versions p
        where p.service_ref=v_event.service_ref and p.effective_at<=v_event.period_start
        order by p.effective_at desc limit 1;
      select c.* into strict v_component from billing.price_components c
        where c.price_version_id=v_price.id and c.meter_code=v_event.meter_code;
      select r.* into strict v_rate from billing.purchase_rates r
        where r.currency='CNY' and r.effective_at<=v_event.period_start
        order by r.effective_at desc limit 1;
      v_amount_minor:=ceil(v_event.quantity/v_component.bundle_quantity*v_component.amount_minor)::bigint;
      v_credits:=ceil(v_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator)::bigint;
      v_transfer:=billing.omni_post('usage','usage:'||v_event.event_id,
        v_event.account_id,v_revenue,v_credits);
      insert into billing.usage_charges(event_id,price_version_id,rate_id,amount_minor,credits_amount,transfer_id)
        values(v_event.event_id,v_price.id,v_rate.id,v_amount_minor,v_credits,v_transfer)
        on conflict(event_id) do nothing;
      update billing.usage_events set settled_at=now(),settlement_attempted_at=now(),settlement_error=null
        where event_id=v_event.event_id;
      v_settled:=v_settled+1;
    exception when others then
      update billing.usage_events set settlement_attempted_at=now(),settlement_error=left(sqlerrm,500)
        where event_id=v_event.event_id;
      v_rejected:=v_rejected+1;
    end;
  end loop;
  return jsonb_build_object('settled',v_settled,'rejected',v_rejected,'before',p_before);
end $$;

-- Initial exchange rule: 100 Credits per CNY, expressed as one Credit per fen.
insert into billing.purchase_rates(currency,credits_numerator,minor_denominator,source_ref,effective_at)
select 'CNY',1,1,'marketplace-initial-100-credits-per-cny',now()
where not exists(select 1 from billing.purchase_rates where currency='CNY' and effective_at<=now());

-- Publish every platform offering. Health remains false until its provider and
-- meter acceptance pass, so a published price never implies availability.
insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode,lifecycle,created_by)
values
 ('platform/compute.workload.v1','re8ch','platform','Compute workload','finops:compute-workload','metered','published',null),
 ('platform/storage.volume.v1','re8ch','platform','Persistent volume','finops:storage-volume','metered','published',null),
 ('platform/storage.bucket.v1','re8ch','platform','Object storage','finops:storage-bucket','metered','published',null),
 ('platform/network.tenant.v1','re8ch','platform','Tenant network','finops:network-tenant','metered','published',null),
 ('platform/network.among-clusters.v1','re8ch','platform','Cross-cluster network','finops:network-among-clusters','metered','published',null),
 ('platform/registry.harbor.v1','re8ch','platform','Harbor registry','finops:registry-harbor','metered','published',null),
 ('platform/observability.managed.v1','re8ch','platform','Managed observability','finops:observability-managed','metered','published',null),
 ('platform/database.postgresql.shared.v1','re8ch','platform','Shared PostgreSQL','finops:database-postgresql-shared','metered','published',null),
 ('platform/ai.model-gateway.v1','re8ch','platform','AI model gateway','finops:ai-model-gateway','metered','published',null),
 ('platform/sandbox.runtime.v1','re8ch','platform','Sandbox runtime','finops:sandbox-runtime','metered','published',null)
on conflict(service_ref) do nothing;

do $$
declare v record; v_price uuid;
begin
  for v in select * from (values
    ('platform/compute.workload.v1','cpu_core_hour','vCPU hour',1::numeric),('platform/compute.workload.v1','memory_gib_hour','GiB hour',1),('platform/compute.workload.v1','ephemeral_gib_hour','GiB hour',1),
    ('platform/storage.volume.v1','provisioned_gib_hour','GiB hour',1),
    ('platform/storage.bucket.v1','stored_gib_hour','GiB hour',1),('platform/storage.bucket.v1','object_request','10,000 requests',10000),('platform/storage.bucket.v1','network_egress_gib','GiB',1),
    ('platform/network.tenant.v1','attachment_hour','attachment hour',1),('platform/network.tenant.v1','public_ip_hour','IP hour',1),('platform/network.tenant.v1','network_egress_gib','GiB',1),
    ('platform/network.among-clusters.v1','path_hour','path hour',1),('platform/network.among-clusters.v1','network_egress_gib','GiB',1),
    ('platform/registry.harbor.v1','artifact_gib_hour','GiB hour',1),('platform/registry.harbor.v1','transfer_gib','GiB',1),('platform/registry.harbor.v1','scan','scan',1),
    ('platform/observability.managed.v1','sample_ingested','1,000,000 samples',1000000),('platform/observability.managed.v1','log_gib_ingested','GiB',1),('platform/observability.managed.v1','retained_gib_hour','GiB hour',1),
    ('platform/database.postgresql.shared.v1','provisioned_gib_hour','GiB hour',1),('platform/database.postgresql.shared.v1','connection_hour','connection hour',1),
    ('platform/ai.model-gateway.v1','input_token','1,000,000 tokens',1000000),('platform/ai.model-gateway.v1','output_token','1,000,000 tokens',1000000),('platform/ai.model-gateway.v1','request','1,000 requests',1000),('platform/ai.model-gateway.v1','gpu_hour','GPU hour',1),
    ('platform/sandbox.runtime.v1','execution_hour','execution hour',1),('platform/sandbox.runtime.v1','cpu_core_hour','vCPU hour',1),('platform/sandbox.runtime.v1','memory_gib_hour','GiB hour',1),('platform/sandbox.runtime.v1','network_egress_gib','GiB',1)
  ) x(service_ref,meter_code,display_unit,bundle_quantity)
  loop
    select id into v_price from billing.price_versions where service_ref=v.service_ref and source_ref='platform-initial-cny-0.10';
    if v_price is null then
      insert into billing.price_versions(service_ref,source_ref) values(v.service_ref,'platform-initial-cny-0.10') returning id into v_price;
    end if;
    insert into billing.price_components values(v_price,v.meter_code,v.display_unit,v.bundle_quantity,10) on conflict do nothing;
  end loop;
end $$;

revoke all on all tables in schema billing from public;
revoke all on all functions in schema billing from public;
grant execute on function payment_api.billing_services_list(uuid,text[]) to payment_app_ro;
grant execute on function payment_api.billing_service_register(uuid,text[],text,text,text,text,text,text),
  payment_api.billing_service_update(uuid,text[],text,text,text,text,text,text),
  payment_api.billing_service_publish_price(uuid,text[],text,bigint,jsonb,text,boolean),
  payment_api.billing_service_set_health(text,boolean),
  payment_api.billing_service_quote_reserve(uuid,uuid,text[],text,text,timestamptz),
  payment_api.billing_service_quote_finish(uuid,uuid,text[],boolean),
  payment_api.billing_service_quote_finish_internal(uuid,boolean),
  payment_api.billing_usage_record(text,text,uuid,text,numeric,timestamptz,timestamptz,text,text),
  payment_api.billing_usage_settle_hour(timestamptz,integer) to payment_app_rw;
grant execute on function payment_api.billing_service_can_consume(uuid,text) to payment_app_ro;
notify pgrst,'reload schema';
commit;
