-- Run only in a disposable database with an isolated grant projection.
begin;
set local plpgsql.check_asserts=on;
do $$begin
 assert current_setting('listen_addresses')='' and current_database()='re8ch_billing'
    and to_regclass('eighti.fixture_grants') is not null;
 assert not pg_has_role('supabase_admin','eighti_owner','SET');
 assert not has_schema_privilege('supabase_admin','eighti','USAGE');
 assert not has_schema_privilege('eighti_owner','payment','USAGE,CREATE');
 assert not has_table_privilege('supabase_admin','eighti.operations','SELECT');
 assert not has_table_privilege('supabase_admin','eighti.delegated_read_usage','TRIGGER');
 assert not has_table_privilege('payment_pgrst','payment.product_eighti_sales','SELECT,INSERT,UPDATE,DELETE');
 assert not has_function_privilege('eighti_runtime','payment.product_receipt_matches(text,text,text,timestamptz)','EXECUTE');
 assert not has_function_privilege('payment_pgrst','payment.product_eighti_meter()','EXECUTE');
end$$;
insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode,provider_healthy)
 values('8iops/agent-runtime.v1','8iops','software','Test','https://test.invalid','metered',true) on conflict do nothing;
insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','customer','CREDITS') on conflict do nothing;
insert into eighti.fixture_grants values
 ('customer','8iops','b','tool://8iops/agent-directory','https://eighti.service.re8ch.com','agents.read','r'),
 ('8iops','8iops','owner','tool://8iops/agent-directory','https://eighti.service.re8ch.com','agents.read','r');
do $$begin
 assert not payment.product_eighti_ready('customer','8iops/agent-runtime.v1');
 insert into payment.product_eighti_sales values ('customer','8iops/agent-runtime.v1','b','stale');
 assert not payment.product_eighti_ready('customer','8iops/agent-runtime.v1');
 update payment.product_eighti_sales set revision_ref='r' where tenant='customer';
 insert into eighti.fixture_grants values
 ('customer','8iops','b2','tool://8iops/agent-directory','https://eighti.service.re8ch.com','agents.read','r2');
 assert not payment.product_eighti_ready('customer','8iops/agent-runtime.v1');
 delete from eighti.fixture_grants where binding_ref='b2';
 insert into billing.subscriptions(consumer_tenant_ref,service_ref,status,account_id)
 select 'customer','8iops/agent-runtime.v1','active',id from billing.accounts
 where owner_ref='customer' and owner_kind='organization' and unit='CREDITS';
 assert not payment.product_eighti_ready('customer','8iops/agent-runtime.v1');
 update billing.subscriptions set status='suspended' where consumer_tenant_ref='customer';
 assert not payment.product_eighti_ready('customer','8iops/agent-runtime.v1');
 delete from billing.subscriptions where consumer_tenant_ref='customer';
 assert payment.product_eighti_ready('customer','8iops/agent-runtime.v1');
 assert not payment.product_eighti_ready('other','8iops/agent-runtime.v1');
 assert not payment.product_eighti_ready('customer','8iops/tool-catalog.v1');
 assert not payment.product_eighti_ready('8iops','8iops/agent-runtime.v1');
end$$;
insert into payment.product_wallets(tenant,plan,units) values('customer','eighti-agent-runtime-v1',1);
insert into eighti.operations values('op','customer','GET','/v1/agents','Pending',null,null,null);
set local role eighti_runtime;
insert into eighti.delegated_read_usage(operation_id,issuer,request_id,tenant,owner_org,binding_ref,revision_ref,service_ref)
values('op','issuer',gen_random_uuid(),'customer','8iops','b','r','8iops/agent-runtime.v1');
reset role;
update eighti.operations set status=200,state='Completed',finished_at=now(),
 response='{"operationId":"op","result":{"organizationRef":"customer"}}' where operation_id='op';
