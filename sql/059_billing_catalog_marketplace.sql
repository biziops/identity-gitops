-- Catalog marketplace relational layer and organization revenue allocation.
-- Apply to re8ch_billing after 057. Existing UsageEvents remain immutable facts.
begin transaction isolation level serializable;

create table billing.platform_fee_versions (
  id uuid primary key default gen_random_uuid(),
  basis_points integer not null check (basis_points between 0 and 10000),
  source_ref text not null unique,
  effective_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

insert into billing.platform_fee_versions(basis_points,source_ref)
values(0,'catalog-v1-zero-fee') on conflict(source_ref) do nothing;

create table billing.service_resources (
  id uuid primary key default gen_random_uuid(),
  service_ref text not null references billing.services(service_ref),
  provider_kind text not null check (provider_kind in ('bifurcate','connectool','among_clusters')),
  provider_ref text not null check (length(provider_ref) between 3 and 500),
  resource_class text not null check (resource_class ~ '^[a-z][a-z0-9._/-]{2,127}$'),
  healthy boolean not null default false,
  verified_at timestamptz,
  created_at timestamptz not null default now(),
  unique(provider_kind,provider_ref), unique(service_ref,provider_kind,provider_ref)
);

create table billing.service_dependencies (
  service_ref text not null references billing.services(service_ref),
  dependency_service_ref text not null references billing.services(service_ref),
  relationship text not null check (relationship in ('requires','bundles','recommends')),
  created_at timestamptz not null default now(),
  primary key(service_ref,dependency_service_ref),
  check(service_ref<>dependency_service_ref)
);

create table billing.subscriptions (
  id uuid primary key default gen_random_uuid(),
  consumer_tenant_ref text not null,
  account_id uuid not null references billing.accounts(id),
  service_ref text not null references billing.services(service_ref),
  quote_id uuid references billing.service_quotes(id),
  status text not null check (status in ('active','suspended','cancelled','expired')),
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  created_at timestamptz not null default now(),
  check(ends_at is null or ends_at>starts_at),
  unique(consumer_tenant_ref,service_ref,quote_id)
);

create table billing.entitlements (
  id uuid primary key default gen_random_uuid(),
  subscription_id uuid not null references billing.subscriptions(id),
  service_ref text not null references billing.services(service_ref),
  resource_ref text,
  status text not null check (status in ('active','suspended','revoked','expired')),
  starts_at timestamptz not null,
  ends_at timestamptz,
  unique(subscription_id,service_ref),
  check(ends_at is null or ends_at>starts_at)
);

create table billing.quote_items (
  quote_id uuid not null references billing.service_quotes(id),
  ordinal integer not null check (ordinal>=0),
  service_ref text not null references billing.services(service_ref),
  price_version_id uuid not null references billing.price_versions(id),
  relationship text not null check (relationship in ('primary','requires','bundles')),
  amount_minor bigint not null check (amount_minor>=0),
  credits_amount bigint not null check (credits_amount>=0),
  snapshot jsonb not null,
  primary key(quote_id,ordinal)
);

create table billing.usage_ratings (
  event_id text primary key references billing.usage_events(event_id),
  service_ref text not null references billing.services(service_ref),
  price_version_id uuid not null references billing.price_versions(id),
  meter_code text not null,
  source_quantity numeric(30,9) not null check (source_quantity>0),
  rated_quantity numeric(30,9) not null check (rated_quantity>0),
  amount_minor bigint not null check (amount_minor>0),
  credits_amount bigint not null check (credits_amount>0),
  status text not null check (status in ('rated','settled','failed','refunded')),
  created_at timestamptz not null default now()
);

-- Split settlements can have more than one transfer. The authoritative links
-- live in revenue_allocations; the legacy singular pointer is optional.
alter table billing.usage_charges alter column transfer_id drop not null;

create table billing.revenue_allocations (
  source_ref text not null,
  recipient_kind text not null check (recipient_kind in ('provider','platform')),
  tenant_ref text,
  account_id uuid not null references billing.accounts(id),
  credits_amount bigint not null check (credits_amount>=0),
  transfer_id uuid,
  status text not null check (status in ('pending','settled','refunded')),
  created_at timestamptz not null default now(),
  primary key(source_ref,recipient_kind),
  check((recipient_kind='provider' and tenant_ref is not null) or
        (recipient_kind='platform' and tenant_ref is null))
);

create or replace function billing.reject_dependency_cycle() returns trigger
language plpgsql set search_path=billing,pg_catalog,pg_temp as $$
begin
  if exists(
    with recursive reachable(service_ref) as (
      select new.dependency_service_ref
      union
      select d.dependency_service_ref from billing.service_dependencies d
      join reachable r on d.service_ref=r.service_ref
      where d.relationship in ('requires','bundles')
    ) select 1 from reachable where service_ref=new.service_ref
  ) then raise exception 'service dependency cycle'; end if;
  return new;
end $$;
create trigger service_dependency_acyclic before insert or update on billing.service_dependencies
  for each row when (new.relationship in ('requires','bundles')) execute function billing.reject_dependency_cycle();

create or replace function billing.current_fee(p_at timestamptz)
returns billing.platform_fee_versions language sql stable set search_path=billing,pg_catalog,pg_temp as $$
  select f from billing.platform_fee_versions f where f.effective_at<=p_at
  order by f.effective_at desc limit 1
$$;

create or replace function billing.allocate_revenue(p_source_ref text,p_service_ref text,
  p_from uuid,p_credits bigint,p_created_at timestamptz default now())
returns jsonb language plpgsql security definer
set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services; v_basis_points integer;
  v_provider uuid; v_platform uuid; v_provider_amount bigint; v_platform_amount bigint;
  v_transfer uuid;
begin
  if p_credits<=0 then raise exception 'invalid allocation amount'; end if;
  select * into strict v_service from billing.services where service_ref=p_service_ref;
  select basis_points into strict v_basis_points from billing.platform_fee_versions
    where effective_at<=p_created_at order by effective_at desc limit 1;
  insert into billing.accounts(owner_kind,owner_ref) values('organization',v_service.owner_tenant_ref)
    on conflict(owner_kind,owner_ref,unit) do nothing;
  insert into billing.accounts(owner_kind,owner_ref) values('system','revenue')
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into v_provider from billing.accounts where owner_kind='organization'
    and owner_ref=v_service.owner_tenant_ref and unit='CREDITS';
  select id into v_platform from billing.accounts where owner_kind='system'
    and owner_ref='revenue' and unit='CREDITS';
  v_platform_amount:=floor(p_credits::numeric*v_basis_points/10000)::bigint;
  v_provider_amount:=p_credits-v_platform_amount;
  if v_provider_amount>0 then
    v_transfer:=billing.omni_post('settle',p_source_ref||':provider',p_from,v_provider,v_provider_amount);
    insert into billing.revenue_allocations values(p_source_ref,'provider',v_service.owner_tenant_ref,
      v_provider,v_provider_amount,v_transfer,'settled',now()) on conflict do nothing;
  end if;
  if v_platform_amount>0 then
    v_transfer:=billing.omni_post('settle',p_source_ref||':platform',p_from,v_platform,v_platform_amount);
    insert into billing.revenue_allocations values(p_source_ref,'platform',null,
      v_platform,v_platform_amount,v_transfer,'settled',now()) on conflict do nothing;
  end if;
  return jsonb_build_object('providerCredits',v_provider_amount,'platformCredits',v_platform_amount,
    'providerTransferId',(select transfer_id from billing.omni_transfer_refs
      where source_ref=p_source_ref||':provider'),
    'feeBasisPoints',v_basis_points);
end $$;

create or replace function payment_api.billing_service_resource_put(p_actor uuid,p_manage_tenants text[],
  p_service_ref text,p_provider_kind text,p_provider_ref text,p_resource_class text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services; v_resource billing.service_resources;
begin
  select * into v_service from billing.services where service_ref=p_service_ref;
  if not found or not billing.tenant_can_manage(v_service.owner_tenant_ref,p_manage_tenants) then
    raise exception 'service owner access denied'; end if;
  insert into billing.service_resources(service_ref,provider_kind,provider_ref,resource_class)
    values(p_service_ref,p_provider_kind,p_provider_ref,p_resource_class)
    on conflict(provider_kind,provider_ref) do update set
      service_ref=excluded.service_ref,resource_class=excluded.resource_class,healthy=false,verified_at=null
    returning * into v_resource;
  return to_jsonb(v_resource);
end $$;

create or replace function payment_api.billing_catalog_service_register(p_actor uuid,p_manage_tenants text[],p_owner_tenant text,
  p_service_ref text,p_name text,p_description text,p_endpoint_ref text,p_pricing_mode text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services;
begin
  if not billing.tenant_can_manage(p_owner_tenant,p_manage_tenants) then raise exception 'service owner access denied'; end if;
  insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,description,endpoint_ref,pricing_mode,lifecycle,created_by)
    values(p_service_ref,p_owner_tenant,'software',p_name,coalesce(p_description,''),p_endpoint_ref,p_pricing_mode,'paused',p_actor)
    returning * into v_service;
  return to_jsonb(v_service);
end $$;

create or replace function payment_api.billing_service_dependency_put(p_actor uuid,p_manage_tenants text[],
  p_service_ref text,p_dependency_service_ref text,p_relationship text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services; v_dependency billing.service_dependencies;
begin
  select * into v_service from billing.services where service_ref=p_service_ref;
  if not found or not billing.tenant_can_manage(v_service.owner_tenant_ref,p_manage_tenants) then
    raise exception 'service owner access denied'; end if;
  insert into billing.service_dependencies values(p_service_ref,p_dependency_service_ref,p_relationship,now())
    on conflict(service_ref,dependency_service_ref) do update set relationship=excluded.relationship
    returning * into v_dependency;
  return to_jsonb(v_dependency);
end $$;

create or replace function payment_api.billing_catalog_summary(p_actor uuid,p_tenants text[],p_tenant text)
returns jsonb language plpgsql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_account uuid; v_spend bigint:=0; v_earnings bigint:=0;
begin
  if not p_tenant=any(coalesce(p_tenants,array[]::text[])) then raise exception 'tenant access denied'; end if;
  select id into v_account from billing.accounts where owner_kind='organization' and owner_ref=p_tenant and unit='CREDITS';
  select coalesce(sum(r.credits_amount),0) into v_spend from billing.usage_ratings r
    join billing.usage_events e on e.event_id=r.event_id where e.account_id=v_account and r.status='settled';
  select coalesce(sum(credits_amount),0) into v_earnings from billing.revenue_allocations
    where recipient_kind='provider' and tenant_ref=p_tenant and status='settled';
  return jsonb_build_object('tenantRef',p_tenant,'spendCredits',v_spend,'earningsCredits',v_earnings,
    'subscriptions',(select count(*) from billing.subscriptions where consumer_tenant_ref=p_tenant and status='active'),
    'publishedServices',(select count(*) from billing.services where owner_tenant_ref=p_tenant and lifecycle='published'));
end $$;

create or replace function payment_api.billing_service_publish(p_actor uuid,p_tenants text[],
  p_service_ref text,p_lifecycle text)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services; v_healthy boolean;
begin
  if p_lifecycle not in ('published','paused') then raise exception 'unsupported lifecycle'; end if;
  select * into v_service from billing.services where service_ref=p_service_ref for update;
  if not found or not billing.tenant_can_manage(v_service.owner_tenant_ref,p_tenants) then
    raise exception 'service owner access denied'; end if;
  if v_service.service_kind<>'software' then raise exception 'platform service is pricing-admin managed'; end if;
  if p_lifecycle='published' then
    if not exists(select 1 from billing.price_versions where service_ref=p_service_ref) then
      raise exception 'published service requires a price'; end if;
    select count(*)>0 and bool_and(healthy) into v_healthy from billing.service_resources where service_ref=p_service_ref;
    if not coalesce(v_healthy,false) then raise exception 'published service requires verified healthy resources'; end if;
  end if;
  update billing.services set lifecycle=p_lifecycle,provider_healthy=coalesce(v_healthy,provider_healthy),updated_at=now()
    where service_ref=p_service_ref returning * into v_service;
  return to_jsonb(v_service);
end $$;

create or replace function payment_api.billing_catalog_subscriptions(p_actor uuid,p_tenants text[],p_tenant text)
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  select case when not p_tenant=any(coalesce(p_tenants,array[]::text[])) then
    jsonb_build_object('error','tenant access denied')
  else jsonb_build_object('items',coalesce((select jsonb_agg(jsonb_build_object(
    'id',s.id,'serviceRef',s.service_ref,'status',s.status,'startsAt',s.starts_at,'endsAt',s.ends_at,
    'entitlements',coalesce((select jsonb_agg(to_jsonb(e)) from billing.entitlements e where e.subscription_id=s.id),'[]'::jsonb))
    order by s.created_at desc) from billing.subscriptions s where s.consumer_tenant_ref=p_tenant),'[]'::jsonb)) end
$$;

create or replace function payment_api.billing_catalog_usage(p_actor uuid,p_tenants text[],p_tenant text)
returns jsonb language sql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
  select case when not p_tenant=any(coalesce(p_tenants,array[]::text[])) then
    jsonb_build_object('error','tenant access denied')
  else jsonb_build_object('items',coalesce((select jsonb_agg(jsonb_build_object(
    'eventId',r.event_id,'serviceRef',r.service_ref,'meterCode',r.meter_code,
    'sourceQuantity',r.source_quantity,'ratedQuantity',r.rated_quantity,
    'creditsAmount',r.credits_amount,'status',r.status,'periodStart',e.period_start,'periodEnd',e.period_end)
    order by e.period_end desc) from billing.usage_ratings r join billing.usage_events e on e.event_id=r.event_id
    join billing.accounts a on a.id=e.account_id where a.owner_kind='organization' and a.owner_ref=p_tenant),'[]'::jsonb)) end
$$;

create or replace function payment_api.billing_catalog_earnings(p_actor uuid,p_tenants text[],p_tenant text)
returns jsonb language plpgsql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
begin
  if not p_tenant=any(coalesce(p_tenants,array[]::text[])) then raise exception 'tenant access denied'; end if;
  return payment_api.billing_catalog_summary(p_actor,p_tenants,p_tenant) || jsonb_build_object(
    'items',coalesce((select jsonb_agg(jsonb_build_object('sourceRef',r.source_ref,
      'creditsAmount',r.credits_amount,'status',r.status,'createdAt',r.created_at,
      'serviceRef',coalesce(qi.service_ref,u.service_ref)) order by r.created_at desc)
      from billing.revenue_allocations r
      left join billing.quote_items qi on r.source_ref='quote-settle:'||qi.quote_id::text||':'||qi.ordinal::text
      left join billing.usage_ratings u on r.source_ref='usage:'||u.event_id
      where r.recipient_kind='provider' and r.tenant_ref=p_tenant),'[]'::jsonb));
end $$;

-- Reserve the complete requires/bundles graph and freeze every selected price
-- version into quote_items. Recommendations never affect the quote.
create or replace function payment_api.billing_service_quote_reserve(p_account uuid,p_actor uuid,p_tenants text[],
  p_service_ref text,p_scope_hash text,p_expires timestamptz)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_service billing.services; v_primary billing.price_versions; v_rate billing.purchase_rates;
  v_item record; v_escrow uuid; v_quote billing.service_quotes; v_amount bigint:=0; v_credits bigint; v_transfer uuid;
begin
  if not billing.can_use(p_account,p_actor,p_tenants) then raise exception 'wallet access denied'; end if;
  select * into v_service from billing.services where service_ref=p_service_ref;
  if not found or v_service.lifecycle<>'published' or not v_service.provider_healthy then raise exception 'service unavailable'; end if;
  if p_expires<=now() or p_expires>now()+interval '1 hour' or p_scope_hash !~ '^[0-9a-f]{64}$' then raise exception 'invalid quote'; end if;
  select * into v_rate from billing.purchase_rates where currency='CNY' and effective_at<=now() order by effective_at desc limit 1;
  if not found then raise exception 'CNY Credits rate unavailable'; end if;
  select * into v_primary from billing.price_versions where service_ref=p_service_ref and effective_at<=now()
    order by effective_at desc limit 1;
  if not found or v_primary.fixed_amount_minor is null then raise exception 'fixed price unavailable'; end if;
  with recursive graph(service_ref,relationship,depth) as (
    select p_service_ref,'primary'::text,0
    union
    select d.dependency_service_ref,d.relationship,g.depth+1 from graph g
      join billing.service_dependencies d on d.service_ref=g.service_ref
      where d.relationship in ('requires','bundles') and g.depth<32
  ), selected as (
    select distinct on (g.service_ref) g.service_ref,g.relationship,g.depth,p.id price_version_id,
      p.fixed_amount_minor,p.version,p.effective_at
    from graph g join billing.services s on s.service_ref=g.service_ref
    join lateral (select pv.* from billing.price_versions pv where pv.service_ref=g.service_ref
      and pv.effective_at<=now() order by pv.effective_at desc limit 1) p on true
    where s.lifecycle='published' and s.provider_healthy and p.fixed_amount_minor is not null
    order by g.service_ref,g.depth
  ) select coalesce(sum(fixed_amount_minor),0) into v_amount from selected;
  if v_amount<=0 then raise exception 'quoted dependency unavailable'; end if;
  with recursive graph(service_ref,depth) as (
    select p_service_ref,0 union
    select d.dependency_service_ref,g.depth+1 from graph g join billing.service_dependencies d on d.service_ref=g.service_ref
      where d.relationship in ('requires','bundles') and g.depth<32), selected as (
    select distinct on (g.service_ref) g.service_ref,p.fixed_amount_minor from graph g
    join lateral (select pv.* from billing.price_versions pv where pv.service_ref=g.service_ref
      and pv.effective_at<=now() order by pv.effective_at desc limit 1) p on true order by g.service_ref,g.depth)
  select sum(ceil(fixed_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator))::bigint into v_credits from selected;
  insert into billing.accounts(owner_kind,owner_ref) values('system','escrow') on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into v_escrow from billing.accounts where owner_kind='system' and owner_ref='escrow' and unit='CREDITS';
  insert into billing.service_quotes(account_id,service_ref,price_version_id,rate_id,scope_hash,amount_minor,credits_amount,
    reserve_transfer_id,expires_at) values(p_account,p_service_ref,v_primary.id,v_rate.id,p_scope_hash,v_amount,
    v_credits,'00000000-0000-0000-0000-000000000000',p_expires) returning * into v_quote;
  for v_item in with recursive graph(service_ref,relationship,depth) as (
      select p_service_ref,'primary'::text,0 union
      select d.dependency_service_ref,d.relationship,g.depth+1 from graph g
        join billing.service_dependencies d on d.service_ref=g.service_ref
        where d.relationship in ('requires','bundles') and g.depth<32), selected as (
      select distinct on (g.service_ref) g.service_ref,g.relationship,g.depth,p.id,p.fixed_amount_minor,
        p.version,p.effective_at,p.currency from graph g
      join lateral (select pv.* from billing.price_versions pv where pv.service_ref=g.service_ref
        and pv.effective_at<=now() order by pv.effective_at desc limit 1) p on true
      order by g.service_ref,g.depth)
    select *,row_number() over(order by depth,service_ref)-1 ordinal from selected
  loop
    insert into billing.quote_items values(v_quote.id,v_item.ordinal,v_item.service_ref,v_item.id,v_item.relationship,
      v_item.fixed_amount_minor,ceil(v_item.fixed_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator)::bigint,
      jsonb_build_object('priceVersion',v_item.version,'effectiveAt',v_item.effective_at,'currency',v_item.currency));
  end loop;
  v_transfer:=billing.omni_post('reserve','quote-reserve:'||v_quote.id::text,p_account,v_escrow,v_credits);
  update billing.service_quotes set reserve_transfer_id=v_transfer where id=v_quote.id returning * into v_quote;
  return to_jsonb(v_quote)||jsonb_build_object('items',(select jsonb_agg(to_jsonb(i) order by ordinal) from billing.quote_items i where i.quote_id=v_quote.id));
end $$;

-- Fixed-price success now allocates escrow to the provider organization and platform fee.
create or replace function billing.service_quote_finish(p_quote uuid,p_success boolean)
returns jsonb language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_quote billing.service_quotes; v_escrow uuid; v_transfer uuid; v_subscription uuid; v_item billing.quote_items;
begin
  select * into v_quote from billing.service_quotes where id=p_quote for update;
  if not found then raise exception 'quote not found'; end if;
  if v_quote.status in ('settled','released') then return to_jsonb(v_quote); end if;
  if v_quote.status<>'reserved' then raise exception 'quote is not reserved'; end if;
  select id into v_escrow from billing.accounts where owner_kind='system' and owner_ref='escrow' and unit='CREDITS';
  if p_success then
    for v_item in select * from billing.quote_items where quote_id=p_quote order by ordinal loop
      perform billing.allocate_revenue('quote-settle:'||p_quote::text||':'||v_item.ordinal::text,v_item.service_ref,
        v_escrow,v_item.credits_amount,v_quote.created_at);
    end loop;
    insert into billing.subscriptions(consumer_tenant_ref,account_id,service_ref,quote_id,status)
      select a.owner_ref,v_quote.account_id,v_quote.service_ref,v_quote.id,'active'
      from billing.accounts a where a.id=v_quote.account_id and a.owner_kind='organization'
      returning id into v_subscription;
    if v_subscription is not null then
      insert into billing.entitlements(subscription_id,service_ref,status,starts_at)
        values(v_subscription,v_quote.service_ref,'active',now());
    end if;
    update billing.service_quotes set status='settled' where id=p_quote returning * into v_quote;
  else
    v_transfer:=billing.omni_post('release','quote-release:'||p_quote::text,v_escrow,v_quote.account_id,v_quote.credits_amount);
    update billing.service_quotes set status='released',terminal_transfer_id=v_transfer where id=p_quote returning * into v_quote;
  end if;
  return to_jsonb(v_quote);
end $$;

-- Rating is explicit and derived; the original usage event is never rewritten with price data.
create or replace function payment_api.billing_usage_settle_hour(p_before timestamptz,p_limit integer default 500)
returns jsonb language plpgsql security definer set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare v_event billing.usage_events; v_price billing.price_versions; v_component billing.price_components;
  v_rate billing.purchase_rates; v_amount_minor bigint; v_credits bigint; v_result jsonb;
  v_settled integer:=0; v_rejected integer:=0; v_last_error text;
begin
  if current_setting('transaction_isolation')<>'serializable' then raise exception 'usage settlement requires a serializable transaction'; end if;
  if p_before>date_trunc('hour',now()) or p_before<now()-interval '31 days' then raise exception 'invalid settlement window'; end if;
  for v_event in select * from billing.usage_events where settled_at is null and period_end<=p_before
    order by period_end,event_id for update skip locked limit least(greatest(coalesce(p_limit,500),1),2000)
  loop begin
    select p.* into strict v_price from billing.price_versions p where p.service_ref=v_event.service_ref
      and p.effective_at<=v_event.period_start order by p.effective_at desc limit 1;
    select c.* into strict v_component from billing.price_components c
      where c.price_version_id=v_price.id and c.meter_code=v_event.meter_code;
    select r.* into strict v_rate from billing.purchase_rates r where r.currency='CNY'
      and r.effective_at<=v_event.period_start order by r.effective_at desc limit 1;
    v_amount_minor:=ceil(v_event.quantity/v_component.bundle_quantity*v_component.amount_minor)::bigint;
    v_credits:=ceil(v_amount_minor::numeric*v_rate.credits_numerator/v_rate.minor_denominator)::bigint;
    insert into billing.usage_ratings values(v_event.event_id,v_event.service_ref,v_price.id,v_event.meter_code,
      v_event.quantity,v_event.quantity/v_component.bundle_quantity,v_amount_minor,v_credits,'rated',now())
      on conflict(event_id) do nothing;
    v_result:=billing.allocate_revenue('usage:'||v_event.event_id,v_event.service_ref,
      v_event.account_id,v_credits,now());
    insert into billing.usage_charges(event_id,price_version_id,rate_id,amount_minor,credits_amount,transfer_id)
      values(v_event.event_id,v_price.id,v_rate.id,v_amount_minor,v_credits,
        (v_result->>'providerTransferId')::uuid) on conflict(event_id) do nothing;
    update billing.usage_ratings set status='settled' where event_id=v_event.event_id;
    update billing.usage_events set settled_at=now(),settlement_attempted_at=now(),settlement_error=null where event_id=v_event.event_id;
    v_settled:=v_settled+1;
  exception when others then
    v_last_error:=sqlerrm;
    update billing.usage_ratings set status='failed' where event_id=v_event.event_id;
    update billing.usage_events set settlement_attempted_at=now(),settlement_error=left(sqlerrm,500) where event_id=v_event.event_id;
    v_rejected:=v_rejected+1;
  end; end loop;
  return jsonb_build_object('settled',v_settled,'rejected',v_rejected,'before',p_before,'lastError',v_last_error);
end $$;

revoke all on all tables in schema billing from public;
revoke all on all functions in schema billing from public;
grant execute on function payment_api.billing_catalog_summary(uuid,text[],text) to payment_app_ro;
grant execute on function payment_api.billing_catalog_subscriptions(uuid,text[],text),
  payment_api.billing_catalog_usage(uuid,text[],text),
  payment_api.billing_catalog_earnings(uuid,text[],text) to payment_app_ro;
grant execute on function payment_api.billing_service_resource_put(uuid,text[],text,text,text,text),
  payment_api.billing_catalog_service_register(uuid,text[],text,text,text,text,text,text),
  payment_api.billing_service_dependency_put(uuid,text[],text,text,text),
  payment_api.billing_service_publish(uuid,text[],text,text),
  payment_api.billing_usage_settle_hour(timestamptz,integer) to payment_app_rw;
notify pgrst,'reload schema';
commit;
