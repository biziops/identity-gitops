begin;

-- An explicit USD price book. No conversion to or from Credits.
create table payment.product_plans (
 plan text primary key,
 service_ref text unique not null,
 seller text not null,
 meter text not null,
 units_per_cent integer not null check(units_per_cent>0)
);
insert into payment.product_plans values
 ('eighti-agent-runtime-v1','8iops/agent-runtime.v1','8iops','successful_calls',1),
 ('eighti-tool-catalog-v1','8iops/tool-catalog.v1','8iops','successful_calls',1),
 ('ledger-instance-v1','platform/application.ledger.v1','admin','instance_runtime',3600);

create table payment.product_orders (
 reference uuid primary key default gen_random_uuid(),
 tenant text not null check(btrim(tenant)<>''),
 payer text not null check(payer ~ '^re8ch:user:[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'),
 plan text not null references payment.product_plans,
 terms text not null check(terms=plan||'.1'),
 provider text not null, merchant text not null,
 foreign key(provider,merchant) references bifurcate_metering.siren_merchants,
 amount_minor integer not null default 500 check(amount_minor=500),
 currency text not null default 'USD' check(currency='USD'),
 accepted_at timestamptz not null default clock_timestamp(),
 checkout text, customer text, charge text,
 unique(provider,merchant,checkout), unique(provider,merchant,charge),
 closed_at timestamptz, expiry_status text,
 refunded_minor integer not null default 0 check(refunded_minor between 0 and amount_minor),
 check((closed_at is null and charge is null and expiry_status is null) or
       (closed_at is not null and checkout is not null and num_nonnulls(charge,expiry_status)=1))
);
create unique index product_pending on payment.product_orders(tenant,plan) where closed_at is null;

create table payment.product_events (
 provider text not null, merchant text not null, event text not null check(btrim(event)<>''),
 reference uuid not null references payment.product_orders,
 kind text not null, amount_minor integer not null,
 fingerprint bytea not null, received_at timestamptz not null default clock_timestamp(),
 primary key(provider,merchant,event)
);
create table payment.product_wallets (
 tenant text not null, plan text not null references payment.product_plans,
 primary key(tenant,plan), enrolled_at timestamptz not null default clock_timestamp(),
 -- Negative only after refund of spent funds. A later reload pays down that deficit.
 units bigint not null
);
create table payment.product_debits (
 event_id text primary key check(btrim(event_id)<>''),
 tenant text not null, plan text not null,
 foreign key(tenant,plan) references payment.product_wallets,
 quantity bigint not null check(quantity>0), observed_at timestamptz not null,
 unbilled_units bigint not null default 0 check(unbilled_units between 0 and quantity)
);
revoke all on payment.product_plans,payment.product_orders,payment.product_events,
 payment.product_wallets,payment.product_debits from public,anon,authenticated,payment_app_ro,
 payment_app_rw,payment_pgrst,software_event_writer,software_contract_approver;

-- Replaced only when the delegated-read authority can prove this tenant's binding.
create function payment.product_eighti_ready(p_tenant text,p_service_ref text)
returns boolean language sql stable set search_path=pg_catalog as $$ select false $$;

-- Recent billing evidence alone is insufficient: provisioning, suspension on
-- exhaustion and recovery must be independently verified before enabling sales.
create function payment.product_ledger_ready(p_tenant text)
returns boolean language sql stable set search_path=pg_catalog as $$ select false $$;

create function payment.product_ready(p_tenant text,p_service_ref text)
returns boolean language sql stable set search_path=pg_catalog as $$
 select exists(select from billing.services s join payment.product_plans p using(service_ref)
  where s.service_ref=p_service_ref and s.owner_tenant_ref=p.seller and s.lifecycle='published'
    and s.provider_healthy and s.pricing_mode='metered' and
    case when p.meter='instance_runtime' then payment.product_ledger_ready(p_tenant) and exists(
     select from billing.usage_events u join billing.accounts a on a.id=u.account_id
     where a.owner_kind='organization' and a.owner_ref=p_tenant and a.unit='CREDITS'
       and u.service_ref=p_service_ref and u.meter_code=p.meter and u.source_kind='platform_gateway'
       and u.period_end between now()-interval '5 minutes' and now()
       and u.received_at>=now()-interval '5 minutes')
    else payment.product_eighti_ready(p_tenant,p_service_ref) end)
$$;

