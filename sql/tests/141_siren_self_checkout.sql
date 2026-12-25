begin;
set local timezone='UTC';
insert into billing.platform_fee_versions values(now(),0);
do $$
declare owner_account uuid; seller uuid:=gen_random_uuid(); rev text;
begin
 assert has_function_privilege('payment_pgrst','payment_api.siren_self_checkout(text,text,text,text,text)','execute');
 assert not has_function_privilege('payment_pgrst','payment_api.siren_self_prepaid(uuid,text,text,text,text,text,text,integer,text)','execute');
 assert not has_function_privilege('software_event_writer','payment_api.siren_self_bind(uuid,text,text,text)','execute');
 assert not has_function_privilege('software_event_writer','payment.software_access_claim(uuid,text,text,text,text,text,text)','execute');
 assert not has_table_privilege('payment_pgrst','payment.siren_self_orders','select');
 insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','siren-observer','CREDITS') on conflict do nothing;
 select id into strict owner_account from billing.accounts where owner_ref='siren-observer' and owner_kind='organization' and unit='CREDITS';
 foreach rev in array array['siren-monthly-v1','siren-usage-v1'] loop
   perform payment_api.bifurcate_model_register(seller,array['siren-observer'],owner_account,
    'siren-observer/observability.v1',rev,'software.siren.request','successful request',1,0,true);
 end loop;
 perform payment.configure_siren_paypal('23456789ABCDE','APP-EXAMPLE','6HY91155016619535','3YV8279634895790W');
 insert into bifurcate_metering.siren_merchants values('stripe','acct_1RiefVIKuwqUGLEp',true),('paypal','23456789ABCDE',true);
end $$;
do $$
declare
 actor_id uuid:=gen_random_uuid(); who text:='re8ch:user:'||actor_id;
 p text; rev text; org text; m text; cust text; ck text; sub_id text;
 r jsonb; ref uuid; t timestamptz; payment_result jsonb; q uuid;
begin
 foreach p in array array['stripe','paypal'] loop
  foreach rev in array array['siren-monthly-v1','siren-usage-v1'] loop
   org:='buyer-'||p||rev;
   begin
    perform payment_api.siren_self_checkout(org,who,p,rev,rev||'.1');
    raise exception 'foreign payer accepted';
   exception when insufficient_privilege then null; end;
   perform set_config('request.jwt.claims',jsonb_build_object('tenant_id',org,'identity_subject',who,'sub',actor_id)::text,true);
   begin
    perform payment_api.siren_self_checkout(org,who,p,rev,'other');
    raise exception 'invalid terms accepted';
   exception when raise_exception then assert sqlerrm='invalid Siren terms'; end;
   r:=payment_api.siren_self_checkout(org,who,p,rev,rev||'.1');
   assert r=payment_api.siren_self_checkout(org,who,p,rev,rev||'.1');
   assert r->>'currency'='USD';
   ref:=(r->>'reference')::uuid;
   m:=r->>'merchant';
   cust:=case when p='stripe' then 'cus_example' else '23456789ABCDF' end;
   sub_id:=case when p='stripe' then 'sub_example' else 'I-EXAMPLE' end;
   ck:=case when p='stripe' then 'cs_live_'||replace(ref::text,'-','')
     when rev='siren-monthly-v1' then sub_id else 'ORDER1234567' end;
   assert payment_api.siren_self_lookup(p,m,ck)='{}'::jsonb;
   perform payment_api.siren_self_bind(ref,org,who,ck);
   assert payment_api.siren_self_lookup(p,m,ck)->>'reference'=ref::text;
   assert payment_api.siren_self_lookup(p,'other',ck)='{}'::jsonb;
   begin
    perform payment_api.siren_self_bind(ref,org,who,ck||'A');
    raise exception 'changed binding';
   exception when raise_exception then assert sqlerrm='Siren checkout mismatch'; end;
   update payment.siren_self_orders set accepted_at=clock_timestamp()-interval '8 hours' where reference=ref;
   assert payment_api.siren_self_checkout(org,who,p,rev,rev||'.1')->>'checkout'=ck;
   assert payment_api.siren_self_checkout(org,who,case p when 'stripe' then 'paypal' else 'stripe' end,
     rev,rev||'.1')->>'pending_conflict'='true';
   begin
    perform payment_api.siren_self_expire(p,m,ck,'pending','premature');
    raise exception 'pending checkout released';
   exception when raise_exception then assert sqlerrm='invalid Siren expiry proof'; end;
   assert not exists(select from payment.siren_accounts where tenant=org);
   if rev='siren-monthly-v1' then
    assert r->>'amount_minor'='900';
    begin
     perform payment_api.software_access_claim(ref,p,m,cust,r->>'provider_plan',sub_id,ck||'X');
     raise exception 'bad checkout accepted';
    exception when raise_exception then assert sqlerrm='Siren subscription mismatch'; end;
    assert payment_api.software_access_claim(ref,p,m,cust,r->>'provider_plan',sub_id,ck)->>'result'='accepted';
    assert payment_api.software_access_claim(ref,p,m,cust,r->>'provider_plan',sub_id,ck)->>'result'='replay';
    assert not exists(select from payment.siren_usage_consents where tenant=org);
    t:=clock_timestamp();
    for i in 1..2 loop
      perform payment_api.software_access_event(p,m,sub_id,'evt_paid','paid','ch_example',t,t+interval '29 days',900,'USD');
    end loop;
   else
    assert r->>'amount_minor'='500';
    begin
     perform payment_api.siren_self_prepaid(ref,p,m,cust,ck,'pi_'||p,'evt_topup',499,'USD');
     raise exception 'bad amount accepted';
    exception when no_data_found then null; end;
    for i in 1..2 loop
     payment_result:=payment_api.siren_self_prepaid(ref,p,m,cust,ck,'pi_'||p,'evt_topup',500,'USD');
     assert payment_result->>'result'=(case when i=1 then 'accepted' else 'replay' end);
    end loop;
    assert (select balance_minor=500 from payment.siren_accounts where tenant=org);
   end if;
   begin
    perform payment_api.siren_self_checkout(org,who,p,rev,rev||'.1');
    raise exception 'duplicate order accepted';
   exception when raise_exception then assert sqlerrm='Siren already enrolled'; end;
   select quota_id into strict q from payment.siren_usage_consents where tenant=org;
   assert payment_api.siren_self_lookup(p,m,ck)->>'reference'=ref::text;
  end loop;
 end loop;
