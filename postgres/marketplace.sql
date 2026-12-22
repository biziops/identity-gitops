-- Optional disposable-test installation only. Never installed by production compose.
begin;
do $$begin if current_setting('marketplace.disposable_test',true) is distinct from 'on' then raise exception 'disposable fixture opt-in required';end if;end$$;
create schema marketplace_test;
create table marketplace_test.accounts(account_id uuid primary key references billing.accounts,tenant_ref text not null);
create table marketplace_test.rates(id uuid primary key default gen_random_uuid(),numerator bigint not null check(numerator>0),denominator bigint not null check(denominator>0));
create function marketplace_test.immutable() returns trigger language plpgsql as $$begin raise exception 'test rate immutable';end$$;
create trigger immutable before update or delete on marketplace_test.rates for each row execute function marketplace_test.immutable();
create table marketplace_test.subscriptions(id uuid primary key default gen_random_uuid(),tenant_ref text not null,payer_account uuid not null references billing.accounts,provider_account uuid not null references billing.accounts,request_key text not null,service_ref text not null references billing.services,price_version_id uuid not null references billing.price_versions,rate_id uuid not null references marketplace_test.rates,amount_minor bigint not null,credits_amount bigint not null,transfer_id uuid not null,status text not null default 'active' check(status in ('active','cancelled')),unique(tenant_ref,request_key));
create table marketplace_test.entitlements(subscription_id uuid primary key references marketplace_test.subscriptions,active boolean not null);
create function payment_api.marketplace_test_buy(p_actor uuid,p_tenants text[],p_tenant text,p_request text,p_service text,p_wallet uuid,p_provider uuid,p_rate uuid) returns jsonb language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare s marketplace_test.subscriptions; price billing.price_versions; rate marketplace_test.rates; credits bigint; transfer uuid;
begin
 if p_actor is null or p_tenant is null or not coalesce(p_tenant=any(p_tenants),false) then raise insufficient_privilege;end if;
 if nullif(trim(p_request),'') is null then raise exception 'request key required';end if;
 if not exists(select 1 from marketplace_test.accounts t join billing.accounts a on a.id=t.account_id where a.id=p_wallet and t.tenant_ref=p_tenant and a.owner_kind='organization' and a.owner_ref=p_tenant and a.unit='CREDITS') then raise insufficient_privilege;end if;
 perform pg_advisory_xact_lock(hashtextextended('marketplace-test:'||p_tenant||':'||p_request,0));
 select * into s from marketplace_test.subscriptions where tenant_ref=p_tenant and request_key=p_request;
 if found then
 if row(s.service_ref,s.rate_id,s.payer_account,s.provider_account) is distinct from row(p_service,p_rate,p_wallet,p_provider) then raise exception 'request conflict';end if;
 return to_jsonb(s);end if;
 if not exists(select 1 from marketplace_test.accounts t join billing.accounts a on a.id=t.account_id join billing.services v on v.owner_tenant_ref=t.tenant_ref where a.id=p_provider and v.service_ref=p_service and v.lifecycle='published' and v.provider_healthy and a.unit='CREDITS' and a.owner_kind='organization' and a.owner_ref=t.tenant_ref) then raise exception 'test provider unavailable';end if;
 select * into strict price from billing.price_versions where service_ref=p_service and effective_at<=now() and currency='CNY' order by effective_at desc limit 1;
 if price.fixed_amount_minor is null then raise exception 'fixed price required';end if;
 select * into strict rate from marketplace_test.rates where id=p_rate;
 credits:=ceil(price.fixed_amount_minor::numeric*rate.numerator/rate.denominator)::bigint;
 s.id:=gen_random_uuid();
 transfer:=billing.gnc_post('settle','marketplace-test:'||s.id,p_wallet,p_provider,credits);
 insert into marketplace_test.subscriptions(id,tenant_ref,payer_account,provider_account,request_key,service_ref,price_version_id,rate_id,amount_minor,credits_amount,transfer_id) values(s.id,p_tenant,p_wallet,p_provider,p_request,p_service,price.id,rate.id,price.fixed_amount_minor,credits,transfer) returning * into s;
 insert into marketplace_test.entitlements values(s.id,true);
 return to_jsonb(s);
end$$;
revoke all on schema marketplace_test from public;
revoke all on all tables in schema marketplace_test from public;
revoke all on all functions in schema marketplace_test from public;
revoke all on function payment_api.marketplace_test_buy(uuid,text[],text,text,text,uuid,uuid,uuid) from public;
commit;
