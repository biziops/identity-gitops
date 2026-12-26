-- Operator only. Default to an atomic pair. Explicit grant/reverse use the same ID.
-- Reuse the same run ID on retry. Never expose a wallet or amount parameter.
\set ON_ERROR_STOP on
\if :{?action}
\else
\set action pair
\endif
begin isolation level serializable;
set local lock_timeout='2s';
set local statement_timeout='8s';
set local search_path=pg_catalog,pg_temp;
select set_config('probe.action', :'action', true);
select set_config('probe.run_id', :'run_id'::uuid::text,true);
do $probe$
declare
  issuer uuid; wallet uuid; before_issuer bigint; before_wallet bigint;
  ref text:='credit-validation:'||current_setting('probe.run_id')||':admin:';
  op text:=current_setting('probe.action');
  delta bigint:=0;
  grant_id uuid; return_id uuid; old_count int;
begin
  if not ((current_user='installer' and current_database()='probe_test') or
     (current_user='re8ch_billing_owner' and current_database()='re8ch_billing')) then
    raise exception 'unexpected operator or database';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('biziops-gnucash-book',0));
  select id into strict issuer from billing.accounts where owner_kind='system' and owner_ref='issuance' and unit='CREDITS';
  select id into strict wallet from billing.accounts where owner_kind='organization' and owner_ref='admin' and unit='CREDITS';
  select count(*) into old_count from billing.gnc_transfer_refs where source_ref in (ref||'grant',ref||'reverse');
  if op not in ('grant','reverse','pair') or
     (op='pair' and old_count=1) or (op='reverse' and old_count=0) then
    raise exception 'invalid operation or missing grant';
  end if;
  if old_count>0 and not exists(select from billing.gnc_transfer_refs
      where source_ref=ref||'grant' and kind='adjustment' and amount=10
        and debit_billing_account_id=issuer and credit_billing_account_id=wallet
        and billing.gnc_transfer_valid(transfer_id)) then
    raise exception 'invalid original grant';
  end if;
  before_issuer:=billing.gnc_balance(issuer);
  before_wallet:=billing.gnc_balance(wallet);
  grant_id:=billing.gnc_post('adjustment',ref||'grant',issuer,wallet,10);
  if old_count=0 then delta:=10; end if;
  if billing.gnc_balance(wallet) is distinct from before_wallet+delta then
    raise exception 'grant not reflected';
  end if;
  if op<>'grant' then
    return_id:=billing.gnc_post('adjustment',ref||'reverse',wallet,issuer,10);
    if old_count<2 then delta:=delta-10; end if;
    if billing.gnc_transfer_valid(return_id) is not true then raise exception 'invalid reversal'; end if;
  end if;
  if billing.gnc_transfer_valid(grant_id) is not true
    or billing.gnc_balance(wallet) is distinct from before_wallet+delta
    or billing.gnc_balance(issuer) is distinct from before_issuer-delta then
    raise exception 'adjustments did not reconcile';
  end if;
  raise notice 'verified non-cash %, admin delta=%',op,delta;
end $probe$;
commit;
