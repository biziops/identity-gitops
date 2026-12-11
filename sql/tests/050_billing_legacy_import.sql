begin;
do $$
declare v_issuance uuid:='11111111-1111-4111-8111-111111111111';
  v_wallet uuid:='22222222-2222-4222-8222-222222222222';
  v_revenue uuid:='33333333-3333-4333-8333-333333333333';
  v_purchase uuid:='44444444-4444-4444-8444-444444444444';
  v_spend uuid:='55555555-5555-4555-8555-555555555555';
  v_tamper uuid:='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_tx uuid; v_result jsonb; v_hash1 bytea; v_hash2 bytea; v_tamper_hash bytea;
  v_historical_at timestamptz:='2024-04-05 06:07:08+00';
begin
  perform billing.map_legacy_wallet('identity',v_issuance,'system','issuance',-100);
  perform billing.map_legacy_wallet('identity',v_wallet,'personal',
    '00000000-0000-0000-0000-000000000001',70);
  perform billing.map_legacy_wallet('identity',v_revenue,'system','revenue',30);
  v_hash1:=public.digest('re8ch.credits.v1|'||v_purchase::text||'|topup|order-1|'||
    v_issuance::text||'|'||v_wallet::text||'|100|','sha256');
  v_hash2:=public.digest('re8ch.credits.v1|'||v_spend::text||'|spend|quote-1|'||
    v_wallet::text||'|'||v_revenue::text||'|30|'||encode(v_hash1,'hex'),'sha256');
  v_tx:=billing.import_legacy_transfer('identity',v_purchase,'topup','order-1',v_issuance,v_wallet,
    100,1,null,v_hash1,null,v_historical_at);
  if billing.import_legacy_transfer('identity',v_purchase,'topup','order-1',v_issuance,v_wallet,
    100,1,null,v_hash1,null,v_historical_at)<>v_tx then
    raise exception 'legacy replay created duplicate transaction'; end if;
  if (select created_at from billing.transactions where id=v_tx)<>v_historical_at then
    raise exception 'legacy transaction timestamp lost'; end if;
  perform billing.import_legacy_transfer('identity',v_spend,'spend','quote-1',v_wallet,v_revenue,
    30,2,v_hash1,v_hash2,null,v_historical_at);
  v_result:=billing.verify_legacy_wallets('identity');
  if (v_result->>'owner_balance_mismatches')::bigint<>0
    or (v_result->>'transactions')::bigint<>2 then raise exception 'identity import mismatch'; end if;
  begin
    perform billing.import_legacy_transfer('identity',v_purchase,'topup','order-1',v_issuance,v_wallet,
      101,1,null,v_hash1,null,v_historical_at);
    raise exception 'changed legacy transaction accepted';
  exception when others then
    if sqlerrm='changed legacy transaction accepted' then raise; end if;
  end;
  v_tamper_hash:=public.digest('re8ch.credits.v1|'||v_tamper::text||'|spend|quote-2|'||
    v_wallet::text||'|'||v_revenue::text||'|1|','sha256');
  begin
    perform billing.import_legacy_transfer('identity',v_tamper,'spend','quote-2',v_wallet,v_revenue,
      1,3,null,v_tamper_hash,null,v_historical_at);
    raise exception 'broken legacy hash chain accepted';
  exception when others then
    if sqlerrm='broken legacy hash chain accepted' then raise; end if;
  end;
  begin
    perform billing.map_legacy_wallet('commerce','66666666-6666-4666-8666-666666666666',
      'personal','00000000-0000-0000-0000-000000000001',70);
    raise exception 'overlapping source wallet accepted';
  exception when others then
    if sqlerrm='overlapping source wallet accepted' then raise; end if;
  end;
  perform billing.map_legacy_wallet('commerce','77777777-7777-4777-8777-777777777777',
    'system','issuance',-25);
  perform billing.map_legacy_wallet('commerce','88888888-8888-4888-8888-888888888888',
    'personal','00000000-0000-0000-0000-000000000002',25);
  perform billing.import_legacy_transfer('commerce','99999999-9999-4999-8999-999999999999',
    'purchase','order:99999999-9999-4999-8999-999999999999','77777777-7777-4777-8777-777777777777',
    '88888888-8888-4888-8888-888888888888',25,null,null,null,null,v_historical_at);
  v_result:=billing.verify_legacy_wallets('commerce');
  if (v_result->>'owner_balance_mismatches')::bigint<>0
    or (v_result->>'transactions')::bigint<>1 then raise exception 'commerce import mismatch'; end if;
  if (select coalesce(sum(amount),0) from billing.entries)<>0 then
    raise exception 'imported journal unbalanced'; end if;
  begin
    update billing.legacy_transaction_map set payment_id=gen_random_uuid();
    raise exception 'legacy proof was mutable';
  exception when others then
    if sqlerrm='legacy proof was mutable' then raise; end if;
  end;
end $$;
rollback;
