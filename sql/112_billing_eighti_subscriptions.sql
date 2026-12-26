-- Customer acceptance through api.catalog_reserve and api.catalog_confirm.
-- Keep positive-price escrow and transfer invariants intact.
begin transaction isolation level serializable;
set local lock_timeout='3s';
set local role re8ch_billing_owner;

do $$begin
 if not exists(select from pg_proc where oid='native_ledger.market_dispatch()'::regprocedure
    and proowner=current_user::regrole and md5(prosrc)='dfc3051d2c813f21a13885750e034026')
 then raise exception 'unexpected market dispatch revision'; end if;
end$$;

create table billing.eighti_subscription_intents (
 id uuid primary key default gen_random_uuid(),
 account_id uuid not null references billing.accounts(id),
 actor uuid not null,
 service_ref text not null references billing.services(service_ref)
   check (service_ref in ('8iops/agent-runtime.v1','8iops/tool-catalog.v1')),
 price_version_id uuid not null references billing.price_versions(id),
 scope_hash text not null check (scope_hash ~ '^[0-9a-f]{64}$'),
 expires_at timestamptz not null,
 idempotency_key text not null check (length(idempotency_key) between 8 and 100 and btrim(idempotency_key)=idempotency_key),
 subscription_id uuid unique references billing.subscriptions(id),
 unique(account_id,idempotency_key)
);
revoke all on billing.eighti_subscription_intents from public,anon,authenticated,service_role,biziops_ledger_writer;

create unique index eighti_re8ch_active_subscription on billing.subscriptions(service_ref)
 where consumer_tenant_ref='re8ch' and status='active'
 and service_ref in ('8iops/agent-runtime.v1','8iops/tool-catalog.v1');

create function billing.eighti_subscription(p_actor uuid,p_tenant text,op text,a jsonb)
returns jsonb language plpgsql set search_path=pg_catalog,pg_temp as $$
declare
 i billing.eighti_subscription_intents;
 v_price uuid;
 v_sub uuid;
begin
 if p_actor is null or p_tenant is distinct from 're8ch' then raise insufficient_privilege; end if;
 if op='reserve' then
  i.account_id:=(a->>0)::uuid;
  i.service_ref:=a->>1;
  i.scope_hash:=a->>2;
  i.expires_at:=(a->>3)::timestamptz;
  i.idempotency_key:=a->>4;
  perform pg_advisory_xact_lock(hashtextextended('billing-quote:'||i.account_id::text||':'||i.idempotency_key,0));
  if exists(select from billing.service_quotes where account_id=i.account_id and idempotency_key=i.idempotency_key)
    then raise unique_violation; end if;
 elsif op='confirm' then
  select * into strict i from billing.eighti_subscription_intents where id=(a->>0)::uuid for update;
  if i.actor<>p_actor then raise insufficient_privilege; end if;
 else raise invalid_parameter_value;
 end if;
 if not exists(select from billing.accounts where id=i.account_id and owner_kind='organization'
       and owner_ref=p_tenant and unit='CREDITS') then raise insufficient_privilege; end if;
 if i.expires_at is null or i.expires_at<=now() or i.expires_at>now()+interval '1 hour'
   then raise invalid_parameter_value; end if;
 select p.id into strict v_price from billing.services s
 join lateral (select * from billing.price_versions where service_ref=s.service_ref and effective_at<=now()
               order by effective_at desc limit 1) p on true
 join lateral (select * from billing.purchase_rates where currency='CNY' and effective_at<=now()
               order by effective_at desc limit 1) r on true
 join billing.price_components c on c.price_version_id=p.id
 where s.service_ref=i.service_ref and s.owner_tenant_ref='8iops' and s.pricing_mode='metered'
   and s.lifecycle='published' and s.provider_healthy
   and s.endpoint_ref='https://eighti.service.re8ch.com'||case i.service_ref
       when '8iops/agent-runtime.v1' then '/v1/agents' when '8iops/tool-catalog.v1' then '/v1/catalog' end
   and p.currency='CNY' and p.fixed_amount_minor is null
   and p.source_ref='catalog/'||s.service_ref||'/successful-call-v1'
   and r.credits_numerator=r.minor_denominator and r.credits_numerator>0
   and c.meter_code='successful_calls' and c.bundle_quantity=1 and c.amount_minor=1 and c.display_unit='call'
   and (select count(*) from billing.price_components where price_version_id=p.id)=1
   and not exists(select from billing.service_dependencies where service_ref=i.service_ref and relationship in ('requires','bundles'))
 for share of s;
 if op='reserve' then
  insert into billing.eighti_subscription_intents as t
    (account_id,actor,service_ref,price_version_id,scope_hash,expires_at,idempotency_key)
   values(i.account_id,p_actor,i.service_ref,v_price,i.scope_hash,i.expires_at,i.idempotency_key)
   on conflict (account_id,idempotency_key) do update set idempotency_key=excluded.idempotency_key
     where (t.actor,t.service_ref,t.price_version_id,t.scope_hash,t.expires_at)=
      (excluded.actor,excluded.service_ref,excluded.price_version_id,excluded.scope_hash,excluded.expires_at)
   returning * into i;
  if not found then raise unique_violation; end if;
 elsif i.price_version_id<>v_price then raise exception 'metered tariff changed';
 elsif i.subscription_id is null then
  insert into billing.subscriptions(consumer_tenant_ref,account_id,service_ref,status)
   values(p_tenant,i.account_id,i.service_ref,'active') returning id into v_sub;
  insert into billing.entitlements(subscription_id,service_ref,status,starts_at) values(v_sub,i.service_ref,'active',now());
  update billing.eighti_subscription_intents set subscription_id=v_sub where id=i.id returning * into i;
 end if;
 if i.subscription_id is not null and not exists(
   select from billing.subscriptions s join billing.entitlements e on e.subscription_id=s.id and e.service_ref=s.service_ref
   where s.id=i.subscription_id and s.account_id=i.account_id and s.consumer_tenant_ref=p_tenant
   and s.service_ref=i.service_ref and s.status='active' and e.status='active'
   and s.starts_at<=now() and e.starts_at<=now() and (s.ends_at is null or s.ends_at>now()) and (e.ends_at is null or e.ends_at>now()))
 then raise exception 'inactive metered subscription'; end if;
 return (to_jsonb(i)-'actor')||jsonb_build_object('status',case when i.subscription_id is null then 'reserved' else 'settled' end,
    'amount_minor',0,'credits_amount',0,'pricing_mode','metered','meter_code','successful_calls','credits_per_call',1);
