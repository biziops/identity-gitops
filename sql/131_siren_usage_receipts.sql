begin;
alter table payment.siren_usage_statements
 add column paid_charge text,
 add column refunded_at timestamptz,
 add check(paid_charge is null or provider_id is not null),
 add check(refunded_at is null or paid_charge is not null);
create unique index siren_usage_charge_once on payment.siren_usage_statements
 ((payload->>'provider'),(payload->>'merchant'),paid_charge) where paid_charge is not null;

-- Different provider notifications can describe the same economic event.
-- Bind every verified event ID while applying each transition only once.
create table payment.siren_usage_events (
 provider text not null,
 merchant text not null,
 event text not null check(btrim(event)<>''),
 obligation uuid not null references payment.siren_usage_statements,
 charge text not null check(btrim(charge)<>''),
 kind text not null check(kind in ('paid','refunded')),
 received_at timestamptz not null default clock_timestamp(),
 primary key(provider,merchant,event)
);
revoke all on payment.siren_usage_events from public,payment_pgrst,payment_app_rw,payment_app_ro,
 software_event_writer,software_usage_importer,software_contract_approver;

-- The verifier needs the original order even after an asynchronous Stripe
-- payment. Only an eligible unexpired PayPal order may initiate capture.
create function payment_api.siren_usage_order(p_provider text,p_merchant text,p_provider_id text)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
 select coalesce((select s.payload||case when s.paid_charge is null then '{}'::jsonb
     else jsonb_build_object('order_paid',true,'paid_charge',s.paid_charge) end
   from payment.siren_usage_statements s
   where s.provider_id=p_provider_id and s.payload->>'provider'=p_provider
     and s.payload->>'merchant'=p_merchant
     and (s.paid_charge is not null or p_provider='stripe'
       or (s.checkout_expires>extract(epoch from statement_timestamp()) and exists(
         select from payment.eligible_siren_usage c where c.obligation=s.obligation)))),'{}'::jsonb)
$$;

-- Receipts describe money already collected. Record verified late events
-- even if a reservation expired or the underlying agreement was revoked.
create function payment_api.siren_usage_event(
 p_provider text,p_merchant text,p_provider_id text,p_charge text,p_customer text,
 p_event text,p_kind text,p_amount_minor bigint,p_currency text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare s payment.siren_usage_statements; e payment.siren_usage_events;
begin
 if p_kind is null or p_kind not in ('paid','refunded')
    or nullif(btrim(p_event),'') is null or nullif(btrim(p_charge),'') is null then
   raise exception 'invalid usage event';
 end if;
 select * into strict s from payment.siren_usage_statements
 where payload->>'provider'=p_provider and payload->>'merchant'=p_merchant
   and ((p_kind='paid' and provider_id=p_provider_id)
     or (p_kind='refunded' and paid_charge=p_charge))
 for update;
 if p_currency is distinct from s.payload->>'currency'
    or p_amount_minor is distinct from (s.payload->>'amount_minor')::bigint
    or (p_kind='paid' and nullif(p_customer,'') is null)
    or (nullif(p_customer,'') is not null and p_customer<>s.payload->>'provider_customer')
    or (nullif(p_provider_id,'') is not null and p_provider_id<>s.provider_id)
    or (s.paid_charge is not null and s.paid_charge<>p_charge) then
   raise exception 'usage receipt mismatch';
 end if;
 insert into payment.siren_usage_events(provider,merchant,event,obligation,charge,kind)
 values(p_provider,p_merchant,p_event,s.obligation,p_charge,p_kind)
 on conflict(provider,merchant,event) do nothing;
 if not found then
   select * into strict e from payment.siren_usage_events
   where provider=p_provider and merchant=p_merchant and event=p_event;
   if (e.obligation,e.charge,e.kind) is distinct from (s.obligation,p_charge,p_kind) then
     raise exception 'conflicting usage event';
   end if;
   return '{"result":"replay"}'::jsonb;
 end if;
 if p_kind='paid' and s.paid_charge is null then
   update payment.siren_usage_statements set paid_charge=p_charge where obligation=s.obligation;
 elsif p_kind='refunded' and s.refunded_at is null then
   update payment.siren_usage_statements set refunded_at=clock_timestamp() where obligation=s.obligation;
 else
   return '{"result":"replay"}'::jsonb;
 end if;
 return '{"result":"accepted"}'::jsonb;
end $$;
revoke all on function payment_api.siren_usage_order(text,text,text),
 payment_api.siren_usage_event(text,text,text,text,text,text,text,bigint,text)
 from public,payment_app_rw,payment_app_ro,payment_pgrst,software_contract_approver,software_usage_importer;
grant execute on function payment_api.siren_usage_order(text,text,text),
 payment_api.siren_usage_event(text,text,text,text,text,text,text,bigint,text)
 to software_event_writer;

create or replace function payment_api.siren_usage_checkout(p_obligation uuid,p_tenant text,p_payer text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare s payment.siren_usage_statements;
begin
 -- Recheck the consent at reservation, then freeze the provider deadline.
 perform 1 from payment.eligible_siren_usage where obligation=p_obligation
   and tenant=p_tenant and payer=p_payer for share;
 if not found then return '{}'::jsonb; end if;
 update payment.siren_usage_statements set checkout_expires=coalesce(checkout_expires,
     floor(extract(epoch from clock_timestamp()+interval '4 hours'))::bigint)
 where obligation=p_obligation and paid_charge is null and (checkout_expires is null or checkout_expires>extract(epoch from clock_timestamp()))
 returning * into s;
 if not found then return '{}'::jsonb; end if;
 return s.payload||jsonb_strip_nulls(jsonb_build_object('checkout_expires',s.checkout_expires,
   'provider_id',s.provider_id,'approval_url',s.approval_url));
end $$;
notify pgrst,'reload schema';
commit;
