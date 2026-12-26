-- Disposable shared installation only.
begin;
set local timezone='UTC';
insert into billing.platform_fee_versions values(now(),0);
do $$
declare
 seller uuid:=gen_random_uuid(); actor_id uuid:=gen_random_uuid(); owner_account uuid;
 who text:='re8ch:user:'||actor_id; org text:='siren-wallet-example';
 m text:='acct_1RiefVIKuwqUGLEp'; customer_id text:='cus_example';
 k uuid; ref uuid; q uuid; w uuid; t timestamptz; result jsonb; req jsonb;
 author jsonb; due jsonb; evidence jsonb; approval_id text; n integer;
begin
 assert (select count(*)=2 from pg_trigger where tgname in ('check_service_quota','check_service_model') and tgenabled='O');
 assert not has_function_privilege('payment_app_ro','payment_api.siren_wallet_due(text,text)','execute');
 assert not has_function_privilege('payment_pgrst','payment_api.siren_wallet_event(text,text,text,jsonb)','execute');
 assert not has_function_privilege('software_event_writer','payment_api.siren_wallet_request(text,text,text,jsonb)','execute');
 assert not has_function_privilege('software_contract_approver','payment.configure_siren_paypal(text,text,text,text)','execute');
 insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','siren-observer','CREDITS') on conflict do nothing;
 select id into strict owner_account from billing.accounts where owner_ref='siren-observer' and owner_kind='organization' and unit='CREDITS';
 insert into billing.accounts(owner_kind,owner_ref,unit) values('organization',org,'CREDITS'),('organization','siren-monthly-example','CREDITS');
 insert into bifurcate_metering.siren_merchants values('stripe',m,true) on conflict do nothing;
 perform payment_api.bifurcate_model_register(seller,array['siren-observer'],owner_account,'siren-observer/observability.v1',
    'siren-usage-v1','software.siren.request','successful request',1,0,true);
 perform payment_api.bifurcate_model_register(seller,array['siren-observer'],owner_account,'siren-observer/observability.v1',
    'siren-monthly-v1','software.siren.request','successful request',1,0,true);
 begin
   perform payment_api.bifurcate_quota_create(actor_id,array[org],
    (select id from bifurcate_metering.models where revision='siren-usage-v1' and price_atoms=0 limit 1),
    (select id from billing.accounts where owner_ref=org and unit='CREDITS'),
    'siren-observer/observability.v1',100,now(),now()+interval '1 month',true,0,'unsigned-request');
   raise exception 'unsigned cash quota accepted';
 exception when insufficient_privilege then
   if sqlerrm<>'signed Siren window required' then raise; end if;
 end;
 w:=payment.siren_enroll('example-contract',repeat('e',64),org,who,'stripe',m,customer_id,'siren-usage-v1');
 assert w=payment.siren_enroll('example-contract',repeat('e',64),org,who,'stripe',m,customer_id,'siren-usage-v1');
end $$;
do $$
declare
 seller uuid:=gen_random_uuid(); actor_id uuid:=gen_random_uuid(); owner_account uuid;
 who text:='re8ch:user:'||actor_id; org text:='siren-wallet-example';
 m text:='acct_1RiefVIKuwqUGLEp'; customer_id text:='cus_example';
 k uuid; ref uuid; q uuid; w uuid; t timestamptz; result jsonb; req jsonb;
 author jsonb; due jsonb; evidence jsonb; approval_id text; n integer;
