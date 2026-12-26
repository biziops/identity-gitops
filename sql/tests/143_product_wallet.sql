begin;
-- Fixtures for the private PG17 test database only.
insert into billing.services(service_ref,owner_tenant_ref,service_kind,name,endpoint_ref,pricing_mode,provider_healthy)
 select service_ref,seller,case when seller='admin' then 'platform' else 'software' end,
 plan,'https://test.invalid/'||plan,'metered',true from payment.product_plans
 on conflict(service_ref) do update set lifecycle='published',provider_healthy=true;

insert into billing.accounts(owner_kind,owner_ref,unit)
 select 'organization',t,'CREDITS' from unnest(array['test-a','test-b','test-d','test-e']) t on conflict do nothing;
with prices as (
 insert into billing.price_versions(service_ref,source_ref,effective_at)
 select service_ref,'local-fixture',now()-interval '1 hour' from payment.product_plans
 returning id,service_ref)
insert into billing.price_components(price_version_id,meter_code,display_unit,bundle_quantity,amount_minor)
 select id,meter,'unit',units_per_cent,1 from prices join payment.product_plans using(service_ref);

insert into billing.usage_events(event_id,service_ref,account_id,meter_code,quantity,period_start,period_end,evidence_sha256,source_kind)
 select 'initial-'||owner_ref,'platform/application.ledger.v1',id,'instance_runtime',60,
 now()-interval '60 seconds',now(),repeat('a',64),'platform_gateway'
 from billing.accounts where owner_ref in ('test-a','test-b','test-d','test-e') and owner_kind='organization' and unit='CREDITS';

do $$
begin
 assert not payment.product_ready('test-a','8iops/tool-catalog.v1');
 assert not payment.product_ready('test-a','platform/application.ledger.v1');
 assert not payment.product_ready('missing','platform/application.ledger.v1');
end $$;
create or replace function payment.product_ledger_ready(p_tenant text)
returns boolean language sql stable set search_path=pg_catalog as $$ select p_tenant in ('test-a','test-b','test-d','test-e') $$;
create or replace function payment.product_eighti_ready(p_tenant text,p_service_ref text)
returns boolean language sql stable set search_path=pg_catalog as $$ select p_tenant in ('test-a','test-b','test-d','test-e') $$;
-- End of fixtures.
do $$
declare
 who text:='re8ch:user:22222222-2222-4222-8222-222222222222';
 s payment.product_plans; prov text; r jsonb; a jsonb; ref uuid; m text; ck text;
 n integer:=0; charge_id text; ts timestamptz; acc uuid; ev text;