end $$;
do $$
declare a payment.siren_accounts; proof jsonb; t timestamptz;
begin
 for a in select * from payment.siren_accounts where signed_contract like 'siren-self:%' loop
  proof:=payment_api.siren_consumer_quota(split_part(a.payer,':',3)::uuid,array[a.tenant],a.tenant,a.revision)->'proof';
  assert payment_api.software_quota_state(a.tenant,a.payer,a.revision,proof,null)->>'allowed'='true';
  if a.revision='siren-usage-v1' then
   perform payment_api.siren_wallet_event(a.provider,a.merchant,'evt_refund',
    jsonb_build_object('charge','pi_'||a.provider,'currency','USD','kind','refunded','amount_minor',500));
  else
   select starts into strict t from payment.siren_windows where agreement=a.agreement;
   perform payment_api.software_access_event(a.provider,a.merchant,case when a.provider='stripe' then 'sub_example' else 'I-EXAMPLE' end,
     'evt_refund','refunded','ch_example',t,t+interval '1 day',900,'USD');
  end if;
  assert payment_api.software_quota_state(a.tenant,a.payer,a.revision,proof,null)->>'allowed'='false';
 end loop;
end $$;
do $$
declare
 who text:='re8ch:user:'||gen_random_uuid(); org text:='renew-example';
 rev text:='siren-monthly-v1'; r jsonb; m text; ck text:='cs_live_expired'; ref uuid;
begin
 perform set_config('request.jwt.claims',jsonb_build_object('tenant_id',org,'identity_subject',who,'sub',split_part(who,':',3))::text,true);
 r:=payment_api.siren_self_checkout(org,who,'stripe',rev,rev||'.1');
 ref:=(r->>'reference')::uuid; m:=r->>'merchant';
 perform payment_api.siren_self_bind(ref,org,who,ck);
 assert payment_api.siren_self_expire('stripe',m,ck,'expired','expiry_1')->>'result'='accepted';
 assert payment_api.siren_self_expire('stripe',m,ck,'expired','expiry_1')->>'result'='replay';
 assert payment_api.siren_self_lookup('stripe',m,ck)='{}'::jsonb;
 begin
   perform payment_api.software_access_claim(ref,'stripe',m,'cus_old',r->>'provider_plan','sub_old',ck);
   raise exception 'expired checkout accepted';
 exception when raise_exception then assert sqlerrm='Siren subscription mismatch'; end;
 r:=payment_api.siren_self_checkout(org,who,'paypal',rev,rev||'.1');
 assert r->>'reference'<>ref::text and r->>'provider'='paypal';
end $$;
rollback;