create function payment_api.product_access(p_tenant text,p_service_ref text)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('enrolled',true,'allowed',w.units>0,
  'balance_minor',greatest(0,w.units)/p.units_per_cent,'remaining_units',greatest(0,w.units))
 from payment.product_wallets w join payment.product_plans p using(plan)
 where w.tenant=p_tenant and p.service_ref=p_service_ref),
 '{"enrolled":false,"allowed":false,"balance_minor":0,"remaining_units":0}'::jsonb)
$$;

create function payment_api.product_wallet(p_tenant text,p_payer text,p_plan text)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog as $$
declare p payment.product_plans; a jsonb; r payment.product_orders; pending boolean;
begin
 perform payment.siren_self_identity(p_tenant,p_payer);
 select * into strict p from payment.product_plans where plan=p_plan;
 a:=payment_api.product_access(p_tenant,p.service_ref);
 select * into r from payment.product_orders where tenant=p_tenant and plan=p_plan and payer=p_payer
  order by (closed_at is null) desc,accepted_at desc limit 1;
 pending:=found and r.closed_at is null;
 return a||jsonb_build_object('plan',p_plan,'currency','USD','provider',coalesce(r.provider,''),
  'pending',pending,'ready',payment.product_ready(p_tenant,p.service_ref),
  'reference',case when pending then r.reference end,'checkout',case when pending then coalesce(r.checkout,'') else '' end,
  'status',case when pending and r.checkout is null and r.accepted_at<=now()-interval '4 hours' then 'reconciliation_required'
   when pending then 'pending' when (a->>'allowed')::boolean then 'active'
   when (a->>'enrolled')::boolean then 'exhausted' else 'none' end);
end $$;

create function payment_api.product_checkout(p_tenant text,p_payer text,p_plan text,p_provider text,p_accepted boolean)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare p payment.product_plans; m text; r payment.product_orders;
begin
 perform payment.siren_self_identity(p_tenant,p_payer);
 if p_accepted is not true then raise exception 'product terms required'; end if;
 select * into strict p from payment.product_plans where plan=p_plan;
 if not payment.product_ready(p_tenant,p.service_ref) then raise exception 'product unavailable'; end if;
 select sm.merchant into strict m from payment.siren_provider_config c
 join bifurcate_metering.siren_merchants sm on sm.enabled and sm.provider=p_provider and (
  (sm.provider='stripe' and sm.merchant=c.stripe_account) or
  (sm.provider='paypal' and sm.merchant=c.paypal_merchant and c.paypal_app_id is not null
   and c.paypal_usage_webhook_id is not null));
 insert into payment.product_orders as o(tenant,payer,plan,terms,provider,merchant)
 values(p_tenant,p_payer,p_plan,p_plan||'.1',p_provider,m)
 on conflict(tenant,plan) where closed_at is null do update set tenant=excluded.tenant
 returning * into r;
 if r.payer<>p_payer or (r.checkout is null and r.accepted_at<=clock_timestamp()-interval '4 hours') then
  return '{"status":"reconciliation_required"}';
 end if;
 return jsonb_build_object('reference',r.reference,'provider',r.provider,'merchant',r.merchant,
  'plan',r.plan,'service',p.service_ref,'amount_minor',r.amount_minor,'currency',r.currency,
  'checkout',coalesce(r.checkout,''),'pending_conflict',(r.provider,r.merchant) is distinct from (p_provider,m),
  'checkout_expires',floor(extract(epoch from r.accepted_at+interval '4 hours'))::bigint);
end $$;

create function payment_api.product_bind(p_tenant text,p_payer text,p_reference uuid,p_checkout text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
begin
 perform payment.siren_self_identity(p_tenant,p_payer);
 if exists(select from payment.siren_self_orders where checkout=p_checkout)
 or exists(select from payment.siren_wallet_orders where approval_id=p_checkout)
 then raise exception 'foreign checkout'; end if;
 update payment.product_orders set checkout=p_checkout
 where reference=p_reference and tenant=p_tenant and payer=p_payer and closed_at is null
   and (checkout is null or checkout=p_checkout) and accepted_at>clock_timestamp()-interval '4 hours'
   and ((provider='stripe' and p_checkout ~ '^cs_live_[A-Za-z0-9]+$')
     or (provider='paypal' and p_checkout ~ '^[A-Z0-9]{8,64}$'));
 if not found then raise exception 'product checkout mismatch'; end if;
 return '{"result":"accepted"}';
end $$;

create function payment_api.product_lookup(p_provider text,p_merchant text,p_checkout text,p_charge text)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('reference',reference,'provider',provider,'merchant',merchant,
  'plan',plan,'amount_minor',amount_minor,'currency',currency,'checkout',checkout,'charge',coalesce(charge,''))
  from payment.product_orders where provider=p_provider and merchant=p_merchant and expiry_status is null
   and (checkout=nullif(p_checkout,'') or charge=nullif(p_charge,''))
   and (nullif(p_checkout,'') is null or checkout=p_checkout)
   and (nullif(p_charge,'') is null or charge=p_charge or charge is null)), '{}'::jsonb)
