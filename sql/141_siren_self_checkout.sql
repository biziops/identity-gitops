begin;

-- A click records the exact offer accepted by a signed-in payer. Only a
-- verified provider event can supply the customer and bind the agreement.
create table payment.siren_self_orders (
 reference uuid primary key default gen_random_uuid(),
 tenant text not null check(btrim(tenant)<>''),
 payer text not null check(payer ~ '^re8ch:user:[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'),
 provider text not null, merchant text not null,
 foreign key(provider,merchant) references bifurcate_metering.siren_merchants,
 plan text not null check(plan in ('siren-monthly-v1','siren-usage-v1')),
 terms text not null check(terms=plan||'.1'),
 provider_plan text not null,
 amount_minor integer not null check(
  (plan='siren-monthly-v1' and amount_minor=900 and provider_plan<>'') or
  (plan='siren-usage-v1' and amount_minor=500 and provider_plan='')),
 accepted_at timestamptz not null default clock_timestamp(),
 checkout text,
 unique(provider,merchant,checkout),
 expiry_event text,
 expiry_status text,
 unique(provider,merchant,expiry_event),
 check(num_nonnulls(expiry_event,expiry_status) in (0,2)),
 check(expiry_event is null or (closed_at is not null and checkout is not null)),
 closed_at timestamptz
);
create unique index siren_self_pending on payment.siren_self_orders(tenant) where closed_at is null;
revoke all on payment.siren_self_orders from public,anon,authenticated,payment_app_ro,
 payment_app_rw,payment_pgrst,software_event_writer,software_contract_approver;

create function payment.siren_self_identity(p_tenant text,p_payer text) returns void
language plpgsql set search_path=pg_catalog as $$
declare claims jsonb:=nullif(current_setting('request.jwt.claims',true),'')::jsonb;
begin
 if p_tenant is null or p_payer is null or claims->>'tenant_id' is distinct from p_tenant
    or claims->>'identity_subject' is distinct from p_payer
    or ('re8ch:user:'||(claims->>'sub')) is distinct from p_payer then
   raise insufficient_privilege using message='invalid Siren payer';
 end if;
end $$;
revoke all on function payment.siren_self_identity(text,text) from public;

