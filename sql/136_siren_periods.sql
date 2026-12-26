begin;
-- A provider period can straddle two calendar months. Preserve the original
-- month-only contract for legacy records. Window rows bind the exact end.
alter table payment.siren_usage_consents
 drop constraint siren_usage_consents_period_start_check,
 drop constraint siren_usage_consents_check,
 add check(isfinite(period_start) and approved_at<=period_start);
alter table bifurcate_metering.software_usage_terms drop constraint software_usage_terms_period_start_check;
create function payment.siren_end(p_obligation uuid,p_start timestamptz) returns timestamptz
language sql stable set search_path=pg_catalog set timezone='UTC' as $$
 select coalesce((select ends from payment.siren_windows where obligation=p_obligation and starts=p_start),p_start+interval '1 month')
$$;

-- Non-secret, verified destinations from protected provider check 51463855545.
do $$
begin
 update payment.siren_provider_config set paypal_webhook_id='6HY91155016619535',
   paypal_usage_webhook_id='3YV8279634895790W'
 where service='siren-observer/observability.v1'
   and (paypal_webhook_id is null or paypal_webhook_id='6HY91155016619535')
   and (paypal_usage_webhook_id is null or paypal_usage_webhook_id='3YV8279634895790W');
 if not found then raise exception 'unexpected PayPal destinations'; end if;
end $$;

-- Keep publication of verified, non-secret routing data separate from charges.
create function payment.configure_siren_paypal(p_merchant text,p_app text,p_subscription_hook text,p_usage_hook text)
returns void language plpgsql set search_path=pg_catalog as $$
begin
 if num_nonnulls(p_merchant,p_app,p_subscription_hook,p_usage_hook)<>4 then raise exception 'incomplete PayPal routing'; end if;
 update payment.siren_provider_config set paypal_merchant=p_merchant,paypal_app_id=p_app,
  paypal_webhook_id=p_subscription_hook,paypal_usage_webhook_id=p_usage_hook
 where service='siren-observer/observability.v1' and (paypal_merchant is null or paypal_merchant=p_merchant)
   and (paypal_app_id is null or paypal_app_id=p_app)
   and (paypal_webhook_id is null or paypal_webhook_id=p_subscription_hook)
   and (paypal_usage_webhook_id is null or paypal_usage_webhook_id=p_usage_hook);
 if not found then raise exception 'PayPal routing conflict'; end if;
end $$;

-- Only a prepared agreement admitted by the private contract verifier may be
-- opened. Resolving the model cannot create a new tenant, owner or price.
create function payment.open_siren_window(p_agreement uuid,p_start timestamptz,p_end timestamptz)
returns uuid language plpgsql set search_path=pg_catalog set timezone='UTC' as $$
declare
 a payment.siren_accounts; w payment.siren_windows;
 actor_id uuid; model uuid; wallet uuid; quota uuid;
