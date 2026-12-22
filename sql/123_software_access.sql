begin;

-- External software access only. No sandbox, Credit posting or catalog grants.
-- Only trusted provisioning can bind a provider subscription to an audience.
create table payment.software_access_bindings (
 provider text not null check(provider in ('stripe','paypal')),
 merchant text not null check(btrim(merchant)<>''),
 subscription text not null check(btrim(subscription)<>''),
 tenant text not null check(btrim(tenant)<>''),
 payer text not null check(btrim(payer)<>''),
 service text not null check(btrim(service)<>''),
 plan text not null check(btrim(plan)<>''),
 amount_minor bigint not null check(amount_minor>0),
 currency text not null check(currency='USD'),
 customer text not null check(btrim(customer)<>''),
 provider_plan text not null check(btrim(provider_plan)<>''),
 period_months integer not null check(period_months between 1 and 12),
 primary key(provider,merchant,subscription)
);
create index software_access_audience on payment.software_access_bindings(tenant,payer,service,plan);

create table payment.software_access_events (
 provider text not null,
 merchant text not null,
 subscription text not null,
 event text not null check(btrim(event)<>''),
 kind text not null check(kind in ('paid','refunded','failed','cancelled')),
 charge text not null check(btrim(charge)<>'' or kind='cancelled'),
 starts timestamptz not null check(isfinite(starts)),
 ends timestamptz not null check(isfinite(ends)),
 amount_minor bigint not null,
 currency text not null,
 received_at timestamptz not null default clock_timestamp(),
 primary key(provider,merchant,event),
 foreign key(provider,merchant,subscription) references payment.software_access_bindings,
 check(kind='cancelled' or ends>starts)
);
create unique index software_charge_once on payment.software_access_events(provider,merchant,charge) where kind='paid';
create index software_access_periods on payment.software_access_events(provider,merchant,subscription,kind,charge);

create role software_event_writer nologin;
-- The release must identify the dedicated payment RW authenticator explicitly.
-- Do not infer it from role membership (read-only replicas can share roles).
do $$
declare a text:=current_setting('payment.rw_authenticator',true);
begin
 if a is not null and a<>'' then
  if not exists(select 1 from pg_roles where rolname=a and rolcanlogin and not rolsuper
                and pg_has_role(oid,'payment_pgrst','SET')) then
    raise exception 'invalid payment RW authenticator';
  end if;
  execute format('grant software_event_writer to %I with inherit false, set true',a);
 end if;
end $$;
grant usage on schema payment_api to software_event_writer;
revoke all on payment.software_access_bindings,payment.software_access_events
 from public,payment_app_ro,payment_app_rw,payment_pgrst,software_event_writer;

