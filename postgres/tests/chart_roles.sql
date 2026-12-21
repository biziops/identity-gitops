-- Migration 118: production chart rebuilt from the template, accounts mounted by role.
\set ON_ERROR_STOP 1
do $$
declare n integer; acct uuid; mounted text;
begin
 -- Balances unchanged.
 select count(*) into n from pre118 p where billing.gnc_balance(p.id) is distinct from p.balance;
 if n>0 then raise exception '% balances changed',n; end if;
 if (select count(*) from gnucash.splits)<>(select splits from pre118_counts) then raise exception 'split count changed'; end if;
 -- Every live chart code is a template code and every template code is in the chart.
 if exists(select code from billing.gnc_chart where code not like 'retired.%' except select code from billing.gnc_roles)
  or exists(select code from billing.gnc_roles except select code from billing.gnc_chart) then
  raise exception 'chart and template differ';
 end if;
 -- Names, types and parents follow the template.
 if exists(select from billing.gnc_roles g join billing.gnc_chart c on c.code=g.code join gnucash.accounts a on a.guid=c.account_guid
   left join billing.gnc_chart p on p.code=g.parent
   where a.name<>g.name or a.account_type<>g.type or a.hidden<>0
      or a.parent_guid is distinct from coalesce(p.account_guid,(select root_guid from billing.gnc_book_control))) then
  raise exception 'chart account does not match the template';
 end if;
 -- Every mapped billing account sits under its role.
 if exists(select from billing.gnc_accounts m join gnucash.accounts a on a.guid=m.account_guid
   join billing.gnc_roles g on g.role=billing.gnc_account_role(m.billing_account_id)
   join billing.gnc_chart c on c.code=g.code
   where a.parent_guid<>c.account_guid or a.code<>g.code||'.'||m.billing_account_id or a.account_type<>g.type) then
  raise exception 'a billing account is not mounted under its role';
 end if;
 if not exists(select from billing.gnc_accounts m join billing.accounts b on b.id=m.billing_account_id
   join gnucash.accounts a on a.guid=m.account_guid where b.owner_ref='issuance' and a.code like '3200.%') then
  raise exception 'issuance is not under 3200 Credit issuance';
 end if;
 -- Hidden (retired) accounts never carry splits.
 if exists(select from gnucash.splits s join gnucash.accounts a on a.guid=s.account_guid where a.hidden=1) then
  raise exception 'a retired account carries splits';
 end if;
 -- New accounts mount by role.
 insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','chart-roles-test','CREDITS') returning id into acct;
 perform billing.ensure_gnc_account(acct);
 select a.code into mounted from billing.gnc_accounts m join gnucash.accounts a on a.guid=m.account_guid where m.billing_account_id=acct;
 if mounted<>'2110.'||acct then raise exception 'new wallet mounted at %',mounted; end if;
 insert into billing.accounts(owner_kind,owner_ref,unit) values('system','funds-pool:'||gen_random_uuid(),'CREDITS') returning id into acct;
 perform billing.ensure_gnc_account(acct);
 select a.code into mounted from billing.gnc_accounts m join gnucash.accounts a on a.guid=m.account_guid where m.billing_account_id=acct;
 if mounted<>'2140.'||acct then raise exception 'new pool account mounted at %',mounted; end if;
 -- An unknown account kind has no role and is refused.
 begin
  insert into billing.accounts(owner_kind,owner_ref,unit) values('system','mystery','CREDITS');
  raise exception 'unmapped account mounted';
 exception when check_violation then null; end;
end $$;
drop table pre118, pre118_counts;
\echo chart roles ok
