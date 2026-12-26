begin;
do $$
declare v_actor uuid:='00000000-0000-0000-0000-000000000001';
  v_wallet jsonb; v_account uuid; v_issuance uuid; v_quote jsonb; v_first jsonb;
begin
  v_wallet:=payment_api.billing_wallet_ensure('organization','org-test');
  v_account:=(v_wallet->>'id')::uuid;
  if jsonb_array_length(payment_api.billing_wallets(v_actor,array['org-test'])->'wallets')<>1
    or jsonb_array_length(payment_api.billing_wallets(v_actor,array[]::text[])->'wallets')<>0 then
    raise exception 'organization wallet access mismatch';
  end if;
  begin
    perform payment_api.billing_wallet_history(v_account,v_actor,array[]::text[],50);
    raise exception 'ungranted history access accepted';
  exception when others then
    if sqlerrm='ungranted history access accepted' then raise; end if;
  end;
  perform payment_api.billing_publish_rate('CNY',1,1,'test-rate',now());
  perform payment_api.billing_publish_service_price('service-test',30,'test-price',now());
  insert into billing.accounts(owner_kind,owner_ref) values('system','issuance') on conflict do nothing;
  select id into v_issuance from billing.accounts where owner_kind='system' and owner_ref='issuance';
  perform billing.post_transfer('opening','org-test:opening',v_issuance,v_account,100,true);
  v_quote:=payment_api.billing_quote_create(v_account,v_actor,array['org-test'],
    'service-test','standard',repeat('a',64),null,now()+interval '1 hour',null,false);
  v_first:=payment_api.billing_quote_accept((v_quote->>'id')::uuid,v_actor,array['org-test']);
  if payment_api.billing_quote_accept((v_quote->>'id')::uuid,v_actor,array['org-test'])->>'transactionId'
      <>v_first->>'transactionId' then raise exception 'spend replay was not idempotent'; end if;
  if (select balance from billing.accounts where id=v_account)<>70 then
    raise exception 'service spend balance incorrect'; end if;
  if jsonb_array_length(payment_api.billing_wallet_history(v_account,v_actor,
    array['org-test'],50)->'entries')<>2 then raise exception 'history missing entries'; end if;
  begin
    perform payment_api.billing_quote_create(v_account,v_actor,array['org-test'],
      'service-test','custom',repeat('b',64),10,now()+interval '1 hour','adjustment',false);
    raise exception 'unapproved custom quote accepted';
  exception when others then
    if sqlerrm='unapproved custom quote accepted' then raise; end if;
  end;
  v_quote:=payment_api.billing_quote_create(v_account,v_actor,array['org-test'],
    'service-test','custom',repeat('b',64),1000,now()+interval '1 hour','adjustment',true);
  begin
    perform payment_api.billing_quote_accept((v_quote->>'id')::uuid,v_actor,array['org-test']);
    raise exception 'overspend accepted';
  exception when others then
    if sqlerrm='overspend accepted' then raise; end if;
  end;
  if (select coalesce(sum(amount),0) from billing.entries)<>0 or exists(
    select 1 from billing.accounts a where a.balance is distinct from
      (select coalesce(sum(e.amount),0) from billing.entries e where e.account_id=a.id)
  ) then raise exception 'unbalanced billing account'; end if;
end $$;
rollback;
