begin;

-- A reviewed cash offer maps an existing service to a provider plan.
-- The PayPal mapping stays absent until its real plan is verified.
create table payment.software_contract_offers (
 provider text not null check(provider in ('stripe','paypal')),
 provider_plan text not null check(btrim(provider_plan)<>''),
 service text not null check(btrim(service)<>''),
 plan text not null check(btrim(plan)<>''),
 amount_minor bigint not null check(amount_minor>0),
 currency text not null check(currency='USD'),
 period_months integer not null check(period_months between 1 and 12),
 primary key(provider,provider_plan)
);
insert into payment.software_contract_offers values
 ('stripe','price_1UpcUnIKuwqUGLEpJPOgSpc4','siren-observer/observability.v1','siren-monthly-v1',900,'USD',1);

create table payment.software_contract_approvals (
 reference uuid primary key default gen_random_uuid(),
 signed_contract text not null unique check(btrim(signed_contract)<>''),
 evidence_sha256 text not null check(evidence_sha256 ~ '^[a-f0-9]{64}$'),
 tenant text not null check(btrim(tenant)<>''),
 payer text not null check(btrim(payer)<>''),
 merchant text not null check(btrim(merchant)<>''),
 customer text not null check(btrim(customer)<>''),
 provider text not null,
 provider_plan text not null,
 foreign key(provider,provider_plan) references payment.software_contract_offers,
 approved_at timestamptz not null default clock_timestamp(),
 expires_at timestamptz not null check(isfinite(expires_at) and expires_at>approved_at),
 revoked_at timestamptz,
 checkout text,
 subscription text,
 claimed_at timestamptz,
 check(num_nonnulls(checkout,subscription,claimed_at) in (0,3)),
 check(revoked_at is null or claimed_at is null),
 unique(provider,merchant,checkout),
 unique(provider,merchant,subscription),
 foreign key(provider,merchant,subscription)
   references payment.software_access_bindings(provider,merchant,subscription)
);
create role software_contract_approver nologin;
revoke all on payment.software_contract_approvals,payment.software_contract_offers
 from public,payment_app_rw,payment_app_ro,payment_pgrst,software_event_writer,software_contract_approver;
grant usage on schema payment to software_contract_approver;
-- Only a private signature verifier or authorized operator may prepare a
-- verified agreement. Neither checkout nor webhook callers have this role.
grant insert(signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,expires_at),
 select(reference,signed_contract) on payment.software_contract_approvals to software_contract_approver;

create function payment_api.software_contract_checkout(p_reference uuid,p_tenant text,p_payer text)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((
  select jsonb_build_object('provider',a.provider,'merchant',a.merchant,'customer',a.customer,
    'provider_plan',a.provider_plan,'plan',o.plan,'service',o.service,'amount_minor',o.amount_minor,'currency',o.currency)
  from payment.software_contract_approvals a join payment.software_contract_offers o using(provider,provider_plan)
  where a.reference=p_reference and a.tenant=p_tenant and a.payer=p_payer
    and a.revoked_at is null and a.claimed_at is null and a.expires_at>statement_timestamp()
    and a.approved_at>statement_timestamp()-interval '3 hours'
 ),'{}'::jsonb)
$$;
revoke all on function payment_api.software_contract_checkout(uuid,text,text) from public,payment_app_ro;
grant execute on function payment_api.software_contract_checkout(uuid,text,text) to payment_app_rw;

-- A verified approval links identities, but cannot itself grant software access.
revoke execute on function payment_api.software_access_bind(text,text,text,text,text,text,text,bigint,text,text,integer,text)
 from software_event_writer;
create function payment_api.software_access_claim(p_reference uuid,p_provider text,p_merchant text,
 p_customer text,p_provider_plan text,p_subscription text,p_checkout text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare a payment.software_contract_approvals; o payment.software_contract_offers; outcome jsonb;
begin
 select * into strict a from payment.software_contract_approvals
 where reference=p_reference and provider=p_provider and merchant=p_merchant and customer=p_customer
   and provider_plan=p_provider_plan and revoked_at is null for update;
 if a.claimed_at is not null then
   if (a.checkout,a.subscription) is distinct from (p_checkout,p_subscription) then
     raise exception 'contract already claimed';
   end if;
   return '{"result":"replay"}'::jsonb;
 end if;
 if a.expires_at<=clock_timestamp() or p_checkout is null or p_subscription is null
   or (a.provider='stripe' and (p_checkout !~ '^cs_live_[a-zA-Z0-9]+$' or p_subscription !~ '^sub_[a-zA-Z0-9]+$'))
   or (a.provider='paypal' and (p_checkout<>p_subscription or p_subscription !~ '^I-[A-Z0-9]+$')) then
   raise exception 'invalid contract claim';
 end if;
 select * into strict o from payment.software_contract_offers where provider=a.provider and provider_plan=a.provider_plan;
 outcome:=payment_api.software_access_bind(a.provider,a.merchant,p_subscription,a.tenant,a.payer,
   o.service,o.plan,o.amount_minor,o.currency,a.customer,o.period_months,a.provider_plan);
 if outcome->>'result' is distinct from 'accepted' then raise exception 'already bound subscription'; end if;
 update payment.software_contract_approvals set checkout=p_checkout,subscription=p_subscription,claimed_at=clock_timestamp()
 where reference=p_reference;
 return outcome;
end $$;
revoke all on function payment_api.software_access_claim(uuid,text,text,text,text,text,text) from public,payment_app_rw,payment_app_ro,payment_pgrst;
grant execute on function payment_api.software_access_claim(uuid,text,text,text,text,text,text) to software_event_writer;
commit;
