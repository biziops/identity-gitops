begin isolation level serializable;
set local role authenticated;
set local request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","session_id":"10000000-0000-4000-8000-000000000002"}';
select api.bifurcate_model_register(:'seller_wallet','Meter','1','app.meter','call',1,2,true)->>'id' as model \gset
select api.bifurcate_model_read(:'model') is not null;
set local request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
select api.bifurcate_quota_create(:'model',:'buyer_wallet','app:'||:'model',4,now()-interval '1 day',now()+interval '1 day',false,8,'api-test-quota')->>'id' as quota \gset
select api.bifurcate_quota_read(:'quota') is not null;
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
select 1/((api.bifurcate_quota_reconcile(:'quota')->>'balanced')::boolean::int);
select 1/((api.my_journal(:'buyer_wallet')->>'count')::int>0)::int;
commit;
insert into core.organizations values ('a','active','Example');
insert into core.organization_members values ('00000000-0000-4000-8000-000000000001','a','active','member');
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
select set_config('test.org_wallet',:'org_wallet',false) is not null;
set role authenticated;
select 1/((api.my_journal(:'org_wallet')->>'count')::int>=0)::int;
do $$begin
 begin
 perform api.bifurcate_model_register(current_setting('test.org_wallet')::uuid,'Meter','1','app.test','call',1,1,true);
 raise exception 'member wrote a tariff';
 exception when insufficient_privilege then null;
 end;
end$$;
reset role;
update core.organization_members set status='suspended';
set role authenticated;
do $$begin
 begin
 perform api.my_journal(current_setting('test.org_wallet')::uuid);
 raise exception 'suspended member read ledger';
 exception when insufficient_privilege then null;
 end;
end$$;
reset role;
delete from auth.sessions;
set role authenticated;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
do $$begin
 begin
 perform api.my_wallets();
 raise exception 'revoked session accepted';
 exception when insufficient_privilege then null;
 end;
end$$;
