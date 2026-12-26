-- Run inside the reviewed installer transaction only, after provider and
-- signed callback verification. Bind non-secret route IDs as LOCAL settings.
-- No API keys, signing secrets or client secrets belong in this session.
do $enable$
declare
 route payment.siren_provider_config;
 pp text:=nullif(current_setting('siren.paypal_merchant',true),'');
 app text:=nullif(current_setting('siren.paypal_app',true),'');
 stripe text:=nullif(current_setting('siren.stripe_account',true),'');
begin
 if current_database()<>'re8ch_billing' or current_user<>'supabase_admin' or pg_is_in_recovery()
 then raise exception 'unexpected Siren installer'; end if;
 perform set_config('lock_timeout','5s',true);
 perform pg_advisory_xact_lock(hashtextextended('biziops-billing-schema',0));
 if not exists(select from payment.siren_schema_revisions where source='sql/141_siren_self_checkout.sql')
    or exists(select from payment.siren_self_orders)
    or exists(select from payment.siren_accounts)
    or exists(select from bifurcate_metering.siren_merchants where enabled)
 then raise exception 'first activation requires reviewed, unused installation'; end if;
 select * into strict route from payment.siren_provider_config where service='siren-observer/observability.v1'
   and stripe_account=stripe and paypal_webhook_id='6HY91155016619535'
   and paypal_usage_webhook_id='3YV8279634895790W' and paypal_plan='P-13532321JF201520ENMVQ4GQ'
   and paypal_product='PROD-6XB645962B158553X' for update;
 perform payment.configure_siren_paypal(pp,app,route.paypal_webhook_id,route.paypal_usage_webhook_id);
 insert into bifurcate_metering.siren_merchants(provider,merchant,enabled)
 values('stripe',route.stripe_account,true),('paypal',pp,true)
 on conflict(provider,merchant) do update set enabled=true;
end $enable$;
