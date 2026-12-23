begin;
set local timezone='America/Los_Angeles';
do $$
declare data jsonb; proof jsonb; org text; buyer text; rev text; ref uuid; field text;
 window_start timestamptz:=date_trunc('month',statement_timestamp(),'UTC');
 t timestamptz:=statement_timestamp();
begin
 assert (select count(*) from fixture_proof)=2;
 assert has_function_privilege('payment_pgrst','payment_api.software_quota_state(text,text,text,jsonb,uuid)','execute');
 assert not has_function_privilege('software_event_writer','payment_api.software_quota_state(text,text,text,jsonb,uuid)','execute');
 for data in select payload from fixture_proof loop
  org:=data->>'tenant'; buyer:=data->>'payer'; rev:=data->>'revision'; proof:=data->'proof';
  assert not (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
  insert into payment.siren_usage_consents
    (obligation,quota_id,tenant,payer,provider,merchant,provider_customer,signed_contract,
     consent_sha256,revision,period_start,approved_at)
  values((proof->>'obligation_id')::uuid,(proof->>'quota_id')::uuid,org,buyer,'stripe','group',
   'customer',proof->>'signed_contract',repeat('b',64),rev,window_start,window_start-interval '1 day');
  if rev='siren-monthly-v1' then
   insert into payment.software_contract_approvals
    (signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,expires_at)
   values(proof->>'signed_contract',repeat('b',64),org,buyer,'group','customer','stripe',
    'price_1UpcUnIKuwqUGLEpJPOgSpc4',t+interval '1 hour') returning reference into ref;
   assert payment_api.software_quota_state(org,buyer,rev,proof,ref)='{"checkout_ready":true,"allowed":false}'::jsonb;
   assert not (payment_api.software_quota_state(org,buyer,rev,proof,gen_random_uuid())->>'checkout_ready')::boolean;
   perform payment_api.software_access_claim(ref,'stripe','group','customer','price_1UpcUnIKuwqUGLEpJPOgSpc4','sub_auto','cs_live_auto');
   -- Another paid agreement for this buyer must not cover this quota.
   perform payment_api.software_access_bind('stripe','group','sub_other',org,buyer,'siren-observer/observability.v1',
    rev,900,'USD','customer',1,'price_1UpcUnIKuwqUGLEpJPOgSpc4');
   perform payment_api.software_access_event('stripe','group','sub_other','other','paid','other',t-interval '1 day',t+interval '29 days',900,'USD');
   perform payment_api.software_access_event('stripe','group','sub_auto','old','paid','old',t-interval '30 days',t,900,'USD');
   assert not (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
   perform payment_api.software_access_event('stripe','group','sub_auto','renew','paid','charge1',t,t+interval '30 days',900,'USD');
   assert (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
   perform payment_api.software_access_event('stripe','group','sub_auto','refund','refunded','charge1',t,t+interval '1 second',900,'USD');
   assert not (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
   perform payment_api.software_access_event('stripe','group','sub_auto','replacement','paid','charge2',t,t+interval '30 days',900,'USD');
  end if;
  assert (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
  foreach field in array array['quota_id','obligation_id','merchant','provider_customer','signed_contract','consent_sha256','provider'] loop
   assert not (payment_api.software_quota_state(org,buyer,rev,proof||jsonb_build_object(field,'other'),null)->>'allowed')::boolean;
  end loop;
  if rev='siren-monthly-v1' then
   perform payment_api.software_access_event('stripe','group','sub_auto','cancel','cancelled','',t,t,0,'USD');
  else
   update payment.siren_usage_consents set revoked_at=t where tenant=org;
  end if;
  assert not (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
 end loop;
end $$;
rollback;