end$$;
revoke all on function billing.eighti_subscription(uuid,text,text,jsonb) from public,anon,authenticated,service_role,biziops_ledger_writer;

create or replace function native_ledger.market_dispatch() returns trigger language plpgsql
security definer set search_path=pg_catalog,pg_temp as $$
declare scope text[]:=array_remove(array[new.tenant],null); a jsonb:=new.args;
begin
 if new.actor is null then raise insufficient_privilege; end if;
 if (case new.op
     when 'reserve' then a->>1 in ('8iops/agent-runtime.v1','8iops/tool-catalog.v1')
     when 'confirm' then exists(select from billing.eighti_subscription_intents where id=(a->>0)::uuid)
     else false end) then
  new.result:=billing.eighti_subscription(new.actor,new.tenant,new.op,a);
  return new;
 end if;
 case new.op
 when 'orders' then new.result:=commerce_api.order_list(new.actor);
 when 'order' then new.result:=commerce_api.order_get(new.actor,(a->>0)::uuid);
 when 'services' then new.result:=payment_api.billing_services_list(new.actor,scope);
 when 'subscriptions' then new.result:=payment_api.billing_catalog_subscriptions(new.actor,scope,new.tenant);
 when 'usage' then new.result:=payment_api.billing_catalog_usage(new.actor,scope,new.tenant);
 when 'earnings' then new.result:=payment_api.billing_catalog_earnings(new.actor,scope,new.tenant);
 when 'reserve' then
  if (a->>3) is null or (a->>3)::timestamptz>now()+interval '1 day' then
   raise invalid_parameter_value; end if;
  if exists(select from billing.eighti_subscription_intents where account_id=(a->>0)::uuid and idempotency_key=a->>4)
    then raise unique_violation; end if;
  new.result:=payment_api.billing_service_quote_reserve_idempotent(
   (a->>0)::uuid,new.actor,scope,a->>1,a->>2,(a->>3)::timestamptz,a->>4);
 when 'confirm' then
  new.result:=payment_api.billing_service_quote_finish((a->>0)::uuid,new.actor,scope,true);
 else raise insufficient_privilege;
 end case;
 return new;
end$$;
commit;
