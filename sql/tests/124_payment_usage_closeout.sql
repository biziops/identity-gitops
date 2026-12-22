-- Disposable postgres/billing.sql + migrations 124 and 126.
begin isolation level serializable;
set local timezone='UTC';
insert into billing.platform_fee_versions values(now(),0);
do $$
declare buyer uuid:=gen_random_uuid(); seller uuid:=gen_random_uuid(); wallet uuid; supplier uuid;
 model uuid; quota uuid; measurement uuid; result jsonb; obligation uuid; rev text;
 start_at timestamptz; end_at timestamptz; calls int; tenant text;
begin
 if has_function_privilege('payment_app_rw','payment_api.close_software_usage(uuid)','execute') then raise exception 'payer access'; end if;
 insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','siren-observer','CREDITS') returning id into supplier;
 for i in 1..5 loop
  rev:=case when i<=2 then 'siren-monthly-v1' else 'siren-usage-v1' end;
  tenant:='buyer-'||i;
  calls:=(array[1101,1000,2000,1,2])[i];
  insert into billing.accounts(owner_kind,owner_ref,unit) values('organization',tenant,'CREDITS') returning id into wallet;
  model:=(payment_api.bifurcate_model_register(seller,array['siren-observer'],supplier,'siren-observer/observability.v1',
    rev,'catalog.siren.request','successful request',1,0,true)->>'id')::uuid;
  obligation:=gen_random_uuid();
  start_at:=date_trunc('month',now(),'UTC')+interval '1 month';
  end_at:=start_at+interval '1 month';
  quota:=(payment_api.bifurcate_quota_create(buyer,array[tenant],model,wallet,'siren',case when i<=2 then 3000 else 2000 end,
     start_at,end_at,true,0,'software-usage:'||obligation)->>'id')::uuid;
  begin
   insert into bifurcate_metering.software_usage_terms(quota_id,obligation,tenant,actor,model_id,resource_ref,merchant,provider,revision,consent_sha256,included,bundle_minor,ceiling_minor,period_start)
    values(quota,obligation,'wrong',buyer,model,'siren','group','stripe',rev,repeat('b',64),case when i<=2 then 1000 else 0 end,1,2000,start_at);
   raise exception 'wrong tenant admitted';
  exception when raise_exception then if sqlerrm<>'unapproved usage scope' then raise; end if; end;
  insert into bifurcate_metering.software_usage_terms(quota_id,obligation,tenant,actor,model_id,resource_ref,merchant,provider,revision,consent_sha256,included,bundle_minor,ceiling_minor,period_start)
   values(quota,obligation,tenant,buyer,model,'siren','group',case when i=3 then 'paypal' else 'stripe' end,rev,repeat('b',64),case when i<=2 then 1000 else 0 end,1,2000,start_at);
  -- Advance the isolated fixture clock by moving the quota window before inserting measurements.
  update bifurcate_metering.quotas set starts_at=start_at-interval '1 month', ends_at=start_at where id=quota;
  alter table bifurcate_metering.software_usage_terms disable trigger bind_usage_terms;
  update bifurcate_metering.software_usage_terms set period_start=start_at-interval '1 month',approved_at=start_at-interval '2 months' where quota_id=quota;
  alter table bifurcate_metering.software_usage_terms enable trigger bind_usage_terms;
  if not (payment_api.siren_software_quota(seller,array['siren-observer'],tenant,'re8ch:user:'||buyer,rev)->>'allowed')::boolean
   or (payment_api.siren_software_quota(seller,array['wrong'],tenant,'re8ch:user:'||buyer,rev)->>'allowed')::boolean
   or (payment_api.siren_software_quota(seller,array['siren-observer'],'other','re8ch:user:'||buyer,rev)->>'allowed')::boolean
   then raise exception 'access scope mismatch'; end if;
  assert payment_api.siren_consumer_quota(buyer,array[tenant],tenant,rev)='{"allowed":true}'::jsonb;
  assert payment_api.siren_consumer_quota(seller,array[tenant],tenant,rev)='{"allowed":false}'::jsonb;
  assert payment_api.siren_consumer_quota(buyer,array['other'],tenant,rev)='{"allowed":false}'::jsonb;
  assert payment_api.siren_consumer_quota(buyer,array[tenant],tenant,'other')='{"allowed":false}'::jsonb;
  assert payment_api.siren_consumer_quota(buyer,null,tenant,rev)='{"allowed":false}'::jsonb;
  update bifurcate_metering.quotas set consumed=capacity where id=quota;
  assert payment_api.siren_consumer_quota(buyer,array[tenant],tenant,rev)='{"allowed":false}'::jsonb;
  update bifurcate_metering.quotas set consumed=0 where id=quota;
  update bifurcate_metering.quotas set starts_at=start_at-interval '2 months' where id=quota;
  alter table bifurcate_metering.software_usage_terms disable trigger bind_usage_terms;
  update bifurcate_metering.software_usage_terms set period_start=start_at-interval '2 months',approved_at=start_at-interval '3 months' where quota_id=quota;
  alter table bifurcate_metering.software_usage_terms enable trigger bind_usage_terms;
  measurement:=(payment_api.bifurcate_measurement_record(buyer,array[tenant],quota,'request-batch',calls,
    start_at-interval '2 months',start_at-interval '1 month',repeat('a',64))->>'id')::uuid;
  perform payment_api.bifurcate_measurement_settle(buyer,array[tenant],measurement);
  update bifurcate_metering.quotas set ends_at=start_at-interval '1 month' where id=quota;
  assert payment_api.siren_consumer_quota(buyer,array[tenant],tenant,rev)='{"allowed":false}'::jsonb;
  perform payment_api.bifurcate_quota_close(buyer,array[tenant],quota);
  if i=5 then
   update bifurcate_metering.software_usage_terms set revoked_at=now() where quota_id=quota;
   begin perform payment_api.close_software_usage(quota); raise exception 'revoked admitted';
   exception when raise_exception then if sqlerrm<>'revoked usage terms' then raise; end if; end;
   continue;
  end if;
  if i=1 then
   update bifurcate_metering.quotas set budget_atoms=1,committed_atoms=1,settled_atoms=1 where id=quota;
   begin perform payment_api.close_software_usage(quota); raise exception 'Credit charge admitted';
   exception when raise_exception then if sqlerrm<>'quota cannot be collected' then raise; end if; end;
   update bifurcate_metering.quotas set budget_atoms=0,committed_atoms=0,settled_atoms=0 where id=quota;
  end if;
  result:=payment_api.close_software_usage(quota);
  if (result->>'amount_minor')::int is distinct from (array[101,0,2000,1])[i] or result is distinct from payment_api.close_software_usage(quota)
   then raise exception 'incorrect statement %',result; end if;
  if i in (1,3) and not exists(
    select from bifurcate_metering.siren_sandbox_export b where b.id=obligation and b.amount_minor=(result->>'amount_minor')::int
    and b.payer='re8ch:user:'||buyer::text and b.mode='usage' and b.revision=rev
    and b.provider=case when i=3 then 'paypal' else 'stripe' end
  ) then raise exception 'checkout mismatch'; end if;
 end loop;
 if (select count(*) from bifurcate_metering.siren_sandbox_export)<>2 then raise exception 'wrong order count';end if;
end $$;
commit;