$$;

create function payment_api.product_expire(p_provider text,p_merchant text,p_checkout text,p_status text,p_event text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare r payment.product_orders;
begin
 if ((p_provider='stripe' and p_status='expired') or (p_provider='paypal' and p_status='VOIDED'))
   is not true then raise exception 'invalid expiry'; end if;
 select * into strict r from payment.product_orders where provider=p_provider and merchant=p_merchant
   and checkout=p_checkout for update;
 if r.expiry_status=p_status then return '{"result":"replay"}'; end if;
 if r.closed_at is not null then raise exception 'product already paid'; end if;
 insert into payment.product_events(provider,merchant,event,reference,kind,amount_minor,fingerprint)
 values(p_provider,p_merchant,p_event,r.reference,p_status,0,sha256(convert_to(p_checkout,'UTF8')));
 update payment.product_orders set closed_at=clock_timestamp(),expiry_status=p_status where reference=r.reference;
 return '{"result":"accepted"}';
end $$;

create function payment_api.product_prepaid(p_provider text,p_merchant text,p_reference uuid,p_checkout text,
 p_customer text,p_charge text,p_event text,p_amount_minor integer,p_currency text,p_kind text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare r payment.product_orders; delta bigint; fp bytea;
begin
 select * into strict r from payment.product_orders where reference=p_reference and provider=p_provider
  and merchant=p_merchant and checkout=p_checkout and expiry_status is null for update;
 if (p_currency='USD' and p_kind in ('paid','refunded') and p_amount_minor between 1 and 500
    and btrim(p_event)<>'' and btrim(p_charge)<>'') is not true
   or exists(select from payment.siren_self_orders where checkout=p_checkout)
   or exists(select from payment.siren_wallet_orders where approval_id=p_checkout or charge=p_charge)
   or exists(select from payment.siren_wallet_events where provider=p_provider and merchant=p_merchant and event=p_event)
   or exists(select from payment.siren_usage_events where provider=p_provider and merchant=p_merchant and (charge=p_charge or event=p_event))
   or exists(select from payment.software_access_events where provider=p_provider and merchant=p_merchant and (charge=p_charge or event=p_event))
 then raise exception 'invalid product payment'; end if;
 fp:=sha256(convert_to(jsonb_build_array(r.reference,p_checkout,p_customer,p_charge,p_amount_minor,p_currency,p_kind)::text,'UTF8'));
 insert into payment.product_events(provider,merchant,event,reference,kind,amount_minor,fingerprint)
 values(p_provider,p_merchant,p_event,r.reference,p_kind,p_amount_minor,fp) on conflict do nothing;
 if not found then
  if not exists(select from payment.product_events where provider=p_provider and merchant=p_merchant
   and event=p_event and fingerprint=fp) then raise exception 'product event conflict'; end if;
  return '{"result":"replay"}';
 end if;
 if p_kind='paid' then
  if p_amount_minor<>r.amount_minor or nullif(btrim(p_customer),'') is null
   or p_event like 'refund:%' then raise exception 'invalid product receipt'; end if;
  if r.charge is not null then
   if r.charge=p_charge and r.customer=p_customer then return '{"result":"replay"}'; end if;
   raise exception 'product already paid';
  end if;
  update payment.product_orders set closed_at=clock_timestamp(),customer=p_customer,charge=p_charge where reference=r.reference;
  delta:=p_amount_minor;
 else
  if r.charge is distinct from p_charge or p_event !~ '^refund:.+'
    or (nullif(p_customer,'') is not null and p_customer<>r.customer)
    or r.refunded_minor+p_amount_minor>r.amount_minor then raise exception 'invalid product refund'; end if;
  update payment.product_orders set refunded_minor=refunded_minor+p_amount_minor where reference=r.reference;
  delta:=-p_amount_minor;
 end if;
 perform pg_advisory_xact_lock(hashtextextended(r.tenant||':'||r.plan,143));
 insert into payment.product_wallets as w(tenant,plan,units)
 select r.tenant,r.plan,delta*units_per_cent from payment.product_plans where plan=r.plan
 on conflict(tenant,plan) do update set units=w.units+excluded.units;
 return '{"result":"accepted"}';
end $$;

-- A wallet is tenant-wide, independent per product. Never use Credits on
-- exhaustion. Ledger stores seconds, so sixty 1-minute samples cost one cent.
create function payment.product_debit(p_tenant text,p_service_ref text,p_event_id text,p_quantity bigint,p_at timestamptz)
returns boolean language plpgsql security definer set search_path=pg_catalog as $$
declare p payment.product_plans; w payment.product_wallets; debit bigint;
begin
 select * into strict p from payment.product_plans where service_ref=p_service_ref;
 perform pg_advisory_xact_lock(hashtextextended(p_tenant||':'||p.plan,143));
 select * into w from payment.product_wallets where tenant=p_tenant and plan=p.plan for update;
 if not found or p_at<w.enrolled_at then return false; end if;
 if p_at>clock_timestamp()+interval '5 minutes' or (p.meter='successful_calls' and p_quantity<>1)
 then raise exception 'invalid product usage'; end if;
 -- A historical Ledger sample represents time already delivered. Record
 -- excess seconds without debt or fallback billing. Reject a new 8i call
 -- transactionally instead. Never stop a shared outbox on balance exhaustion.
 debit:=case when p.meter='instance_runtime' then least(greatest(w.units,0),p_quantity) else p_quantity end;
 insert into payment.product_debits(event_id,tenant,plan,quantity,observed_at,unbilled_units)
 values(p_event_id,p_tenant,p.plan,p_quantity,p_at,p_quantity-debit) on conflict do nothing;
 if not found then
  if not exists(select from payment.product_debits where event_id=p_event_id and tenant=p_tenant
   and plan=p.plan and quantity=p_quantity and observed_at=p_at) then raise exception 'product usage conflict'; end if;
  return true;
 end if;
 if w.units<debit and debit>0 then raise exception 'prepaid balance exhausted'; end if;
 update payment.product_wallets set units=units-debit where tenant=p_tenant and plan=p.plan;
 return true;
end $$;

-- Use AFTER INSERT so duplicate delivery with ON CONFLICT DO NOTHING cannot
-- debit the wallet. Settlement scans only committed rows with settled_at null.
create function payment.product_meter() returns trigger language plpgsql security definer set search_path=pg_catalog as $$
declare t text;
begin
 select owner_ref into t from billing.accounts where id=new.account_id and owner_kind='organization' and unit='CREDITS';
 if found and payment.product_debit(t,new.service_ref,'usage:'||new.event_id,new.quantity::bigint,new.period_end) then
  if new.quantity<>trunc(new.quantity) or new.source_kind<>'platform_gateway'
    or new.meter_code<>'instance_runtime' or new.settled_at is not null then raise exception 'invalid product meter'; end if;
  update billing.usage_events set settled_at=clock_timestamp(),settlement_attempted_at=clock_timestamp() where event_id=new.event_id;
 end if;
 return null;
end $$;
create trigger product_meter after insert on billing.usage_events for each row
 when (new.service_ref='platform/application.ledger.v1') execute function payment.product_meter();

revoke all on function payment.product_ledger_ready(text),payment.product_eighti_ready(text,text),payment.product_ready(text,text),
 payment.product_debit(text,text,text,bigint,timestamptz),payment.product_meter(),
 payment_api.product_access(text,text),payment_api.product_wallet(text,text,text),
 payment_api.product_checkout(text,text,text,text,boolean),payment_api.product_bind(text,text,uuid,text),
 payment_api.product_lookup(text,text,text,text),payment_api.product_expire(text,text,text,text,text),
 payment_api.product_prepaid(text,text,uuid,text,text,text,text,integer,text,text)
 from public,anon,authenticated,payment_app_ro,payment_app_rw,payment_pgrst,software_event_writer,software_contract_approver;
grant execute on function payment_api.product_wallet(text,text,text),
 payment_api.product_checkout(text,text,text,text,boolean),payment_api.product_bind(text,text,uuid,text) to payment_app_rw;
grant execute on function payment_api.product_access(text,text) to payment_app_ro,payment_app_rw;
grant execute on function payment_api.product_lookup(text,text,text,text),
 payment_api.product_expire(text,text,text,text,text),
 payment_api.product_prepaid(text,text,uuid,text,text,text,text,integer,text,text) to software_event_writer;
notify pgrst,'reload schema';
commit;
