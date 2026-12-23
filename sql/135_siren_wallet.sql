begin;
-- Both ledgers must be on the verified shared installation. Never move a
-- signed sandbox approval into the production agreement table.
create table payment.siren_settings (
 singleton boolean primary key default true check(singleton),
 auto_topup_amount_cents integer not null default 500 check(auto_topup_amount_cents between 1 and 2000)
);
insert into payment.siren_settings default values;
create table payment.siren_accounts (
 agreement uuid primary key default gen_random_uuid(),
 signed_contract text unique not null check(btrim(signed_contract)<>''),
 consent_sha256 text not null check(consent_sha256 ~ '^[a-f0-9]{64}$'),
 tenant text not null check(btrim(tenant)<>''),
 payer text not null check(payer ~ '^re8ch:user:[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'),
 provider text not null, merchant text not null,
 provider_customer text not null check(btrim(provider_customer)<>''),
 foreign key(provider,merchant) references bifurcate_metering.siren_merchants,
 revision text not null check(revision in ('siren-monthly-v1','siren-usage-v1')),
 approved_at timestamptz not null default clock_timestamp(),
 revoked_at timestamptz,
 balance_minor bigint not null default 0,
 deferred_minor integer not null default 0 check(deferred_minor>=0),
 settlement text not null default 'prepaid' check(settlement in ('prepaid','postpaid'))
);
create unique index siren_active_agreement on payment.siren_accounts(tenant) where revoked_at is null;
create table payment.siren_windows (
 obligation uuid primary key default gen_random_uuid(),
 agreement uuid not null references payment.siren_accounts,
 starts timestamptz not null, ends timestamptz not null,
 check(isfinite(starts) and isfinite(ends) and ends>starts and ends-starts<=interval '32 days'),
 unique(agreement,starts),
 prepaid_minor integer not null default 0 check(prepaid_minor between 0 and 2000),
 postpaid_minor integer not null default 0 check(postpaid_minor between 0 and 2000),
 check(prepaid_minor+postpaid_minor<=2000),
 finalized_at timestamptz
);
create table payment.siren_wallet_orders (
 order_id uuid primary key default gen_random_uuid(),
 agreement uuid not null references payment.siren_accounts,
 obligation uuid not null references payment.siren_windows,
 request_id uuid not null,
 unique(agreement,request_id),
 mode text not null check(mode in ('prepaid','auto_topup','postpaid')),
 amount_minor integer not null check(amount_minor>=0),
 state text not null default 'pending' check(state in ('pending','paid','refunded','authorized','revoked','failed')),
 approval_id text,
 charge text,
 method_id text,
 authorized_limit integer,
 refunded_minor integer not null default 0 check(refunded_minor between 0 and amount_minor),
 created_at timestamptz not null default clock_timestamp(),
 dispatched_at timestamptz,
 last_claimed_at timestamptz,
 unique(approval_id), unique(charge)
);
create unique index siren_one_auto_topup on payment.siren_wallet_orders(agreement)
 where mode='auto_topup' and state='pending' and amount_minor>0;
create unique index siren_one_authorization on payment.siren_wallet_orders(agreement,mode)
 where state='authorized';
create table payment.siren_wallet_events (
 provider text not null, merchant text not null, event text not null check(btrim(event)<>''),
 fingerprint text not null,
 primary key(provider,merchant,event)
);
-- Positive entries represent settled money. Debit and metering writes share
-- one transaction, so a rejected or rolled back measurement cannot spend cash.
create table payment.siren_cash_entries (
 entry_id uuid primary key default gen_random_uuid(),
 agreement uuid not null references payment.siren_accounts,
 order_id uuid references payment.siren_wallet_orders,
 measurement uuid unique references bifurcate_metering.measurements,
 event text, amount_minor integer not null check(amount_minor<>0),
 created_at timestamptz not null default clock_timestamp(),
 check((order_id is not null)<>(measurement is not null)), unique(order_id,event)
);
revoke all on payment.siren_settings,payment.siren_accounts,payment.siren_windows,
 payment.siren_wallet_orders,payment.siren_wallet_events,payment.siren_cash_entries
 from public,anon,authenticated,payment_app_ro,payment_app_rw,payment_pgrst,
 software_contract_approver,software_event_writer,software_usage_importer;

