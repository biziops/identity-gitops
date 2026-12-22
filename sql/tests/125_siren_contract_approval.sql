begin;
set local role software_contract_approver;
do $$
declare ref uuid;
begin
 insert into payment.software_contract_approvals
 (signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,expires_at)
 values('fixture-contract',repeat('a',64),'org','payer','merchant','customer','stripe',
   'price_1UpcUnIKuwqUGLEpJPOgSpc4',now()+interval '1 day') returning reference into ref;
 perform set_config('fixture.reference',ref::text,true);
end $$;
set local role payment_pgrst;
do $$
declare ref uuid:=current_setting('fixture.reference')::uuid;
begin
 assert payment_api.software_contract_checkout(ref,'org','payer')->>'amount_minor'='900';
 assert payment_api.software_contract_checkout(ref,'other','payer')='{}'::jsonb;
 assert payment_api.software_contract_checkout(ref,'org','other')='{}'::jsonb;
 assert not has_function_privilege(current_user,'payment_api.software_access_claim(uuid,text,text,text,text,text,text)','execute');
end $$;
set local role software_event_writer;
do $$
declare ref uuid:=current_setting('fixture.reference')::uuid; price text:='price_1UpcUnIKuwqUGLEpJPOgSpc4';
begin
 assert not has_function_privilege(current_user,'payment_api.software_access_bind(text,text,text,text,text,text,text,bigint,text,text,integer,text)','execute');
 assert not has_any_column_privilege(current_user,(select oid from pg_class where relname='software_contract_approvals'),'INSERT');
 begin
  perform payment_api.software_access_claim(ref,'stripe','merchant','other',price,'sub_X','cs_live_Y');
  assert false;
 exception when no_data_found then null; end;
 begin
  perform payment_api.software_access_claim(ref,'stripe','merchant','customer',price,'sub_X','cs_test_Y');
  assert false;
 exception when raise_exception then assert sqlerrm='invalid contract claim'; end;
 assert payment_api.software_access_claim(ref,'stripe','merchant','customer',price,'sub_X','cs_live_Y')->>'result'='accepted';
 assert payment_api.software_access_claim(ref,'stripe','merchant','customer',price,'sub_X','cs_live_Y')->>'result'='replay';
 begin
  perform payment_api.software_access_claim(ref,'stripe','merchant','customer',price,'sub_Z','cs_live_Y');
  assert false;
 exception when raise_exception then assert sqlerrm='contract already claimed'; end;
end $$;
set local role payment_pgrst;
do $$begin
 assert payment_api.software_contract_checkout(current_setting('fixture.reference')::uuid,'org','payer')='{}'::jsonb;
 assert payment_api.software_access('org','payer','siren-observer/observability.v1','siren-monthly-v1')='{"allowed":false}'::jsonb;
end $$;
set local role software_event_writer;
do $$begin
 perform payment_api.software_access_event('stripe','merchant','sub_X','evt','paid','ch1',now(),now()+interval '1 month',900,'USD');
end $$;
set local role payment_pgrst;
do $$begin
 assert payment_api.software_access('org','payer','siren-observer/observability.v1','siren-monthly-v1')='{"allowed":true}'::jsonb;
end $$;
reset role;
do $$declare r uuid;
begin
 insert into payment.software_contract_approvals
 (signed_contract,evidence_sha256,tenant,payer,merchant,customer,provider,provider_plan,approved_at,expires_at)
 values('stale',repeat('b',64),'org','payer','merchant','customer','stripe',
   'price_1UpcUnIKuwqUGLEpJPOgSpc4',now()-interval '4 hours',now()+interval '1 day') returning reference into r;
 assert payment_api.software_contract_checkout(r,'org','payer')='{}'::jsonb;
end $$;
rollback;
