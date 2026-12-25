-- Invoked after the uncommitted 141 fixture. Both prepaid orders were fully
-- refunded, so signed-in buyers must be able to top up their existing wallets.
do $$
declare
 a payment.siren_accounts; w payment.siren_windows; r jsonb; req jsonb; k uuid; oid uuid;
 scan jsonb:='{"mode":"prepaid","contract":"","provider":"","amount_minor":0,"idempotency_key":""}';
 checked int:=0;
begin
 assert has_function_privilege('payment_pgrst','payment_api.siren_wallet_request(text,text,text,jsonb)','EXECUTE');
 assert not has_function_privilege('payment_pgrst','payment.siren_wallet_request(text,text,text,jsonb)','EXECUTE');
 assert not has_function_privilege('authenticated','payment_api.siren_wallet_request(text,text,text,jsonb)','EXECUTE');
 for a in select * from payment.siren_accounts where signed_contract like 'siren-self:%' loop
   perform set_config('request.jwt.claims',jsonb_build_object('tenant_id',a.tenant,'identity_subject',a.payer,
     'sub',split_part(a.payer,':',3))::text,true);
   begin
     perform payment_api.siren_wallet_request('other',a.payer,'status',scan);
     raise exception 'wrong tenant';
   exception when insufficient_privilege then null; end;
   begin
     perform payment_api.siren_wallet_request(a.tenant,'re8ch:user:'||gen_random_uuid(),'status',scan);
     raise exception 'wrong payer';
   exception when insufficient_privilege then null; end;
   r:=payment_api.siren_wallet_request(a.tenant,a.payer,'status',scan);
   if a.revision='siren-monthly-v1' then assert r='{"status":"none"}'::jsonb; continue; end if;
   checked:=checked+1;
   select * into strict w from payment.siren_windows where agreement=a.agreement;
   assert r=jsonb_build_object('status','active','provider',a.provider,'contract',w.obligation,
     'balance_minor',0,'currency','USD','pending_key','');
   k:=gen_random_uuid();
   req:=scan||jsonb_build_object('contract',w.obligation,'provider',a.provider,'amount_minor',500,'idempotency_key',k);
   oid:=(payment_api.siren_wallet_request(a.tenant,a.payer,'topup',req)->>'order_id')::uuid;
   assert oid is not null;
   assert payment_api.siren_wallet_request(a.tenant,a.payer,'status',scan)->>'pending_key'=k::text;
   assert payment_api.siren_wallet_request(a.tenant,a.payer,'topup',req)->>'order_id'=oid::text;
   assert payment_api.siren_wallet_request(a.tenant,a.payer,'topup',
     req||jsonb_build_object('idempotency_key',gen_random_uuid()))->>'status'='reconciliation_required';
   assert (select count(*)=1 from payment.siren_wallet_orders where agreement=a.agreement and state='pending');
   update payment.siren_wallet_orders set created_at=clock_timestamp()-interval '6 hours' where order_id=oid;
   assert payment_api.siren_wallet_request(a.tenant,a.payer,'status',scan)='{"status":"reconciliation_required"}'::jsonb;
   update payment.siren_wallet_orders set state='failed' where order_id=oid;
   assert payment_api.siren_wallet_request(a.tenant,a.payer,'status',scan)->>'pending_key'='';
   req:=req||jsonb_build_object('idempotency_key',gen_random_uuid());
   oid:=(payment_api.siren_wallet_request(a.tenant,a.payer,'topup',req)->>'order_id')::uuid;
   r:=jsonb_build_object('order_id',oid,'provider_customer',a.provider_customer,
     'approval_id','topup_'||a.provider,'charge','charge_'||a.provider,'amount_minor',500,'currency','USD');
   perform payment_api.siren_wallet_event(a.provider,a.merchant,'second_approval',r||'{"kind":"approval"}');
   assert payment_api.siren_wallet_event(a.provider,a.merchant,'second_payment',r||'{"kind":"paid"}')->>'result'='accepted';
   assert payment_api.siren_wallet_event(a.provider,a.merchant,'second_payment',r||'{"kind":"paid"}')->>'result'='replay';
   r:=payment_api.siren_wallet_request(a.tenant,a.payer,'status',scan);
   assert r->>'balance_minor'='500' and r->>'pending_key'='';
   assert payment_api.software_quota_state(a.tenant,a.payer,a.revision,
     payment_api.siren_consumer_quota(split_part(a.payer,':',3)::uuid,array[a.tenant],a.tenant,a.revision)->'proof',null)->>'allowed'='true';
   update payment.siren_windows set starts=statement_timestamp()-interval '2 days',ends=statement_timestamp()-interval '1 day'
     where obligation=w.obligation;
   assert payment_api.siren_wallet_request(a.tenant,a.payer,'status',scan)='{"status":"reconciliation_required"}'::jsonb;
   update payment.siren_accounts set revoked_at=clock_timestamp() where agreement=a.agreement;
   assert payment_api.siren_wallet_request(a.tenant,a.payer,'status',scan)='{"status":"none"}'::jsonb;
 end loop;
 assert checked=2;
end $$;
rollback;
