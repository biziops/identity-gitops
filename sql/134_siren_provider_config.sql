begin;

-- Live routing identifiers only. Provider credentials remain in Secret bindings.
create table payment.siren_provider_config (
 service text primary key check (service='siren-observer/observability.v1'),
 stripe_account text not null check (stripe_account ~ '^acct_[a-zA-Z0-9]{8,64}$'),
 paypal_merchant text check (paypal_merchant ~ '^[2-9A-HJ-NP-Z]{13}$'),
 paypal_app_id text check (paypal_app_id ~ '^APP-[A-Za-z0-9-]{5,90}$'),
 paypal_product text not null check (paypal_product ~ '^PROD-[A-Z0-9]{8,64}$'),
 paypal_provider text not null default 'paypal' check (paypal_provider='paypal'),
 paypal_plan text not null check (paypal_plan ~ '^P-[A-Z0-9]{8,64}$'),
 paypal_webhook_id text check (paypal_webhook_id ~ '^[A-Z0-9]{8,64}$'),
 paypal_usage_webhook_id text check (paypal_usage_webhook_id ~ '^[A-Z0-9]{8,64}$'),
 check (paypal_webhook_id <> paypal_usage_webhook_id),
 foreign key (paypal_provider,paypal_plan) references payment.software_contract_offers(provider,provider_plan)
);
revoke all on payment.siren_provider_config from public,payment_app_ro,payment_app_rw,payment_pgrst,software_event_writer;
insert into payment.siren_provider_config(service,stripe_account,paypal_product,paypal_plan)
values ('siren-observer/observability.v1','acct_1RiefVIKuwqUGLEp','PROD-6XB645962B158553X','P-13532321JF201520ENMVQ4GQ');

create function payment_api.payment_siren_provider_config() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare
 claims jsonb := nullif(current_setting('request.jwt.claims',true),'')::jsonb;
 t bigint := floor(extract(epoch from statement_timestamp()));
 result jsonb;
begin
 if current_setting('role') is distinct from 'payment_app_ro'
    or (claims @> '{"role":"payment_app_ro","service":"payment","iss":"https://api.re8ch.com/payment","tenant_id":"siren-observer"}') is not true
    or claims ?| array['sub','user_id','product_user_id']
    or jsonb_typeof(claims->'iat') is distinct from 'number'
    or jsonb_typeof(claims->'exp') is distinct from 'number'
    or (claims->>'iat')::bigint > t or (claims->>'exp')::bigint <= t
    or (claims->>'exp')::bigint - (claims->>'iat')::bigint > 120 then
   raise insufficient_privilege using message='Siren provider service identity required';
 end if;
 select jsonb_build_object('stripe_account',c.stripe_account,
    'paypal_merchant',coalesce(c.paypal_merchant,''),'paypal_app_id',coalesce(c.paypal_app_id,''),
    'paypal_product',c.paypal_product,'paypal_plan',c.paypal_plan,
    'paypal_webhook_id',coalesce(c.paypal_webhook_id,''),'paypal_usage_webhook_id',coalesce(c.paypal_usage_webhook_id,''))
 into strict result from payment.siren_provider_config c
 join payment.software_contract_offers o on (o.provider,o.provider_plan,o.service)=(c.paypal_provider,c.paypal_plan,c.service)
 where o.plan='siren-monthly-v1' and o.amount_minor=900 and o.currency='USD' and o.period_months=1;
 return result;
end $$;
revoke all on function payment_api.payment_siren_provider_config() from public,payment_pgrst,payment_app_rw,software_event_writer;
grant execute on function payment_api.payment_siren_provider_config() to payment_app_ro;
notify pgrst,'reload schema';
commit;