begin
 select * into strict a from payment.siren_accounts where agreement=p_agreement and revoked_at is null for update;
 select * into w from payment.siren_windows where agreement=p_agreement and starts=p_start;
 if found then
  if w.ends<>p_end then raise exception 'Siren period replay conflict'; end if;
  return w.obligation;
 end if;
 if p_start<a.approved_at or exists(select from payment.siren_windows where agreement=p_agreement and
   tstzrange(starts,ends) && tstzrange(p_start,p_end)) then raise exception 'invalid Siren period'; end if;
 actor_id:=split_part(a.payer,':',3)::uuid;
 select id into strict wallet from billing.accounts where owner_kind='organization' and owner_ref=a.tenant and unit='CREDITS';
 select m.id into strict model from bifurcate_metering.models m join billing.accounts supplier on supplier.id=m.owner_account
 where supplier.owner_kind='organization' and supplier.owner_ref='siren-observer' and supplier.unit='CREDITS'
 and m.name='siren-observer/observability.v1' and m.revision=a.revision and m.price_atoms=0 and m.active and m.public;
 insert into payment.siren_windows(agreement,starts,ends) values(a.agreement,p_start,p_end) returning * into w;
 -- The monetary cap does not limit request counts. This is the maximum
 -- integral count representable by the existing numeric(30,9) quota field.
 quota:=(payment_api.bifurcate_quota_create(actor_id,array[a.tenant],model,wallet,'siren-observer/observability.v1',
  999999999999999999999,p_start,p_end,true,0,'software-usage:'||w.obligation)->>'id')::uuid;
 insert into payment.siren_usage_consents(obligation,quota_id,tenant,payer,provider,merchant,provider_customer,
   signed_contract,consent_sha256,revision,period_start,approved_at)
 values(w.obligation,quota,a.tenant,a.payer,a.provider,a.merchant,a.provider_customer,
   a.signed_contract,a.consent_sha256,a.revision,p_start,a.approved_at);
 insert into bifurcate_metering.software_usage_terms(quota_id,obligation,tenant,actor,model_id,resource_ref,merchant,
  provider,revision,consent_sha256,included,bundle_minor,ceiling_minor,period_start,environment,signed_contract,provider_customer)
 values(quota,w.obligation,a.tenant,actor_id,model,'siren-observer/observability.v1',a.merchant,a.provider,a.revision,a.consent_sha256,
  case when a.revision='siren-monthly-v1' then 1000 else 0 end,1,2000,p_start,'production',a.signed_contract,a.provider_customer);
 return w.obligation;
end $$;

create function payment.siren_enroll(p_signed_contract text,p_consent_sha256 text,p_tenant text,p_payer text,
 p_provider text,p_merchant text,p_provider_customer text,p_revision text)
returns uuid language plpgsql security definer set search_path=pg_catalog set timezone='UTC' as $$
declare a payment.siren_accounts; t timestamptz;
begin
 if not exists(select from payment.siren_provider_config where
   (p_provider='stripe' and stripe_account=p_merchant and p_provider_customer ~ '^cus_[A-Za-z0-9]+$')
   or (p_provider='paypal' and paypal_merchant=p_merchant and paypal_app_id is not null
    and paypal_webhook_id is not null and paypal_usage_webhook_id is not null and p_provider_customer ~ '^[2-9A-HJ-NP-Z]{13}$'))
  or not exists(select from bifurcate_metering.siren_merchants where provider=p_provider and merchant=p_merchant and enabled)
  then raise exception 'unverified provider'; end if;
 if p_revision='siren-monthly-v1' and not exists(select from payment.software_contract_approvals x
  join payment.software_contract_offers o using(provider,provider_plan)
  where (x.signed_contract,x.evidence_sha256,x.tenant,x.payer,x.provider,x.merchant,x.customer)=
   (p_signed_contract,p_consent_sha256,p_tenant,p_payer,p_provider,p_merchant,p_provider_customer)
   and x.revoked_at is null and o.plan=p_revision and o.service='siren-observer/observability.v1' and o.amount_minor=900)
 then raise exception 'signed agreement missing'; end if;
 insert into payment.siren_accounts(signed_contract,consent_sha256,tenant,payer,provider,merchant,provider_customer,revision,settlement)
 values(p_signed_contract,p_consent_sha256,p_tenant,p_payer,p_provider,p_merchant,p_provider_customer,p_revision,
  case when p_revision='siren-monthly-v1' then 'postpaid' else 'prepaid' end)
 on conflict(signed_contract) do nothing;
 select * into strict a from payment.siren_accounts where signed_contract=p_signed_contract and revoked_at is null and
  (consent_sha256,tenant,payer,provider,merchant,provider_customer,revision)=
  (p_consent_sha256,p_tenant,p_payer,p_provider,p_merchant,p_provider_customer,p_revision) for update;
 if p_revision='siren-usage-v1' then
   select starts into t from payment.siren_windows where agreement=a.agreement order by starts desc limit 1;
   if t is null then t:=clock_timestamp(); end if;
   return payment.open_siren_window(a.agreement,t,date_trunc('month',t)+interval '1 month');
 end if;
 return a.agreement;
end $$;