create function payment_api.siren_self_checkout(p_tenant text,p_payer text,p_provider text,p_plan text,p_terms text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 s constant text:='siren-observer/observability.v1';
 m text; pp text; amount integer; r payment.siren_self_orders; conflict boolean:=false;
begin
 perform payment.siren_self_identity(p_tenant,p_payer);
 if (p_plan in ('siren-monthly-v1','siren-usage-v1') and p_terms=p_plan||'.1') is not true then
   raise exception 'invalid Siren terms';
 end if;
 select sm.merchant,c.paypal_plan into strict m,pp from payment.siren_provider_config c
 join bifurcate_metering.siren_merchants sm on sm.enabled and sm.provider=p_provider and (
  (sm.provider='stripe' and sm.merchant=c.stripe_account) or
  (sm.provider='paypal' and sm.merchant=c.paypal_merchant and c.paypal_app_id is not null
   and c.paypal_webhook_id is not null and c.paypal_usage_webhook_id is not null))
 where c.service=s;
 if p_plan='siren-monthly-v1' then
   select provider_plan,amount_minor into strict pp,amount from payment.software_contract_offers
    where service=s and plan=p_plan and provider=p_provider and amount_minor=900
      and currency='USD' and period_months=1 and (p_provider='stripe' or provider_plan=pp);
 else
   pp:=''; amount:=500;
 end if;
 if not exists(select from bifurcate_metering.models model join billing.accounts seller on seller.id=model.owner_account
   where seller.owner_kind='organization' and seller.owner_ref='siren-observer' and seller.unit='CREDITS'
    and model.name=s and model.revision=p_plan and model.active and model.public and model.price_atoms=0
    and model.meter='software.siren.request' and model.measurement_unit='successful request' and model.bundle_quantity=1)
 then raise exception 'Siren tariff unavailable'; end if;

 perform pg_advisory_xact_lock(hashtextextended('siren-self:'||p_tenant,0));
 if exists(select from payment.siren_accounts where tenant=p_tenant and revoked_at is null) then
   raise exception 'Siren already enrolled';
 end if;
 -- Never issue a second payable checkout based on time alone. A hosted
 -- session already handed out must be reconciled before a replacement.
 update payment.siren_self_orders set closed_at=clock_timestamp()
  where tenant=p_tenant and closed_at is null and checkout is null
    and accepted_at<clock_timestamp()-interval '4 hours';
 select * into r from payment.siren_self_orders where tenant=p_tenant and closed_at is null for update;
 if not found then
   insert into payment.siren_self_orders(tenant,payer,provider,merchant,plan,terms,provider_plan,amount_minor)
   values(p_tenant,p_payer,p_provider,m,p_plan,p_terms,pp,amount) returning * into r;
 elsif r.payer=p_payer and r.checkout is not null then
   conflict:=(r.provider,r.merchant,r.plan,r.terms,r.provider_plan,r.amount_minor)
     is distinct from (p_provider,m,p_plan,p_terms,pp,amount);
 elsif (r.payer,r.provider,r.merchant,r.plan,r.terms,r.provider_plan,r.amount_minor)
   is distinct from (p_payer,p_provider,m,p_plan,p_terms,pp,amount)
   or r.accepted_at<clock_timestamp()-interval '3 hours' then
   raise exception 'Siren checkout pending';
 end if;
 return jsonb_build_object('reference',r.reference,'provider',r.provider,'merchant',r.merchant,
   'provider_plan',r.provider_plan,'plan',r.plan,'service',s,'amount_minor',r.amount_minor,'currency','USD',
   'checkout',coalesce(r.checkout,''),'pending_conflict',conflict,
   'checkout_expires',floor(extract(epoch from r.accepted_at+interval '4 hours'))::bigint);
end $$;

create function payment_api.siren_self_bind(p_reference uuid,p_tenant text,p_payer text,p_checkout text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
begin
 perform payment.siren_self_identity(p_tenant,p_payer);
 update payment.siren_self_orders set checkout=p_checkout
 where reference=p_reference and tenant=p_tenant and payer=p_payer and closed_at is null
   and (checkout is null or checkout=p_checkout) and accepted_at>clock_timestamp()-interval '4 hours'
   and ((provider='stripe' and p_checkout ~ '^cs_live_[A-Za-z0-9]+$')
     or (provider='paypal' and plan='siren-monthly-v1' and p_checkout ~ '^I-[A-Z0-9]+$')
     or (provider='paypal' and plan='siren-usage-v1' and p_checkout ~ '^[A-Z0-9]{8,64}$'));
 if not found then raise exception 'Siren checkout mismatch'; end if;
 return '{"result":"accepted"}';
end $$;
revoke all on function payment_api.siren_self_checkout(text,text,text,text,text),
 payment_api.siren_self_bind(uuid,text,text,text) from public,anon,authenticated,payment_app_ro,software_event_writer;
grant execute on function payment_api.siren_self_checkout(text,text,text,text,text),
 payment_api.siren_self_bind(uuid,text,text,text) to payment_app_rw;

-- Stable evidence binds the payer, acceptance time, immutable terms, order
-- and hosted checkout. Enrollment and first claim share a single transaction.
create function payment.siren_self_evidence(r payment.siren_self_orders) returns text
language sql stable set search_path=pg_catalog set timezone='UTC' as $$
 select encode(sha256(convert_to((to_jsonb(r)-'closed_at')::text,'UTF8')),'hex')
$$;
revoke all on function payment.siren_self_evidence(payment.siren_self_orders) from public;

alter function payment_api.software_access_claim(uuid,text,text,text,text,text,text) set schema payment;
revoke all on function payment.software_access_claim(uuid,text,text,text,text,text,text) from public,software_event_writer;
create function payment_api.software_access_claim(p_reference uuid,p_provider text,p_merchant text,
 p_customer text,p_provider_plan text,p_subscription text,p_checkout text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare r payment.siren_self_orders; evidence text; contract text;
begin
 select * into r from payment.siren_self_orders where reference=p_reference for update;
 if found then
   if r.checkout is null or r.expiry_event is not null or (r.provider,r.merchant,r.provider_plan,r.plan,r.checkout)
      is distinct from (p_provider,p_merchant,p_provider_plan,'siren-monthly-v1'::text,p_checkout)
   then raise exception 'Siren subscription mismatch'; end if;
   if r.closed_at is null then
     evidence:=payment.siren_self_evidence(r); contract:='siren-self:'||r.reference;
     insert into payment.software_contract_approvals(reference,signed_contract,evidence_sha256,tenant,payer,
       merchant,customer,provider,provider_plan,approved_at,expires_at)
     values(r.reference,contract,evidence,r.tenant,r.payer,r.merchant,p_customer,r.provider,r.provider_plan,
       r.accepted_at,clock_timestamp()+interval '15 minutes');
     insert into billing.accounts(owner_kind,owner_ref,unit) values('organization',r.tenant,'CREDITS') on conflict do nothing;
     perform payment.siren_enroll(contract,evidence,r.tenant,r.payer,r.provider,r.merchant,p_customer,r.plan);
     update payment.siren_self_orders set closed_at=clock_timestamp() where reference=r.reference;
   end if;
 end if;
 return payment.software_access_claim(p_reference,p_provider,p_merchant,p_customer,p_provider_plan,p_subscription,p_checkout);
end $$;

create function payment_api.siren_self_prepaid(p_reference uuid,p_provider text,p_merchant text,p_customer text,
 p_checkout text,p_charge text,p_event text,p_amount_minor integer,p_currency text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare r payment.siren_self_orders; w uuid; outcome jsonb;
begin
 select * into strict r from payment.siren_self_orders where reference=p_reference and provider=p_provider
   and merchant=p_merchant and plan='siren-usage-v1' and checkout=p_checkout and expiry_event is null
   and amount_minor=p_amount_minor and p_currency='USD' for update;
 if nullif(btrim(p_event),'') is null or nullif(btrim(p_charge),'') is null then raise exception 'missing payment proof'; end if;
 if r.closed_at is null then
   insert into billing.accounts(owner_kind,owner_ref,unit) values('organization',r.tenant,'CREDITS') on conflict do nothing;
   w:=payment.siren_enroll('siren-self:'||r.reference,payment.siren_self_evidence(r),r.tenant,r.payer,
     r.provider,r.merchant,p_customer,r.plan);
   insert into payment.siren_wallet_orders(order_id,agreement,obligation,request_id,mode,amount_minor,approval_id)
    select r.reference,agreement,w,r.reference,'prepaid',r.amount_minor,r.checkout from payment.siren_windows where obligation=w;
   update payment.siren_self_orders set closed_at=clock_timestamp() where reference=r.reference;
 end if;
 outcome:=payment_api.siren_wallet_event(r.provider,r.merchant,p_event,jsonb_build_object('kind','paid',
  'order_id',r.reference,'approval_id',r.checkout,'provider_customer',p_customer,'charge',p_charge,
  'amount_minor',r.amount_minor,'currency','USD'));
 if not exists(select from payment.siren_wallet_orders where order_id=r.reference and charge=p_charge and state in ('paid','refunded'))
 then raise exception 'Siren payment conflict'; end if;
 return outcome;
end $$;
revoke all on function payment_api.software_access_claim(uuid,text,text,text,text,text,text),
 payment_api.siren_self_prepaid(uuid,text,text,text,text,text,text,integer,text)
 from public,anon,authenticated,payment_app_rw,payment_app_ro,payment_pgrst;
grant execute on function payment_api.software_access_claim(uuid,text,text,text,text,text,text),
 payment_api.siren_self_prepaid(uuid,text,text,text,text,text,text,integer,text) to software_event_writer;
create function payment_api.siren_self_lookup(p_provider text,p_merchant text,p_checkout text)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('reference',reference,'amount_minor',amount_minor,'plan',plan)
  from payment.siren_self_orders where provider=p_provider and merchant=p_merchant and checkout=p_checkout and expiry_event is null),'{}'::jsonb)
$$;
revoke all on function payment_api.siren_self_lookup(text,text,text) from public,anon,authenticated,payment_app_ro,payment_app_rw,payment_pgrst;
grant execute on function payment_api.siren_self_lookup(text,text,text) to software_event_writer;

-- Only verified terminal, unpaid provider evidence may release a bound
-- checkout. Local deadlines and browser cancel redirects are not sufficient.
create function payment_api.siren_self_expire(p_provider text,p_merchant text,p_checkout text,p_status text,p_event text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare r payment.siren_self_orders;
begin
 select * into strict r from payment.siren_self_orders where provider=p_provider and merchant=p_merchant
   and checkout=p_checkout for update;
 if nullif(btrim(p_event),'') is null or not coalesce(
   (r.provider='stripe' and p_status='expired') or
   (r.provider='paypal' and r.plan='siren-monthly-v1' and p_status in ('CANCELLED','EXPIRED')) or
   (r.provider='paypal' and r.plan='siren-usage-v1' and p_status='VOIDED'),false)
 then raise exception 'invalid Siren expiry proof'; end if;
 if r.closed_at is not null then
   if r.expiry_status=p_status then return '{"result":"replay"}'; end if;
   raise exception 'Siren order already fulfilled';
 end if;
 update payment.siren_self_orders set closed_at=clock_timestamp(),expiry_event=p_event,expiry_status=p_status
  where reference=r.reference;
 return '{"result":"accepted"}';
end $$;
revoke all on function payment_api.siren_self_expire(text,text,text,text,text)
 from public,anon,authenticated,payment_app_ro,payment_app_rw,payment_pgrst;
grant execute on function payment_api.siren_self_expire(text,text,text,text,text) to software_event_writer;
notify pgrst,'reload schema';
commit;