begin
 select obligation,split_part(payer,':',3)::uuid,payer into strict w,actor_id,who from payment.siren_usage_consents where tenant=org;
 select quota_id,period_start into strict q,t from payment.siren_usage_consents where obligation=w;
 begin
   update bifurcate_metering.quotas set actor=gen_random_uuid() where id=q;
   raise exception 'accepted changed actor';
 exception when insufficient_privilege then
   if sqlerrm<>'signed Siren quota binding is immutable' then raise; end if;
 end;
 result:=payment_api.siren_consumer_quota(actor_id,array[org],org,'siren-usage-v1');
 assert result->>'allowed'='true';
 assert payment_api.software_quota_state(org,who,'siren-usage-v1',result->'proof',null)->>'allowed'='false';
 req:=jsonb_build_object('contract',w,'provider','stripe','mode','prepaid','amount_minor',1500,'idempotency_key',gen_random_uuid());
 begin
   perform payment_api.siren_wallet_request(org,who,'topup',req);
   raise exception 'missing identity accepted';
 exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claims',jsonb_build_object('tenant_id',org,'identity_subject',who,'sub',actor_id)::text,true);
 k:=(payment_api.siren_wallet_request(org,who,'topup',req)->>'order_id')::uuid;
 assert payment_api.siren_wallet_request(org,who,'topup',req)->>'order_id'=k::text;
 evidence:=jsonb_build_object('order_id',k,'provider_customer',customer_id,'approval_id','cs_example',
  'charge','pi_example','currency','USD','amount_minor',1500);
 perform payment_api.siren_wallet_event('stripe',m,'approval',evidence||'{"kind":"approval"}');
 assert payment_api.siren_wallet_lookup('stripe',m,'cs_example','')->>'order_id'=k::text;
 assert payment_api.siren_wallet_lookup('stripe',m,'','',k)->>'order_id'=k::text;
 assert payment_api.siren_wallet_event('stripe',m,'payment',evidence||'{"kind":"paid"}')->>'result'='accepted';
 assert payment_api.siren_wallet_event('stripe',m,'payment',evidence||'{"kind":"paid"}')->>'result'='replay';
 assert payment_api.siren_wallet_event('stripe',m,'payment-again',evidence||'{"kind":"paid"}')->>'result'='replay';
 begin
  perform payment_api.siren_wallet_event('stripe',m,'payment',evidence||'{"kind":"paid","amount_minor":1}');
  raise exception 'event ID collision accepted';
 exception when raise_exception then assert sqlerrm='wallet event conflict'; end;
 assert payment_api.software_quota_state(org,who,'siren-usage-v1',result->'proof',null)->>'allowed'='true';
 assert payment_api.siren_wallet_request(org,who,'status',req)->>'balance_minor'='1500';
 req:=req||jsonb_build_object('mode','auto_topup','idempotency_key',gen_random_uuid());
 author:=payment_api.siren_wallet_request(org,who,'authorize',req);
 assert author->>'authorized_limit'='500';
 evidence:=jsonb_build_object('order_id',author->'order_id','provider_customer',customer_id,'approval_id','cs_setup','payment_method','pm_example');
 perform payment_api.siren_wallet_event('stripe',m,'setup',evidence||'{"kind":"approval"}');
 assert payment_api.siren_wallet_request(org,who,'confirm',req)->>'approval_id'='cs_setup';
 perform payment_api.siren_wallet_event('stripe',m,'authorized',evidence||'{"kind":"authorized"}');
 assert payment_api.siren_wallet_due('stripe',m)='{}';
 begin
  perform payment_api.bifurcate_measurement_record(actor_id,array[org],q,'no-funds',1501,t,t+interval '1 second',repeat('a',64));
  raise exception 'overdraw accepted';
 exception when raise_exception then assert sqlerrm='Siren balance insufficient'; end;
 for i in 1..2 loop
   perform payment_api.bifurcate_measurement_record(actor_id,array[org],q,'consume',1500,t,t+interval '1 second',repeat('a',64));
 end loop;
 assert payment_api.siren_wallet_request(org,who,'status',req)->>'balance_minor'='0';
 due:=payment_api.siren_wallet_due('stripe',m);
 assert due->>'amount_minor'='500' and due->>'payment_method'='pm_example';
 assert payment_api.siren_wallet_due('stripe',m)='{}';
 perform payment_api.siren_wallet_event('stripe',m,'automatic',due||'{"kind":"paid","charge":"pi_auto"}');
 perform payment_api.bifurcate_measurement_record(actor_id,array[org],q,'cross-cap',98500,t,t+interval '1 second',repeat('b',64));
 perform payment_api.bifurcate_measurement_record(actor_id,array[org],q,'free',1,t,t+interval '1 second',repeat('c',64));
 assert exists(select from bifurcate_metering.measurements x where x.quota_id=q);
 assert not exists(select from bifurcate_metering.measurements x where x.quota_id=q and x.charge_atoms<>0);
 assert payment_api.siren_wallet_request(org,who,'status',req)->>'balance_minor'='0';
 assert payment_api.siren_wallet_due('stripe',m)='{}';
 assert payment_api.software_quota_state(org,who,'siren-usage-v1',result->'proof',null)->>'allowed'='true';
 assert (select consumed=100001 from bifurcate_metering.quotas where id=q);
 assert (select prepaid_minor=2000 and postpaid_minor=0 from payment.siren_windows where obligation=w);
 assert payment_api.siren_wallet_request(org,who,'revoke',req)->>'auto_topup_enabled'='false';
 assert (select sum(amount_minor)=0 from payment.siren_cash_entries);
 org:='siren-monthly-example';
 insert into payment.software_contract_approvals(signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,expires_at)
 values('monthly-example',repeat('f',64),org,who,m,customer_id,'stripe','price_1UpcUnIKuwqUGLEpJPOgSpc4',clock_timestamp()+interval '2 hours') returning reference into ref;
 perform payment.siren_enroll('monthly-example',repeat('f',64),org,who,'stripe',m,customer_id,'siren-monthly-v1');
 result:=payment_api.siren_checkout_quota(actor_id,array[org],org,'siren-monthly-v1');
 assert result->>'allowed'='true';
 assert payment_api.software_quota_state(org,who,'siren-monthly-v1',result->'proof',ref)='{"checkout_ready":true,"allowed":false}';
 perform payment_api.software_access_claim(ref,'stripe',m,customer_id,'price_1UpcUnIKuwqUGLEpJPOgSpc4','sub_example','cs_live_example');
 t:=clock_timestamp();
 perform payment_api.software_access_event('stripe',m,'sub_example','evt_paid','paid','ch_example',t,t+interval '29 days',900,'USD');
 select quota_id into strict q from payment.siren_usage_consents where tenant=org;
 assert (select starts_at=t and ends_at=t+interval '29 days' from bifurcate_metering.quotas where id=q);