create function payment.on_siren_paid() returns trigger language plpgsql security definer set search_path=pg_catalog as $$
declare a payment.siren_accounts;
begin
 select acc.* into a from payment.siren_accounts acc join payment.software_contract_approvals x
  on x.signed_contract=acc.signed_contract and x.evidence_sha256=acc.consent_sha256
 where x.subscription=new.subscription and x.provider=new.provider and x.merchant=new.merchant
  and x.revoked_at is null and acc.revoked_at is null and acc.revision='siren-monthly-v1';
 if found and new.ends>statement_timestamp() then
   perform payment.open_siren_window(a.agreement,greatest(a.approved_at,new.starts),new.ends);
 end if;
 return new;
end $$;
create trigger activate_siren after insert on payment.software_access_events for each row
 when(new.kind='paid' and new.amount_minor=900 and new.currency='USD') execute function payment.on_siren_paid();

create function payment_api.siren_checkout_quota(p_actor uuid,p_tenants text[],p_tenant text,p_plan text)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('allowed',true,'provider',a.provider,'merchant',a.merchant,
 'signed_contract',a.signed_contract,'provider_customer',a.provider_customer,'proof',
 jsonb_build_object('agreement',a.agreement,'consent_sha256',a.consent_sha256))
 from payment.siren_accounts a join bifurcate_metering.siren_merchants sm using(provider,merchant)
 where sm.enabled and a.tenant=p_tenant and p_tenant=any(p_tenants) and a.payer='re8ch:user:'||p_actor
 and a.revision=p_plan and p_plan='siren-monthly-v1' and a.revoked_at is null),
 payment_api.siren_consumer_quota(p_actor,p_tenants,p_tenant,p_plan))
$$;

-- Pinned v1 guards are retained for contracts without a verified window.
create or replace function bifurcate_metering.bind_software_usage_terms() returns trigger language plpgsql
set search_path=pg_catalog as $$
begin
 if tg_op='UPDATE' then
   if old.revoked_at is not null or new.revoked_at is null or
      (to_jsonb(new)-'revoked_at')<>(to_jsonb(old)-'revoked_at') then
     raise exception 'immutable usage terms';
   end if;
   new.revoked_at:=clock_timestamp();
   return new;
 end if;
 select acc.approved_at into new.approved_at
 from payment.siren_windows w join payment.siren_accounts acc using(agreement)
 where w.obligation=new.obligation and w.starts=new.period_start and acc.revoked_at is null
  and (acc.tenant,acc.payer,acc.signed_contract,acc.consent_sha256,acc.provider,acc.merchant,acc.provider_customer,acc.revision)=
   (new.tenant,'re8ch:user:'||new.actor,new.signed_contract,new.consent_sha256,new.provider,new.merchant,new.provider_customer,new.revision);
 if not found then
   new.approved_at:=clock_timestamp();
   if new.period_start<>date_trunc('month',new.period_start,'UTC') then raise exception 'legacy period must start at UTC month boundary'; end if;
 end if;
 if not exists (
   select 1 from bifurcate_metering.quotas q
   join bifurcate_metering.models m on m.id=q.model_id
   join billing.accounts a on a.id=q.consumer_account
   join billing.accounts supplier on supplier.id=m.owner_account
   where supplier.owner_kind='organization' and supplier.owner_ref='siren-observer'
   and m.name='siren-observer/observability.v1' and m.revision=new.revision
   and m.meter='catalog.siren.request' and m.measurement_unit='successful request'
   and m.bundle_quantity=1 and (q.capacity<=new.included+2000 or exists(
     select from payment.siren_windows where obligation=new.obligation and starts=q.starts_at and ends=q.ends_at))
   and q.starts_at=new.period_start and q.ends_at=payment.siren_end(new.obligation,new.period_start)
   and q.id=new.quota_id and q.actor=new.actor and q.model_id=new.model_id
   and a.owner_kind='organization' and a.owner_ref=new.tenant
   and q.allow_provider and q.resource_ref=new.resource_ref and q.request_key='software-usage:'||new.obligation::text
   and q.starts_at>=new.approved_at and q.state='active' and q.consumed=0
   and m.price_atoms=0 and q.budget_atoms=0
   for update of q
 ) then raise exception 'unapproved usage scope'; end if;
 return new;
