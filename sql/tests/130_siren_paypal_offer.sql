begin;
do $$
declare
 r uuid; offer constant text:='P-13532321JF201520ENMVQ4GQ';
begin
 assert not has_table_privilege('payment_app_rw','payment.software_contract_offers','INSERT');
 insert into payment.software_contract_approvals
  (signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,expires_at)
 values ('paypal-offer-test',repeat('a',64),'org','payer','merchant','buyer','paypal',offer,now()+interval '1 day')
 returning reference into r;
 assert payment_api.software_contract_checkout(r,'org','other')='{}'::jsonb;
 assert payment_api.software_contract_checkout(r,'org','payer') @>
   jsonb_build_object('provider','paypal','provider_plan',offer,'plan','siren-monthly-v1',
    'amount_minor',900,'currency','USD','service','siren-observer/observability.v1');
 begin
  perform payment_api.software_access_claim(r,'paypal','merchant','other',offer,'I-TEST','I-TEST');
  raise exception 'unexpected payer accepted';
 exception when no_data_found then null;
 end;
 assert payment_api.software_access_claim(r,'paypal','merchant','buyer',offer,'I-TEST','I-TEST')->>'result'='accepted';
 assert payment_api.software_access_binding('paypal','merchant','I-TEST',null)->>'period_months'='1';
 assert payment_api.software_access('org','payer','siren-observer/observability.v1','siren-monthly-v1')->>'allowed'='false';
end $$;
rollback;
