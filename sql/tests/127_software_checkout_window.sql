begin;
do $$
declare
 r uuid; a timestamptz:=date_trunc('second',statement_timestamp())-interval '1 minute';
 expires timestamptz; result jsonb;
begin
 for i in 1..3 loop
  expires:=a+(array[interval '1 day',interval '2 hours',interval '46 minutes'])[i];
  insert into payment.software_contract_approvals
   (signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,approved_at,expires_at)
  values('deadline-'||i,repeat('b',64),'org','payer','merchant','customer','stripe',
    'price_1UpcUnIKuwqUGLEpJPOgSpc4',a,expires) returning reference into r;
  result:=payment_api.software_contract_checkout(r,'org','payer');
  assert result=payment_api.software_contract_checkout(r,'org','payer');
  if i=3 then
   assert result='{}'::jsonb;
  else
   assert jsonb_typeof(result->'checkout_expires')='number';
   assert (result->>'checkout_expires')::bigint=extract(epoch from
     case when i=1 then a+interval '4 hours' else expires-interval '15 minutes' end);
  end if;
 end loop;
end $$;
rollback;
