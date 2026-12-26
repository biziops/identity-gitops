-- Only the trusted fixture knows both wallet IDs.
select id as buyer_wallet from billing.accounts where owner_ref='00000000-0000-4000-8000-000000000001' \gset
select id as seller_wallet from billing.accounts where owner_ref='00000000-0000-4000-8000-000000000002' \gset
begin isolation level serializable;
set local role authenticated;
set local request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","session_id":"10000000-0000-4000-8000-000000000002"}';
select api.bifurcate_model_register(:'seller_wallet','Meter','1','app.meter','call',1,2,true)->>'id' as model \gset
set local request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
select api.bifurcate_quota_create(:'model',:'buyer_wallet','meter',4,now()-interval '1 day',now()+interval '1 day',false,8,'api-test-quota')->>'id' as quota \gset
select api.bifurcate_measurement_record(:'quota','call',2,now()-interval '1 minute',now(),repeat('b',64))->>'id' as measurement \gset
select api.bifurcate_measurement_settle(:'measurement') is not null;
select set_config('test.measurement',:'measurement',true) is not null;
do $$begin
 begin
  perform api.bifurcate_measurement_refund(current_setting('test.measurement')::uuid,4,'api-test-refund');
  raise exception 'buyer authorized its own refund';
 exception when insufficient_privilege then null;
 end;
end$$;
set local request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","session_id":"10000000-0000-4000-8000-000000000002"}';
select api.bifurcate_measurement_refund(:'measurement',4,'api-test-refund') is not null;
set local request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
select api.bifurcate_quota_close(:'quota') is not null;
do $$begin
 if (select available_atoms from api.my_wallets()) is distinct from '85' then raise exception 'unexpected member balance';end if;
end$$;
rollback;
