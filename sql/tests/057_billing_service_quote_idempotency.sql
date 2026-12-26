begin transaction isolation level serializable;

do $$
declare v_actor uuid:='00000000-0000-4000-8000-000000000057';
  v_wallet uuid; v_issuance uuid; v_first jsonb; v_again jsonb;
  v_expires timestamptz:=now()+interval '10 minutes'; v_conflicted boolean:=false;
begin
  select (payment_api.billing_wallet_ensure('personal',v_actor::text)->>'id')::uuid into v_wallet;
  insert into billing.accounts(owner_kind,owner_ref) values('system','issuance')
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select id into v_issuance from billing.accounts where owner_kind='system' and owner_ref='issuance';
  perform billing.post_transfer('purchase','test:057:topup',v_issuance,v_wallet,100,true);
  perform payment_api.billing_service_register(v_actor,array['org-test'],'org-test',
    'org-test/idempotent','Idempotent','','service:idempotent','fixed');
  perform payment_api.billing_service_publish_price(v_actor,array['org-test'],
    'org-test/idempotent',10,'[]'::jsonb,'test:057:price',false);
  update billing.services set provider_healthy=true where service_ref='org-test/idempotent';
  v_first:=payment_api.billing_service_quote_reserve_idempotent(v_wallet,v_actor,array['org-test'],
    'org-test/idempotent',repeat('a',64),v_expires,'test:057:quote');
  v_again:=payment_api.billing_service_quote_reserve_idempotent(v_wallet,v_actor,array['org-test'],
    'org-test/idempotent',repeat('a',64),v_expires,'test:057:quote');
  if v_first->>'id'<>v_again->>'id' or billing.omni_balance(v_wallet)<>90
    or (select count(*) from billing.omni_transfer_refs
        where source_ref='quote-reserve:'||(v_first->>'id'))<>1 then
    raise exception 'quote replay reserved Credits more than once';
  end if;
  begin
    perform payment_api.billing_service_quote_reserve_idempotent(v_wallet,v_actor,array['org-test'],
      'org-test/idempotent',repeat('b',64),v_expires,'test:057:quote');
  exception when others then v_conflicted:=true;
  end;
  if not v_conflicted or billing.omni_balance(v_wallet)<>90 then
    raise exception 'changed quote replay was not rejected';
  end if;
  perform payment_api.billing_service_quote_finish_internal((v_first->>'id')::uuid,false);
  v_again:=payment_api.billing_service_quote_reserve_idempotent(v_wallet,v_actor,array['org-test'],
    'org-test/idempotent',repeat('a',64),v_expires,'test:057:quote');
  if v_again->>'id'<>v_first->>'id' or v_again->>'status'<>'released'
    or billing.omni_balance(v_wallet)<>100 then
    raise exception 'released quote replay created a new reserve';
  end if;
end $$;

rollback;