end $$;
create or replace function payment_api.close_software_usage(p_quota uuid) returns jsonb
language plpgsql security invoker set search_path=pg_catalog as $$
declare
 t bifurcate_metering.software_usage_terms;
 q bifurcate_metering.quotas;
 m bifurcate_metering.models;
 s bifurcate_metering.software_usage_statements;
 n numeric;
 fingerprint text;
 overage numeric;
 cents numeric;
begin
 select * into strict t from bifurcate_metering.software_usage_terms where quota_id=p_quota for update;
 if t.revoked_at is not null then raise exception 'revoked usage terms'; end if;
 select * into s from bifurcate_metering.software_usage_statements where quota_id=p_quota;
 if found then return to_jsonb(s); end if;
 select * into strict q from bifurcate_metering.quotas where id=p_quota for update;
 select * into strict m from bifurcate_metering.models where id=q.model_id;
 if q.state<>'closed' or q.ends_at>now() or q.committed_atoms<>0 or q.settled_atoms<>0
    or q.budget_atoms<>0 or m.price_atoms<>0 or t.model_id<>q.model_id
    or t.period_start<>q.starts_at or t.approved_at>q.starts_at
    or q.ends_at<>payment.siren_end(t.obligation,t.period_start)
    or t.resource_ref<>q.resource_ref or t.actor<>q.actor then
   raise exception 'quota cannot be collected';
 end if;
 select coalesce(sum(quantity),0),
   encode(sha256(convert_to(coalesce(string_agg(id::text||':'||quantity::text||':'||evidence_sha256,',' order by id),''),'UTF8')),'hex')
 into n,fingerprint from bifurcate_metering.measurements
 where quota_id=p_quota and state='settled' and charge_atoms=0 and refunded_atoms=0
 and period_start>=q.starts_at and period_end<=q.ends_at;
 if n<>q.consumed or exists(select from bifurcate_metering.measurements where quota_id=p_quota
    and (state<>'settled' or charge_atoms<>0 or refunded_atoms<>0 or period_start<q.starts_at or period_end>q.ends_at or quantity<>trunc(quantity)))
 then raise exception 'usage evidence mismatch'; end if;
 if exists (
   select from bifurcate_metering.measurements own
   join bifurcate_metering.measurements other on other.event_id=own.event_id and other.quota_id<>own.quota_id
   join bifurcate_metering.quotas oq on oq.id=other.quota_id
   join bifurcate_metering.models om on om.id=oq.model_id
   where own.quota_id=p_quota and oq.consumer_account=q.consumer_account and om.meter=m.meter
 ) then raise exception 'repeated source event'; end if;
 overage:=greatest(n-t.included,0);
 -- Prorate across the whole period. Round fractional cents up once.
 cents:=div(overage*t.bundle_minor,m.bundle_quantity)
       + case when mod(overage*t.bundle_minor,m.bundle_quantity)>0 then 1 else 0 end;
 cents:=least(cents,t.ceiling_minor);
 insert into bifurcate_metering.software_usage_statements(quota_id,quantity,excess,amount_minor,evidence_sha256)
 values(p_quota,n,overage,cents,fingerprint) returning * into s;
 return to_jsonb(s);