set local role eighti_runtime;
set constraints all immediate;
reset role;
insert into eighti.delegated_read_usage select * from eighti.delegated_read_usage on conflict do nothing;
do $$begin
 assert (select units=0 from payment.product_wallets where tenant='customer');
 assert (select count(*)=1 from payment.product_debits where tenant='customer');
 insert into eighti.operations select 'op2',tenant,method,path,state,status,
   jsonb_set(response,'{operationId}','"op2"'),finished_at from eighti.operations where operation_id='op';
 begin
  insert into eighti.delegated_read_usage(operation_id,issuer,request_id,tenant,owner_org,binding_ref,revision_ref,service_ref)
  values('op2','issuer',gen_random_uuid(),'customer','8iops','b','r','8iops/agent-runtime.v1');
  raise exception 'should reject exhausted balance';
 exception when raise_exception then if sqlerrm<>'prepaid balance exhausted' then raise; end if; end;
 update payment.product_wallets set units=1 where tenant='customer';
 begin
  insert into eighti.delegated_read_usage(operation_id,issuer,request_id,tenant,owner_org,binding_ref,revision_ref,service_ref)
  values('op2','issuer',gen_random_uuid(),'customer','8iops','b','wrong','8iops/agent-runtime.v1');
  raise exception 'should reject wrong revision';
 exception when raise_exception then if sqlerrm<>'invalid prepaid read receipt' then raise; end if; end;
 update eighti.operations set response=jsonb_set(response,'{result,organizationRef}','"foreign"') where operation_id='op2';
 begin
  insert into eighti.delegated_read_usage(operation_id,issuer,request_id,tenant,owner_org,binding_ref,revision_ref,service_ref)
  values('op2','issuer',gen_random_uuid(),'customer','8iops','b','r','8iops/agent-runtime.v1');
  raise exception 'foreign receipt accepted';
 exception when raise_exception then if sqlerrm<>'invalid prepaid read receipt' then raise; end if; end;
 assert (select units=1 from payment.product_wallets where tenant='customer');
end$$;
insert into billing.usage_events(event_id,service_ref,account_id,meter_code,quantity,period_start,period_end,evidence_sha256,source_kind)
 select payment.product_read_key('customer','8iops/agent-runtime.v1','op'),'8iops/agent-runtime.v1',id,'successful_calls',1,
 clock_timestamp()-interval '2 seconds',clock_timestamp()-interval '1 second',repeat('a',64),'platform_gateway' from billing.accounts
 where owner_kind='organization' and owner_ref='customer' and unit='CREDITS';
do $$begin
 assert exists(select from billing.usage_events where event_id=payment.product_read_key('customer','8iops/agent-runtime.v1','op')
 and settled_at is not null);
 assert (select count(*)=1 from payment.product_debits where tenant='customer');
end$$;
insert into billing.usage_events select * from billing.usage_events
 where event_id=payment.product_read_key('customer','8iops/agent-runtime.v1','op')
 on conflict do nothing;
do $$declare account uuid;
begin
 select id into strict account from billing.accounts where owner_kind='organization' and owner_ref='customer' and unit='CREDITS';
 begin
  insert into billing.usage_events(event_id,service_ref,account_id,meter_code,quantity,period_start,period_end,evidence_sha256,source_kind)
  values('missing-receipt','8iops/agent-runtime.v1',account,'successful_calls',1,
   clock_timestamp()-interval '1 second',clock_timestamp(),repeat('a',64),'platform_gateway');
  raise exception 'unmatched event accepted';
 exception when raise_exception then if sqlerrm<>'unmatched prepaid projection' then raise; end if; end;
 insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','credits-only','CREDITS') returning id into account;
 insert into billing.usage_events(event_id,service_ref,account_id,meter_code,quantity,period_start,period_end,evidence_sha256,source_kind)
 values('credits','8iops/agent-runtime.v1',account,'successful_calls',1,
  clock_timestamp()-interval '1 second',clock_timestamp(),repeat('b',64),'platform_gateway');
 assert (select settled_at is null from billing.usage_events where event_id='credits');
 assert (select count(*)=1 from payment.product_debits where tenant='customer');
end$$;
-- The independent catalog binding must never spend the agent wallet.
insert into eighti.fixture_grants values
 ('customer','8iops','catalog-binding','tool://8iops/tool-catalog','https://eighti.service.re8ch.com','catalog.read','rev');
insert into payment.product_eighti_sales values('customer','8iops/tool-catalog.v1','catalog-binding','rev');
insert into payment.product_wallets(tenant,plan,units) values('customer','eighti-tool-catalog-v1',3);
insert into eighti.operations values('catalog-op','customer','GET','/v1/catalog','Completed',200,
 '{"operationId":"catalog-op","result":{"organizationRef":"customer"}}',clock_timestamp());
set local role eighti_runtime;
insert into eighti.delegated_read_usage(operation_id,issuer,request_id,tenant,owner_org,binding_ref,revision_ref,service_ref)
 values('catalog-op','issuer',gen_random_uuid(),'customer','8iops','catalog-binding','rev','8iops/tool-catalog.v1');
reset role;
do $$begin
 assert (select units=2 from payment.product_wallets where tenant='customer' and plan='eighti-tool-catalog-v1');
 assert (select units=1 from payment.product_wallets where tenant='customer' and plan='eighti-agent-runtime-v1');
 assert (select count(*)=2 from payment.product_debits where tenant='customer');
end$$;
rollback;