begin
 assert has_function_privilege('payment_pgrst','payment_api.product_wallet(text,text,text)','execute');
 assert not has_function_privilege('software_event_writer','payment_api.product_checkout(text,text,text,text,boolean)','execute');
 assert not has_function_privilege('payment_pgrst','payment_api.product_prepaid(text,text,uuid,text,text,text,text,integer,text,text)','execute');
 assert not has_function_privilege('payment_pgrst','payment.product_debit(text,text,text,bigint,timestamptz)','execute');
 assert not has_table_privilege('payment_pgrst','payment.product_orders','select');
 perform set_config('request.jwt.claims',jsonb_build_object('tenant_id','test-a','identity_subject',who,'sub',split_part(who,':',3))::text,true);
 begin
  perform payment_api.product_checkout('test-b',who,'eighti-tool-catalog-v1','stripe',true);
  raise exception 'foreign tenant accepted';
 exception when insufficient_privilege then null; end;
 begin
  perform payment_api.product_checkout('test-a',who,'eighti-tool-catalog-v1','stripe',false);
  raise exception 'missing terms accepted';
 exception when others then assert sqlerrm='product terms required'; end;
 select id into strict acc from billing.accounts where owner_ref='test-a' and owner_kind='organization' and unit='CREDITS';
 for s in select * from payment.product_plans loop
  foreach prov in array array['stripe','paypal'] loop
   n:=n+1;
   ck:=case when prov='stripe' then 'cs_live_ProductTest' else 'PRODUCTTEST' end||n;
   charge_id:='payment-'||n;
   r:=payment_api.product_checkout('test-a',who,s.plan,prov,true);
   m:=r->>'merchant'; ref:=(r->>'reference')::uuid;
   assert r->>'currency'='USD' and r->>'amount_minor'='500';
   assert r=payment_api.product_checkout('test-a',who,s.plan,prov,true);
   perform payment_api.product_bind('test-a',who,ref,ck);
   assert payment_api.product_lookup(prov,m,ck,'')->>'reference'=ref::text;
   assert payment_api.product_lookup(prov,'wrong',ck,'')='{}'::jsonb;
   assert payment_api.siren_self_lookup(prov,m,ck)='{}'::jsonb;
   assert payment_api.product_wallet('test-a',who,s.plan)->>'pending'='true';
   if prov='stripe' then
    update payment.product_orders set accepted_at=clock_timestamp()-interval '6 hours' where reference=ref;
    assert payment_api.product_checkout('test-a',who,s.plan,'paypal',true)->>'pending_conflict'='true';
    assert payment_api.product_wallet('test-a',who,s.plan)->>'status'='pending';
    perform payment_api.product_expire(prov,m,ck,'expired','expire'||n);
    assert payment_api.product_lookup(prov,m,ck,'')='{}'::jsonb;
    r:=payment_api.product_checkout('test-a',who,s.plan,prov,true);
    ref:=(r->>'reference')::uuid; ck:=ck||'New';
    perform payment_api.product_bind('test-a',who,ref,ck);
   end if;
   begin
    perform payment_api.product_prepaid(prov,m,ref,ck,'cus_example',charge_id,'evt'||n,499,'USD','paid');
    raise exception 'wrong payment accepted';
   exception when others then assert sqlerrm='invalid product receipt'; end;
   assert payment_api.product_prepaid(prov,m,ref,ck,'cus_example',charge_id,'evt'||n,500,'USD','paid')->>'result'='accepted';
   assert payment_api.product_prepaid(prov,m,ref,ck,'cus_example',charge_id,'evt'||n,500,'USD','paid')->>'result'='replay';
   assert payment_api.product_prepaid(prov,m,ref,ck,'cus_example',charge_id,'extra'||n,500,'USD','paid')->>'result'='replay';
   assert payment_api.product_lookup(prov,m,'',charge_id)->>'reference'=ref::text;
   assert payment_api.product_access('test-b',s.service_ref)->>'enrolled'='false';
   assert payment_api.product_wallet('test-a',who,s.plan)->>'status'='active';
   assert payment_api.product_prepaid(prov,m,ref,ck,'',charge_id,'refund:one'||n,100,'USD','refunded')->>'result'='accepted';
   assert payment_api.product_prepaid(prov,m,ref,ck,'',charge_id,'refund:one'||n,100,'USD','refunded')->>'result'='replay';
   begin
    perform payment_api.product_prepaid(prov,m,ref,ck,'',charge_id,'refund:one'||n,101,'USD','refunded');
    raise exception 'refund amount changed';
   exception when others then assert sqlerrm='product event conflict'; end;
   if prov='stripe' then
    assert payment_api.product_wallet('test-a',who,s.plan)->>'balance_minor'='400';
    perform payment_api.product_prepaid(prov,m,ref,ck,'',charge_id,'refund:two'||n,400,'USD','refunded');
    assert payment_api.product_wallet('test-a',who,s.plan)->>'status'='exhausted';
    if s.meter='instance_runtime' then
     perform payment_api.billing_usage_record('exhausted',s.service_ref,acc,s.meter,60,clock_timestamp()-interval '1 minute',clock_timestamp(),repeat('c',64),'platform_gateway');
     assert (select settled_at is not null from billing.usage_events where event_id='exhausted');
     assert (select unbilled_units=60 from payment.product_debits where event_id='usage:exhausted');
    else
    begin
     perform payment.product_debit('test-a',s.service_ref,'empty'||n,1,clock_timestamp());
     raise exception 'overspend accepted';
    exception when others then assert sqlerrm='prepaid balance exhausted'; end;
    end if;
   end if;
  end loop;
  ts:=clock_timestamp();
  if s.meter='instance_runtime' then
   for i in 1..60 loop
    ev:='ledger-'||i;
    perform payment_api.billing_usage_record(ev,s.service_ref,acc,s.meter,60,ts-interval '1 minute',ts,repeat('b',64),'platform_gateway');
    perform payment_api.billing_usage_record(ev,s.service_ref,acc,s.meter,60,ts-interval '1 minute',ts,repeat('b',64),'platform_gateway');
    insert into billing.usage_events select * from billing.usage_events where event_id=ev on conflict do nothing;
   end loop;
   assert (select count(*) from billing.usage_events where event_id like 'ledger-%' and settled_at is not null)=60;
   assert (select settled_at is null from billing.usage_events where event_id='initial-test-a');
  else
   assert payment.product_debit('test-a',s.service_ref,'call'||n,1,ts);
   assert payment.product_debit('test-a',s.service_ref,'call'||n,1,ts);
  end if;
  a:=payment_api.product_wallet('test-a',who,s.plan);
  assert a->>'balance_minor'='399';
  if s.meter='instance_runtime' then
   assert payment.product_debit('test-a',s.service_ref,'partial',399*3600+10,ts);
   assert (select unbilled_units=10 from payment.product_debits where event_id='partial');
   assert payment_api.product_wallet('test-a',who,s.plan)->>'status'='exhausted';
  end if;
 end loop;
end $$;
rollback;
