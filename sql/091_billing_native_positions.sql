-- Keep the existing read-only projection name, owner and grants. The previous
-- set-returning function computed every balance before applying owner filters.
begin;
set local lock_timeout='3s';
create or replace view billing.identity_wallet_positions as
select a.id,a.owner_kind,a.owner_ref,a.unit,
 (select coalesce(-sum(s.quantity_num::numeric*(power(10,u.minor_scale)::bigint/s.quantity_denom)),0)::bigint::text
  from billing.gnc_accounts m join billing.credit_units u on u.unit=a.unit
  left join gnucash.splits s on s.account_guid=m.account_guid
  where m.billing_account_id=a.id) as balance
from billing.accounts a where a.owner_kind in ('personal','organization');

-- Validate every row inside the transaction. No balances leave the server.
do $$begin
 if exists(
   (select * from billing.identity_wallet_positions except all select * from billing.identity_wallet_projection())
   union all
   (select * from billing.identity_wallet_projection() except all select * from billing.identity_wallet_positions)
 ) then raise exception 'native wallet projection mismatch'; end if;
end$$;
drop function billing.identity_wallet_projection();
commit;
