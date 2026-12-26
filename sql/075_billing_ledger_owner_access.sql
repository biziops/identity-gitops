-- Target re8ch_billing. Extension objects retain their extension owner; only
-- the Billing SECURITY DEFINER owner receives the ledger operations it uses.
begin;
grant usage on schema omni_ledger to re8ch_billing_owner;
grant select on omni_ledger.ledgers, omni_ledger.accounts,
  omni_ledger.transfers, omni_ledger.account_balances to re8ch_billing_owner;
grant insert on omni_ledger.accounts, omni_ledger.transfers to re8ch_billing_owner;
set local role re8ch_billing_owner;
do $$ begin
  if payment_api.billing_ready()->>'ok' is distinct from 'true' then
    raise exception 'billing ledger readiness failed';
  end if;
end $$;
reset role;
commit;
