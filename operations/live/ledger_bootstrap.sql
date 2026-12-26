-- Executed once by the local owner under SERIALIZABLE in ledger.py.
-- The unit is never enabled for API wallet registration or pool conversion.
do $$
begin
  if exists(select from billing.credit_units where unit='HOTCHECK')
    or exists(select from billing.funds_pool_accounts where unit='HOTCHECK')
    or exists(select from billing.credit_exchange_quotes where 'HOTCHECK' in (from_unit,to_unit))
    or exists(select from gnucash.commodities where namespace='BIZIOPS-CREDIT' and mnemonic='HOTCHECK')
    then raise exception 'reserved assurance unit already in use'; end if;
end $$;

create schema biziops_hot_ledger;
revoke all on schema biziops_hot_ledger from public;
create table biziops_hot_ledger.runs (
  consumer uuid primary key references billing.accounts(id),
  provider uuid not null unique references billing.accounts(id),
  started timestamptz not null default now(),
  finished timestamptz,
  compensated boolean not null default false,
  check(consumer<>provider)
);
create unique index single_open_run on biziops_hot_ledger.runs ((true)) where finished is null;

insert into billing.credit_units(unit, minor_scale, active) values ('HOTCHECK',0,false);
insert into billing.accounts(owner_kind,owner_ref,unit) values ('system','issuance','HOTCHECK');
alter table billing.funds_pool_accounts add constraint hotcheck_no_pool
  check(unit<>'HOTCHECK') not valid;
alter table billing.credit_exchange_quotes add constraint hotcheck_no_quote
  check('HOTCHECK' not in (from_unit,to_unit)) not valid;
alter table billing.credit_units add constraint hotcheck_internal_only
  check(unit<>'HOTCHECK' or not active) not valid;
