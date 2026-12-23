begin;
grant usage on schema payment_api to payment_app_ro,payment_app_rw;
grant payment_app_ro to payment_app_rw;
do $$
begin
 if has_table_privilege('payment_app_ro','payment.siren_provider_config','SELECT')
    or has_table_privilege('payment_app_rw','payment.siren_provider_config','UPDATE')
    or has_function_privilege('software_event_writer','payment_api.payment_siren_provider_config()','EXECUTE')
    or has_function_privilege('anon','payment_api.payment_siren_provider_config()','EXECUTE')
 then raise exception 'excessive provider config privileges'; end if;
 begin
  update payment.siren_provider_config set paypal_webhook_id='ABC123456',paypal_usage_webhook_id='ABC123456';
  raise exception 'accepted duplicate webhook';
 exception when check_violation then null; end;
end $$;
set local role payment_app_ro;
do $$
declare
 t bigint := floor(extract(epoch from statement_timestamp()));
 good jsonb := jsonb_build_object('role','payment_app_ro','service','payment','tenant_id','siren-observer',
   'iss','https://api.re8ch.com/payment','iat',t,'exp',t+120);
 bad jsonb;
 cfg jsonb;
begin
 foreach bad in array array['{}'::jsonb,good-'exp',good-'iat',good||'{"tenant_id":"foreign"}'::jsonb,
 good||'{"sub":"other"}'::jsonb,good||'{"user_id":"other"}'::jsonb,good||'{"product_user_id":"other"}'::jsonb,
 good||'{"role":"payment_app_rw"}'::jsonb,good||'{"service":"credits"}'::jsonb,good||'{"iss":"other"}'::jsonb,
 good||jsonb_build_object('exp',t),good||jsonb_build_object('exp',t+121),good||jsonb_build_object('iat',t+1)] loop
   perform set_config('request.jwt.claims',bad::text,true);
   begin
    perform payment_api.payment_siren_provider_config();
    raise exception 'accepted invalid claims';
   exception when insufficient_privilege then null; end;
 end loop;
 perform set_config('request.jwt.claims',good::text,true);
 cfg := payment_api.payment_siren_provider_config();
 if cfg is distinct from '{"stripe_account":"acct_1RiefVIKuwqUGLEp","paypal_merchant":"","paypal_app_id":"",
  "paypal_product":"PROD-6XB645962B158553X","paypal_plan":"P-13532321JF201520ENMVQ4GQ",
  "paypal_webhook_id":"","paypal_usage_webhook_id":""}'::jsonb then raise exception 'invalid provider configuration'; end if;
end $$;
set local role payment_app_rw;
do $$
begin
 perform payment_api.payment_siren_provider_config();
 raise exception 'inherited role accepted';
exception when insufficient_privilege then null; end $$;
rollback;
