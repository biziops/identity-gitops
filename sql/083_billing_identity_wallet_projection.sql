-- A read-only cross-database projection; native GnuCash remains the authority.
begin;
do $$ begin
 if not exists(select 1 from pg_roles where rolname='biziops_identity_billing_reader') then
  create role biziops_identity_billing_reader nologin noinherit;
 end if;
end $$;
create function billing.identity_wallet_projection()
returns table(id uuid,owner_kind text,owner_ref text,unit text,balance text)
language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select a.id,a.owner_kind,a.owner_ref,a.unit,billing.gnc_balance(a.id)::text
 from billing.accounts a where a.owner_kind in ('personal','organization')
$$;
alter function billing.identity_wallet_projection() owner to re8ch_billing_owner;
revoke all on function billing.identity_wallet_projection() from public;
create view billing.identity_wallet_positions as select * from billing.identity_wallet_projection();
alter view billing.identity_wallet_positions owner to re8ch_billing_owner;
revoke all on billing.identity_wallet_positions from public;
grant usage on schema billing to biziops_identity_billing_reader;
grant execute on function billing.identity_wallet_projection() to biziops_identity_billing_reader;
grant select on billing.identity_wallet_positions to biziops_identity_billing_reader;
commit;