create function payment.siren_order(p_order uuid) returns jsonb language sql stable set search_path=pg_catalog as $$
 select jsonb_build_object('order_id',o.order_id,'contract',o.obligation,'provider',a.provider,
 'merchant',a.merchant,'provider_customer',a.provider_customer,'currency','USD','amount_minor',o.amount_minor,
 'authorized_limit',o.authorized_limit,'mode',o.mode,'status',o.state,'approval_id',coalesce(o.approval_id,''),'charge',coalesce(o.charge,''))
 from payment.siren_wallet_orders o join payment.siren_accounts a using(agreement) where o.order_id=p_order
$$;

create function payment_api.siren_wallet_request(p_tenant text,p_payer text,p_action text,p_request jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 a payment.siren_accounts; w payment.siren_windows; o payment.siren_wallet_orders;
 claims jsonb:=nullif(current_setting('request.jwt.claims',true),'')::jsonb;
 k uuid:=nullif(p_request->>'idempotency_key','')::uuid;
 mode_name text:=p_request->>'mode';
 amount integer:=case when p_action='topup' then (p_request->>'amount_minor')::integer else 0 end;
begin
 if claims->>'tenant_id' is distinct from p_tenant or (claims->>'identity_subject') is distinct from p_payer or
    ('re8ch:user:'||(claims->>'sub')) is distinct from p_payer then
   raise insufficient_privilege using message='invalid wallet customer'; end if;
 select acc.* into strict a from payment.siren_accounts acc
 join payment.siren_windows win using(agreement)
 join bifurcate_metering.siren_merchants sm using(provider,merchant)
 where win.obligation=(p_request->>'contract')::uuid and acc.tenant=p_tenant and acc.payer=p_payer
   and acc.provider=p_request->>'provider' and sm.enabled and acc.revoked_at is null for update of acc;
 select * into strict w from payment.siren_windows where obligation=(p_request->>'contract')::uuid;
 if p_action='status' then
   select * into strict w from payment.siren_windows where agreement=a.agreement order by starts desc limit 1;
 end if;
 if p_action='revoke' and mode_name in ('auto_topup','postpaid') then
   update payment.siren_wallet_orders set state='revoked'
   where agreement=a.agreement and mode=mode_name and amount_minor=0 and state in ('pending','authorized');
   update payment.siren_wallet_orders set state='failed'
   where agreement=a.agreement and mode=mode_name and amount_minor>0 and state='pending' and dispatched_at is null;
 elsif p_action<>'status' then
   if k is null or (p_action in ('authorize','confirm') and mode_name in ('auto_topup','postpaid')
       or p_action='topup' and mode_name='prepaid' and amount between
       case when a.provider='stripe' then 50 else 1 end and 2000) is not true then
     raise exception 'invalid wallet request';
   end if;
   select * into o from payment.siren_wallet_orders where agreement=a.agreement and request_id=k;
   if found then
     if (o.mode,o.amount_minor,o.obligation) is distinct from (mode_name,amount,w.obligation)
       then raise exception 'wallet request conflict'; end if;
     if o.state='pending' and o.created_at<=clock_timestamp()-interval '5 hours' then raise exception 'wallet request expired'; end if;
     return payment.siren_order(o.order_id);
   end if;
   if p_action='confirm' or not (w.starts<=statement_timestamp() and statement_timestamp()<w.ends)
     or a.revision='siren-monthly-v1' and mode_name<>'postpaid' then raise exception 'invalid wallet scope'; end if;
   insert into payment.siren_wallet_orders(agreement,obligation,request_id,mode,amount_minor,authorized_limit)
   values(a.agreement,w.obligation,k,mode_name,amount,case when mode_name='auto_topup'
     then (select auto_topup_amount_cents from payment.siren_settings) else 2000 end)
   returning * into o;
   return payment.siren_order(o.order_id);
 end if;
 return jsonb_build_object('status','active','contract',w.obligation,'balance_minor',a.balance_minor,
  'auto_topup_enabled',exists(select from payment.siren_wallet_orders where agreement=a.agreement and mode='auto_topup' and state='authorized'),
  'postpaid_enabled',exists(select from payment.siren_wallet_orders where agreement=a.agreement and mode='postpaid' and state='authorized'));
end $$;

create function payment_api.siren_wallet_lookup(p_provider text,p_merchant text,p_approval_id text,p_charge text,p_order_id uuid default null)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((select payment.siren_order(o.order_id) from payment.siren_wallet_orders o
 join payment.siren_accounts a using(agreement)
 where a.provider=p_provider and a.merchant=p_merchant
   and ((p_order_id is null and (o.approval_id=nullif(p_approval_id,'') or o.charge=nullif(p_charge,'')))
     or (p_order_id=o.order_id and nullif(p_charge,'') is null and nullif(p_approval_id,'') is null))
   and (nullif(p_approval_id,'') is null or o.approval_id=p_approval_id)
   and (nullif(p_charge,'') is null or o.charge=p_charge or o.charge is null)), '{}'::jsonb)
$$;

create function payment_api.siren_wallet_event(p_provider text,p_merchant text,p_event text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 kind text:=p_payload->>'kind';
 incoming_charge text:=nullif(p_payload->>'charge','');
 approval text:=nullif(p_payload->>'approval_id','');
 method text:=nullif(p_payload->>'payment_method','');
 request_order uuid:=nullif(p_payload->>'order_id','')::uuid;
 amount integer:=(p_payload->>'amount_minor')::integer;
 fingerprint_hex text:=encode(sha256(convert_to(p_payload::text,'UTF8')),'hex');
 o payment.siren_wallet_orders; a payment.siren_accounts;
 delta integer:=0;
begin
 insert into payment.siren_wallet_events values(p_provider,p_merchant,p_event,fingerprint_hex)
 on conflict do nothing;
 if not found then
  if not exists(select from payment.siren_wallet_events where provider=p_provider and merchant=p_merchant
    and event=p_event and fingerprint=fingerprint_hex) then raise exception 'wallet event conflict'; end if;
  return '{"result":"replay"}';
 end if;
 if kind='revoked' and method is not null then
  -- Provider token removal can affect multiple user-approved purposes.
  perform 1 from payment.siren_accounts a1 where a1.provider=p_provider and a1.merchant=p_merchant
   and exists(select from payment.siren_wallet_orders o1 where o1.agreement=a1.agreement and o1.method_id=method)
   order by a1.agreement for update;
  update payment.siren_wallet_orders x set state=case when x.state='authorized' then 'revoked' else 'failed' end
   from payment.siren_accounts y where x.agreement=y.agreement and y.provider=p_provider and y.merchant=p_merchant
    and x.method_id=method and (x.state='authorized' or (x.state='pending' and x.dispatched_at is null));
  return '{"result":"accepted"}';
 end if;
 select acc.* into strict a from payment.siren_accounts acc join payment.siren_wallet_orders ord using(agreement)
 where acc.provider=p_provider and acc.merchant=p_merchant and
  (ord.order_id=request_order or (request_order is null and kind='refunded' and ord.charge=incoming_charge))
 for update of acc;
 select * into strict o from payment.siren_wallet_orders where agreement=a.agreement
  and (order_id=request_order or (request_order is null and charge=incoming_charge)) for update;
 if (nullif(p_payload->>'provider_customer','') is not null and p_payload->>'provider_customer'<>a.provider_customer)
   or (approval is not null and o.approval_id is not null and approval<>o.approval_id)
 then raise exception 'wallet scope mismatch'; end if;
 if kind='approval' and approval is not null and o.state='pending' and o.dispatched_at is null then
   update payment.siren_wallet_orders set approval_id=approval where order_id=o.order_id;
 elsif kind='authorized' and o.amount_minor=0 and o.state='pending' and method is not null
   and a.revoked_at is null and o.approval_id is not null and o.approval_id=approval
   and p_payload->>'provider_customer'=a.provider_customer then
   update payment.siren_wallet_orders set state='revoked'
    where agreement=a.agreement and mode=o.mode and state='authorized';
   update payment.siren_wallet_orders set state='authorized',method_id=method where order_id=o.order_id;
   update payment.siren_accounts set settlement=case when o.mode='postpaid' then 'postpaid' else 'prepaid' end
    where agreement=a.agreement;
 elsif kind='failed' and o.state='pending' then
   update payment.siren_wallet_orders set state='failed' where order_id=o.order_id;
 elsif kind in ('paid','refunded') and p_payload->>'currency'='USD' and amount>0 and incoming_charge is not null then
   if kind='paid' then
     if o.amount_minor<>amount or (p_payload->>'provider_customer') is distinct from a.provider_customer
       or (o.mode='prepaid' and (approval is null or o.approval_id is distinct from approval))
       or (o.mode<>'prepaid' and o.dispatched_at is null)
     then raise exception 'wallet payment mismatch'; end if;
     if o.state in ('paid','refunded') and o.charge=incoming_charge then return '{"result":"replay"}'; end if;
     if o.state<>'pending' then raise exception 'wallet payment unavailable'; end if;
     update payment.siren_wallet_orders set state='paid',charge=incoming_charge where order_id=o.order_id;
     delta:=amount;
   else
     if o.state<>'paid' or o.charge is distinct from incoming_charge or o.refunded_minor+amount>o.amount_minor
       then raise exception 'wallet refund mismatch'; end if;
     update payment.siren_wallet_orders set refunded_minor=refunded_minor+amount,
       state=case when refunded_minor+amount=amount_minor then 'refunded' else 'paid' end where order_id=o.order_id;
     delta:=-amount;
   end if;
   if o.mode<>'postpaid' then
     insert into payment.siren_cash_entries(agreement,order_id,event,amount_minor) values(a.agreement,o.order_id,p_event,delta);
     update payment.siren_accounts set balance_minor=balance_minor+delta where agreement=a.agreement;
   end if;
 else raise exception 'unsupported wallet transition'; end if;
 return '{"result":"accepted"}';
end $$;

-- The caller must reuse the issued order_id as the provider idempotency key.
-- An ambiguous payment beyond the retry window waits for reconciliation.
create function payment_api.siren_wallet_due(p_provider text,p_merchant text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 o payment.siren_wallet_orders;
begin
 perform payment.prepare_siren_orders(p_provider,p_merchant);
 select x.* into o from payment.siren_wallet_orders x join payment.siren_accounts a using(agreement)
 join bifurcate_metering.siren_merchants sm using(provider,merchant)
 join payment.siren_windows w on w.obligation=x.obligation
 where a.provider=p_provider and a.merchant=p_merchant and sm.enabled and a.revoked_at is null
  and x.amount_minor>0 and x.state='pending' and x.mode in ('auto_topup','postpaid')
  and (x.last_claimed_at is null or x.last_claimed_at<=clock_timestamp()-interval '2 minutes')
  and (x.dispatched_at is null or x.dispatched_at>clock_timestamp()-interval '5 hours')
  and exists(select from payment.siren_wallet_orders auth where auth.agreement=a.agreement
    and auth.mode=x.mode and auth.state='authorized' and auth.method_id=x.method_id)
  and (x.mode='postpaid' or (a.settlement='prepaid' and a.balance_minor=0 and w.ends>statement_timestamp()
    and x.amount_minor<=2000-w.prepaid_minor-w.postpaid_minor))
 order by x.dispatched_at nulls first,x.created_at limit 1 for update of a,x skip locked;
 if not found then return '{}'; end if;
 update payment.siren_wallet_orders set last_claimed_at=clock_timestamp(),dispatched_at=coalesce(dispatched_at,clock_timestamp()) where order_id=o.order_id;
 return payment.siren_order(o.order_id)||jsonb_build_object('payment_method',o.method_id);
end $$;

revoke all on function payment.siren_order(uuid),payment_api.siren_wallet_request(text,text,text,jsonb),
 payment_api.siren_wallet_event(text,text,text,jsonb),payment_api.siren_wallet_due(text,text),
 payment_api.siren_wallet_lookup(text,text,text,text,uuid)
 from public,anon,authenticated,payment_app_ro,payment_app_rw,payment_pgrst,software_event_writer;
grant execute on function payment_api.siren_wallet_request(text,text,text,jsonb) to payment_pgrst;
grant execute on function payment_api.siren_wallet_event(text,text,text,jsonb),payment_api.siren_wallet_due(text,text),
 payment_api.siren_wallet_lookup(text,text,text,text,uuid) to software_event_writer;
notify pgrst,'reload schema';
commit;