end $$;
create or replace view bifurcate_metering.active_siren_terms as
 select t.tenant,t.actor,t.revision,t.obligation,t.quota_id,t.model_id,t.provider,t.merchant,t.signed_contract,t.provider_customer
 from bifurcate_metering.software_usage_terms t
 join bifurcate_metering.siren_merchants sm on sm.provider=t.provider and sm.merchant=t.merchant and sm.enabled
 join bifurcate_metering.quotas q on q.id=t.quota_id
 join bifurcate_metering.models m on m.id=q.model_id
 join billing.accounts a on a.id=q.consumer_account
 join billing.accounts supplier on supplier.id=m.owner_account
 where t.environment='production' and supplier.owner_kind='organization' and supplier.owner_ref='siren-observer'
 and t.revoked_at is null and t.approved_at<=q.starts_at and t.period_start=q.starts_at
 and q.actor=t.actor and q.resource_ref=t.resource_ref and q.model_id=t.model_id
 and q.request_key='software-usage:'||t.obligation::text and (q.capacity<=t.included+2000 or exists(
  select from payment.siren_windows w join payment.siren_accounts acc using(agreement)
  where w.obligation=t.obligation and w.starts=q.starts_at and w.ends=q.ends_at and acc.revoked_at is null))
 and a.owner_kind='organization' and a.owner_ref=t.tenant and q.allow_provider
 and q.ends_at=payment.siren_end(t.obligation,t.period_start)
 and q.state='active' and q.starts_at<=statement_timestamp() and statement_timestamp()<q.ends_at
 and q.capacity-q.consumed>=1 and q.budget_atoms=0 and m.price_atoms=0 and m.active
 and m.name='siren-observer/observability.v1' and m.revision=t.revision
 and m.meter='catalog.siren.request' and m.measurement_unit='successful request' and m.bundle_quantity=1;