create function payment_api.software_access_bind(
 p_provider text,p_merchant text,p_subscription text,p_tenant text,p_payer text,p_service text,
 p_plan text,p_amount_minor bigint,p_currency text,p_customer text,p_period_months integer,p_provider_plan text
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare b payment.software_access_bindings;
begin
 insert into payment.software_access_bindings
 (provider,merchant,subscription,tenant,payer,service,plan,amount_minor,currency,customer,period_months,provider_plan)
 values(p_provider,p_merchant,p_subscription,p_tenant,p_payer,p_service,p_plan,p_amount_minor,p_currency,p_customer,p_period_months,p_provider_plan)
 on conflict(provider,merchant,subscription) do nothing;
 if found then return '{"result":"accepted"}'::jsonb; end if;
 select * into strict b from payment.software_access_bindings
 where provider=p_provider and merchant=p_merchant and subscription=p_subscription;
 if (b.tenant,b.payer,b.service,b.plan,b.amount_minor,b.currency,b.customer,b.period_months,b.provider_plan)
    is distinct from (p_tenant,p_payer,p_service,p_plan,p_amount_minor,p_currency,p_customer,p_period_months,p_provider_plan) then
   raise exception 'conflicting subscription binding';
 end if;
 return '{"result":"replay"}'::jsonb;
end $$;

create function payment_api.software_access_binding(
 p_provider text,p_merchant text,p_subscription text,p_charge text
) returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((
  select jsonb_build_object('subscription',b.subscription,'amount_minor',b.amount_minor,
    'currency',b.currency,'customer',b.customer,'period_months',b.period_months,'plan',b.plan,'provider_plan',b.provider_plan)
  from payment.software_access_bindings b
  where b.provider=p_provider and b.merchant=p_merchant and b.subscription=coalesce(nullif(p_subscription,''),(
   select e.subscription from payment.software_access_events e
   where e.provider=p_provider and e.merchant=p_merchant and e.kind='paid' and e.charge=p_charge
  ))
 ),'{}'::jsonb)
$$;
revoke all on function payment_api.software_access_bind(text,text,text,text,text,text,text,bigint,text,text,integer,text),
 payment_api.software_access_binding(text,text,text,text) from public,payment_app_rw,payment_app_ro,payment_pgrst;
grant execute on function payment_api.software_access_bind(text,text,text,text,text,text,text,bigint,text,text,integer,text),
 payment_api.software_access_binding(text,text,text,text) to software_event_writer;

-- Verifier-only RPC. The caller verifies origin, environment, subscription
-- ownership and invoice period. Refunds reference the original charge.
create function payment_api.software_access_event(
 p_provider text,p_merchant text,p_subscription text,p_event text,p_kind text,
 p_charge text,p_start timestamptz,p_end timestamptz,p_amount_minor bigint,p_currency text
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 b payment.software_access_bindings;
 e payment.software_access_events;
begin
 select * into strict b from payment.software_access_bindings
 where provider=p_provider and merchant=p_merchant and subscription=p_subscription;
 if p_currency is distinct from b.currency or
    (p_kind='paid' and p_amount_minor<>b.amount_minor) or
    (p_kind='refunded' and p_amount_minor not between 1 and b.amount_minor) or
    (p_kind in ('failed','cancelled') and p_amount_minor<>0) then
   raise exception 'software access event does not match binding';
 end if;
 insert into payment.software_access_events
 (provider,merchant,subscription,event,kind,charge,starts,ends,amount_minor,currency)
 values(p_provider,p_merchant,p_subscription,p_event,p_kind,p_charge,p_start,p_end,p_amount_minor,p_currency)
 on conflict(provider,merchant,event) do nothing;
 if found then return '{"result":"accepted"}'::jsonb; end if;
 select * into strict e from payment.software_access_events
 where provider=p_provider and merchant=p_merchant and event=p_event;
 if (e.subscription,e.kind,e.charge,e.starts,e.ends,e.amount_minor,e.currency)
    is distinct from (p_subscription,p_kind,p_charge,p_start,p_end,p_amount_minor,p_currency) then
   raise exception 'conflicting software event replay';
 end if;
 return '{"result":"replay"}'::jsonb;
end $$;

-- Derive access from successful periods minus full refunds and effective
-- cancellations. Delivery order never determines access.
create function payment_api.software_access(p_tenant text,p_payer text,p_service text,p_plan text)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select jsonb_build_object('allowed',exists(
  select 1 from payment.software_access_bindings b
  join payment.software_access_events e using(provider,merchant,subscription)
  where (b.tenant,b.payer,b.service,b.plan)=(p_tenant,p_payer,p_service,p_plan)
    and e.kind='paid' and e.starts<=statement_timestamp() and statement_timestamp()<e.ends
    and not exists(
      select 1 from payment.software_access_events c
      where (c.provider,c.merchant,c.subscription)=(b.provider,b.merchant,b.subscription)
        and c.kind='cancelled' and c.ends<=statement_timestamp())
    and e.amount_minor>coalesce((
      select sum(r.amount_minor) from payment.software_access_events r
      where (r.provider,r.merchant,r.subscription,r.charge)=(e.provider,e.merchant,e.subscription,e.charge)
        and r.kind='refunded'),0)
 ))
$$;
revoke all on function payment_api.software_access_event(text,text,text,text,text,text,timestamptz,timestamptz,bigint,text)
 from public,payment_app_rw,payment_app_ro,payment_pgrst;
grant execute on function payment_api.software_access_event(text,text,text,text,text,text,timestamptz,timestamptz,bigint,text)
 to software_event_writer;
revoke all on function payment_api.software_access(text,text,text,text) from public,software_event_writer;
grant execute on function payment_api.software_access(text,text,text,text) to payment_app_ro;
commit;