end $$;
do $$
declare
 seller uuid:=gen_random_uuid(); actor_id uuid:=gen_random_uuid(); owner_account uuid;
 who text:='re8ch:user:'||actor_id; org text:='siren-wallet-example';
 m text:='acct_1RiefVIKuwqUGLEp'; customer_id text:='cus_example';
 k uuid; ref uuid; q uuid; w uuid; t timestamptz; result jsonb; req jsonb;
 author jsonb; due jsonb; evidence jsonb; approval_id text; n integer;
begin
 org:='siren-monthly-example';
 select obligation,split_part(payer,':',3)::uuid,payer,period_start,quota_id into strict w,actor_id,who,t,q from payment.siren_usage_consents where tenant=org;
 result:=payment_api.siren_consumer_quota(actor_id,array[org],org,'siren-monthly-v1');
 assert payment_api.software_quota_state(org,who,'siren-monthly-v1',result->'proof',null)->>'allowed'='true';
 perform payment_api.bifurcate_measurement_record(actor_id,array[org],q,'large',100000,t,t+interval '1 second',repeat('e',64));
 assert (select postpaid_minor=2000 from payment.siren_windows where obligation=w);
 assert payment_api.software_quota_state(org,who,'siren-monthly-v1',result->'proof',null)->>'allowed'='true';
 perform payment_api.software_access_event('stripe',m,'sub_example','evt_refund','refunded','ch_example',t,t+interval '1 day',900,'USD');
 assert payment_api.software_quota_state(org,who,'siren-monthly-v1',result->'proof',null)->>'allowed'='false';
end $$;
rollback;