create or replace function payment_api.export_siren_usage(p_quota uuid,p_provider text,p_merchant text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare
 t bifurcate_metering.software_usage_terms;
 s bifurcate_metering.software_usage_statements;
 result jsonb;
begin
 select * into strict t from bifurcate_metering.software_usage_terms where quota_id=p_quota for update;
 -- Wallet settlement is the sole collector for enrolled periods.
 if exists(select from payment.siren_windows where obligation=t.obligation) then return null; end if;
 if t.environment<>'production' or t.revoked_at is not null
    or (p_provider,p_merchant) is distinct from (t.provider,t.merchant)
    or not exists(select from bifurcate_metering.siren_merchants
       where (provider,merchant)=(t.provider,t.merchant) and enabled for share)
 then raise exception 'unapproved usage export'; end if;

 select payload into result from bifurcate_metering.siren_usage_exports where quota_id=p_quota;
 if found then return result; end if;
 perform payment_api.close_software_usage(p_quota);
 select * into strict s from bifurcate_metering.software_usage_statements where quota_id=p_quota;
 -- Keep subminimum amounts on the statement without rounding up.
 if s.amount_minor=0 or (t.provider='stripe' and s.amount_minor<50) then return null; end if;
 result:=jsonb_build_object('obligation',t.obligation,'quota_id',p_quota,
   'tenant',t.tenant,'payer','re8ch:user:'||t.actor,'provider',t.provider,'merchant',t.merchant,
   'provider_customer',t.provider_customer,'signed_contract',t.signed_contract,
   'consent_sha256',t.consent_sha256,'revision',t.revision,
   'period_start',t.period_start,'period_end',t.period_start+interval '1 month',
   'amount_minor',s.amount_minor,'currency','USD','evidence_sha256',s.evidence_sha256);
 insert into bifurcate_metering.siren_usage_exports(quota_id,obligation,payload)
 values(p_quota,t.obligation,result);
 return result;
end $$;
create or replace function payment_api.import_siren_usage(p_statement jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog set timezone='UTC' as $$
declare
 c payment.siren_usage_consents;
 saved jsonb;
 amount integer;
 result text:='accepted';
begin
 select * into strict c from payment.eligible_siren_usage
 where obligation=(p_statement->>'obligation')::uuid for update;
 amount:=(p_statement->>'amount_minor')::integer;
 if exists(select from payment.siren_windows where obligation=c.obligation)
   or c.period_start+interval '1 month'>statement_timestamp()
   or amount not between (case when c.provider='stripe' then 50 else 1 end) and 2000
   or (p_statement->>'evidence_sha256' ~ '^[a-f0-9]{64}$') is not true
   or p_statement is distinct from (to_jsonb(c)-'approved_at'-'revoked_at')||
       jsonb_build_object('period_end',c.period_start+interval '1 month','amount_minor',amount,
         'currency','USD','evidence_sha256',p_statement->>'evidence_sha256')
   or amount is null then
   raise exception 'invalid usage statement';
 end if;
 insert into payment.siren_usage_statements(obligation,payload) values(c.obligation,p_statement)
 on conflict(obligation) do nothing;
 if not found then
   select payload into strict saved from payment.siren_usage_statements where obligation=c.obligation;
   if saved<>p_statement then raise exception 'conflicting usage replay'; end if;
   result:='replay';
 end if;
 return jsonb_build_object('result',result,'obligation',c.obligation);
end $$;
create or replace function payment_api.software_quota_state(
 p_tenant text,p_payer text,p_plan text,p_proof jsonb,p_reference uuid
) returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 with consent as (
  select c.* from payment.siren_usage_consents c
  where c.tenant=p_tenant and c.payer=p_payer and c.revision=p_plan
    and c.revoked_at is null and c.period_start<=statement_timestamp()
    and statement_timestamp()<payment.siren_end(c.obligation,c.period_start)
    and not exists(select from payment.siren_windows w join payment.siren_accounts acc using(agreement)
     where w.obligation=c.obligation and (acc.revoked_at is not null or (acc.revision='siren-usage-v1'
       and w.prepaid_minor+w.postpaid_minor<2000 and not (
         (acc.settlement='prepaid' and acc.balance_minor>0) or
         (acc.settlement='postpaid' and exists(select from payment.siren_wallet_orders o
          where o.agreement=acc.agreement and o.mode='postpaid' and o.state='authorized'))))))
    and p_proof=jsonb_build_object(
      'quota_id',c.quota_id,'obligation_id',c.obligation,'provider',c.provider,
      'merchant',c.merchant,'provider_customer',c.provider_customer,
      'signed_contract',c.signed_contract,'consent_sha256',c.consent_sha256)
 ), approval as (
  select a.* from consent c join payment.software_contract_approvals a
    on (a.signed_contract,a.evidence_sha256,a.provider,a.merchant,a.customer,a.tenant,a.payer)=
       (c.signed_contract,c.consent_sha256,c.provider,c.merchant,c.provider_customer,c.tenant,c.payer)
  where c.revision='siren-monthly-v1' and a.revoked_at is null
 )
 select jsonb_build_object(
 'checkout_ready',exists(
    select from payment.siren_accounts acc join payment.software_contract_approvals x
     on (x.signed_contract,x.evidence_sha256,x.customer,x.provider,x.merchant,x.tenant,x.payer)=
        (acc.signed_contract,acc.consent_sha256,acc.provider_customer,acc.provider,acc.merchant,acc.tenant,acc.payer)
    join bifurcate_metering.siren_merchants sm on (sm.provider,sm.merchant)=(acc.provider,acc.merchant)
    where acc.tenant=p_tenant and acc.payer=p_payer and acc.revision=p_plan and p_plan='siren-monthly-v1'
     and acc.revoked_at is null and x.revoked_at is null and x.claimed_at is null and sm.enabled
     and x.reference=p_reference and x.expires_at>statement_timestamp()
     and p_proof=jsonb_build_object('agreement',acc.agreement,'consent_sha256',acc.consent_sha256))
   or exists(select from approval a where a.reference=p_reference
   and a.claimed_at is null and a.expires_at>statement_timestamp()),
 'allowed',p_reference is null and (
   exists(select from consent where revision='siren-usage-v1') or exists(
    select from approval a
    join payment.software_access_bindings b using(provider,merchant,subscription)
    join payment.software_access_events e using(provider,merchant,subscription)
    where a.claimed_at is not null and b.service='siren-observer/observability.v1'
      and (b.plan,b.tenant,b.payer,b.customer,b.provider_plan)=(p_plan,p_tenant,p_payer,a.customer,a.provider_plan)
      and b.amount_minor=900 and b.currency='USD' and b.period_months=1
      and e.kind='paid' and e.starts<=statement_timestamp() and statement_timestamp()<e.ends
      and not exists(select from payment.software_access_events x
        where (x.provider,x.merchant,x.subscription)=(b.provider,b.merchant,b.subscription)
          and x.kind='cancelled' and x.ends<=statement_timestamp())
      and e.amount_minor>coalesce((select sum(x.amount_minor) from payment.software_access_events x
        where (x.provider,x.merchant,x.subscription,x.charge)=(e.provider,e.merchant,e.subscription,e.charge)
          and x.kind='refunded'),0)
 )))
$$;

-- Successful requests are inserted once by the existing quota RPC under
-- a FOR UPDATE lock. Cash posting is atomic with recording, not a second call.
create function payment.siren_meter_cash() returns trigger language plpgsql security definer set search_path=pg_catalog as $$
declare
 a payment.siren_accounts; w payment.siren_windows; fee integer; included integer;
 t bifurcate_metering.software_usage_terms; q bifurcate_metering.quotas;
begin
 select * into t from bifurcate_metering.software_usage_terms where quota_id=new.quota_id;
 if not found then return new; end if;
 select acc.* into a from payment.siren_accounts acc join payment.siren_windows win using(agreement)
 where win.obligation=t.obligation for update of acc;
 if not found then return new; end if;
 select * into strict w from payment.siren_windows where obligation=t.obligation for update;
 select * into strict q from bifurcate_metering.quotas where id=new.quota_id;
 if a.revoked_at is not null or t.revoked_at is not null or w.finalized_at is not null or
    not exists(select from payment.siren_usage_consents where obligation=w.obligation and revoked_at is null)
    or not exists(select from bifurcate_metering.siren_merchants where provider=a.provider and merchant=a.merchant and enabled)
    or new.quantity<>trunc(new.quantity) or new.charge_atoms<>0 or new.period_start<w.starts or new.period_end>w.ends
    or w.starts>statement_timestamp() or w.ends<=statement_timestamp()
    or (a.revision='siren-monthly-v1' and not exists(select from payment.eligible_siren_usage where obligation=w.obligation))
 then raise exception 'invalid Siren measurement'; end if;
 included:=case when a.revision='siren-monthly-v1' then 1000 else 0 end;
 fee:=least(greatest(q.consumed+new.quantity-included,0),2000)-w.prepaid_minor-w.postpaid_minor;
 if fee=0 then return new; end if;
 if fee<0 or fee>new.quantity then raise exception 'Siren metering mismatch'; end if;
 if a.settlement='prepaid' then
   if a.balance_minor<fee then raise exception 'Siren balance insufficient'; end if;
   insert into payment.siren_cash_entries(agreement,measurement,amount_minor) values(a.agreement,new.id,-fee);
   update payment.siren_accounts set balance_minor=balance_minor-fee where agreement=a.agreement;
   update payment.siren_windows set prepaid_minor=prepaid_minor+fee where obligation=w.obligation;
 else
   if a.revision='siren-usage-v1' and not exists(select from payment.siren_wallet_orders
     where agreement=a.agreement and mode='postpaid' and state='authorized')
   then raise exception 'monthly authorization required'; end if;
   update payment.siren_windows set postpaid_minor=postpaid_minor+fee where obligation=w.obligation;
 end if;
 return new;
end $$;
create trigger siren_meter_cash after insert on bifurcate_metering.measurements
 for each row execute function payment.siren_meter_cash();

-- Period closeout, small-balance carry and top-up scheduling share the same
-- account lock as inbound receipts. A queued order never means money received.
create function payment.prepare_siren_orders(p_provider text,p_merchant text)
returns void language plpgsql set search_path=pg_catalog set timezone='UTC' as $$
declare
 a payment.siren_accounts; w payment.siren_windows; c payment.siren_usage_consents;
 charge integer; floor_minor integer:=case when p_provider='stripe' then 50 else 1 end;
 receipt jsonb; due_total integer; mandate payment.siren_wallet_orders;
begin
 for a in select acc.* from payment.siren_accounts acc
   join bifurcate_metering.siren_merchants sm using(provider,merchant)
   where acc.provider=p_provider and acc.merchant=p_merchant and sm.enabled and acc.revoked_at is null
    and exists(select from payment.siren_windows win where win.agreement=acc.agreement and win.finalized_at is null
      and (win.ends<=statement_timestamp() or (acc.settlement='prepaid' and acc.balance_minor=0
        and win.prepaid_minor+win.postpaid_minor<2000)))
   order by acc.agreement for update of acc skip locked loop
   for w in select * from payment.siren_windows where agreement=a.agreement and finalized_at is null
    and starts<=statement_timestamp() order by starts for update loop
     select * into strict c from payment.siren_usage_consents where obligation=w.obligation;
     if c.revoked_at is not null then continue; end if;
     if w.ends<=statement_timestamp() then
       if a.revision='siren-usage-v1' and not exists(select from payment.siren_windows where agreement=a.agreement and starts>=w.ends) then
         perform payment.open_siren_window(a.agreement,date_trunc('month',statement_timestamp()),
          date_trunc('month',statement_timestamp())+interval '1 month');
       end if;
       if not exists(select from bifurcate_metering.quotas where id=c.quota_id for update skip locked)
        or exists(select from bifurcate_metering.measurements where quota_id=c.quota_id and state<>'settled') then continue; end if;
       perform payment_api.bifurcate_quota_close(split_part(a.payer,':',3)::uuid,array[a.tenant],c.quota_id);
       receipt:=payment_api.close_software_usage(c.quota_id);
       if (receipt->>'amount_minor')::integer<>w.prepaid_minor+w.postpaid_minor then raise exception 'Siren billing mismatch'; end if;
       due_total:=w.postpaid_minor+a.deferred_minor;
       charge:=least(2000,due_total);
       if charge>=floor_minor then
         select * into mandate from payment.siren_wallet_orders where agreement=a.agreement and state='authorized' and mode='postpaid';
         if not found then continue; end if;
         insert into payment.siren_wallet_orders(agreement,obligation,request_id,mode,amount_minor,method_id,authorized_limit)
         values(a.agreement,w.obligation,gen_random_uuid(),'postpaid',charge,mandate.method_id,mandate.authorized_limit);
         due_total:=due_total-charge;
       end if;
       update payment.siren_accounts set deferred_minor=due_total where agreement=a.agreement returning * into a;
       update payment.siren_windows set finalized_at=clock_timestamp() where obligation=w.obligation;
     elsif a.settlement='prepaid' and a.balance_minor=0 and w.prepaid_minor+w.postpaid_minor<2000 then
       select * into mandate from payment.siren_wallet_orders where agreement=a.agreement and state='authorized' and mode='auto_topup';
       if not found or exists(select from payment.siren_wallet_orders where agreement=a.agreement and
         ((state='pending' and mode='prepaid') or (state='failed' and mode='auto_topup' and created_at>=mandate.created_at)))
       then continue; end if;
       charge:=least(2000-w.prepaid_minor-w.postpaid_minor,mandate.authorized_limit,
        (select auto_topup_amount_cents from payment.siren_settings));
       if charge>=floor_minor then
         insert into payment.siren_wallet_orders(agreement,obligation,request_id,mode,amount_minor,method_id,authorized_limit)
         values(a.agreement,w.obligation,gen_random_uuid(),'auto_topup',charge,mandate.method_id,mandate.authorized_limit)
         on conflict do nothing;
       end if;
     end if;
   end loop;
 end loop;
end $$;

revoke all on function payment.siren_end(uuid,timestamptz),payment.configure_siren_paypal(text,text,text,text),
 payment.open_siren_window(uuid,timestamptz,timestamptz),payment.siren_enroll(text,text,text,text,text,text,text,text),
 payment.on_siren_paid(),payment.siren_meter_cash(),payment.prepare_siren_orders(text,text),
 payment_api.siren_checkout_quota(uuid,text[],text,text)
 from public,anon,authenticated,payment_app_ro,payment_app_rw,payment_pgrst,software_contract_approver,software_event_writer;
grant execute on function payment.siren_enroll(text,text,text,text,text,text,text,text) to software_contract_approver;
grant execute on function payment_api.siren_checkout_quota(uuid,text[],text,text) to payment_app_ro;
notify pgrst,'reload schema';
commit;
