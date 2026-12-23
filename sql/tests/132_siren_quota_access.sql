begin;
set local timezone='America/Los_Angeles';
create function pg_temp.check_siren_access(channel text, offer text, sub_id text, checkout_id text)
returns void language plpgsql as $$
declare data jsonb; proof jsonb; org text; buyer text; rev text; ref uuid; field text;
 window_start timestamptz:=date_trunc('month',statement_timestamp(),'UTC');
 t timestamptz:=statement_timestamp();
begin
 assert (select count(*) from fixture_proof)=2;
 assert has_function_privilege('payment_pgrst','payment_api.software_quota_state(text,text,text,jsonb,uuid)','execute');
 assert not has_function_privilege('software_event_writer','payment_api.software_quota_state(text,text,text,jsonb,uuid)','execute');
 for data in select payload from fixture_proof loop
  org:=data->>'tenant'; buyer:=data->>'payer'; rev:=data->>'revision'; proof:=data->'proof';
  assert proof->>'provider'='stripe';
  -- The exported billing fixture is Stripe. Vary only the provider on the payment side.
  proof:=proof||jsonb_build_object('provider',channel);
  assert not (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
  insert into payment.siren_usage_consents
    (obligation,quota_id,tenant,payer,provider,merchant,provider_customer,signed_contract,
     consent_sha256,revision,period_start,approved_at)
  values((proof->>'obligation_id')::uuid,(proof->>'quota_id')::uuid,org,buyer,channel,'group',
   'customer',proof->>'signed_contract',repeat('b',64),rev,window_start,window_start-interval '1 day');
  if rev='siren-monthly-v1' then
   insert into payment.software_contract_approvals
    (signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,expires_at)
   values(proof->>'signed_contract',repeat('b',64),org,buyer,'group','customer',channel,
    offer,t+interval '1 hour') returning reference into ref;
   assert payment_api.software_quota_state(org,buyer,rev,proof,ref)='{"checkout_ready":true,"allowed":false}'::jsonb;
   assert not (payment_api.software_quota_state(org,buyer,rev,proof,gen_random_uuid())->>'checkout_ready')::boolean;
   perform payment_api.software_access_claim(ref,channel,'group','customer',offer,sub_id,checkout_id);
   -- Another paid agreement for this buyer must not cover this quota.
   perform payment_api.software_access_bind(channel,'group','sub_other',org,buyer,'siren-observer/observability.v1',
    rev,900,'USD','customer',1,offer);
   perform payment_api.software_access_event(channel,'group','sub_other','other','paid','other',t-interval '1 day',t+interval '29 days',900,'USD');
   perform payment_api.software_access_event(channel,'group',sub_id,'old','paid','old',t-interval '30 days',t,900,'USD');
   assert not (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
   assert payment_api.software_access_event(channel,'group',sub_id,'renew','paid','charge1',t,t+interval '30 days',900,'USD')->>'result'='accepted';
   assert payment_api.software_access_event(channel,'group',sub_id,'renew','paid','charge1',t,t+interval '30 days',900,'USD')->>'result'='replay';
   assert (select count(*) from payment.software_access_events where provider=channel and merchant='group' and event='renew')=1;
   assert (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
   assert payment_api.software_access_event(channel,'group',sub_id,'refund','refunded','charge1',t,t+interval '1 second',900,'USD')->>'result'='accepted';
   assert payment_api.software_access_event(channel,'group',sub_id,'refund','refunded','charge1',t,t+interval '1 second',900,'USD')->>'result'='replay';
   assert (select count(*) from payment.software_access_events where provider=channel and merchant='group' and event='refund')=1;
   assert not (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
   perform payment_api.software_access_event(channel,'group',sub_id,'replacement','paid','charge2',t,t+interval '30 days',900,'USD');
  end if;
  assert (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
  foreach field in array array['quota_id','obligation_id','merchant','provider_customer','signed_contract','consent_sha256','provider'] loop
   assert not (payment_api.software_quota_state(org,buyer,rev,proof||jsonb_build_object(field,'other'),null)->>'allowed')::boolean;
  end loop;
  if rev='siren-monthly-v1' then
   perform payment_api.software_access_event(channel,'group',sub_id,'cancel','cancelled','',t,t,0,'USD');
  else
   update payment.siren_usage_consents set revoked_at=t where tenant=org;
  end if;
  assert not (payment_api.software_quota_state(org,buyer,rev,proof,null)->>'allowed')::boolean;
 end loop;
end $$;

savepoint before_provider;
select pg_temp.check_siren_access('stripe','price_1UpcUnIKuwqUGLEpJPOgSpc4','sub_auto','cs_live_auto');
rollback to before_provider;
select pg_temp.check_siren_access('paypal','P-13532321JF201520ENMVQ4GQ','I-AUTO','I-AUTO');
rollback;
