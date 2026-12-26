\set ON_ERROR_STOP on
begin isolation level serializable;
set local role re8ch_billing_owner;
set local search_path=pg_catalog,pg_temp;
set local lock_timeout='3s';
set local statement_timeout='20s';
create table billing.root_cost_receipts(
 starts timestamptz primary key,digest text not null unique,evidence text not null unique,
 cny numeric not null check(cny>=0),rate numeric not null check(rate>0),
 exact_credits numeric not null check(exact_credits=cny*rate),atoms bigint not null check(atoms>=0),
 transfer_id uuid unique references billing.gnc_transfer_refs(transfer_id),posted timestamptz not null,
 check((atoms=0)=(transfer_id is null)));
revoke all on billing.root_cost_receipts from public,anon,authenticated,service_role,payment_app_ro,payment_app_rw,dbrole_readwrite,dbrole_readonly,dbrole_offline,dbrole_admin;
alter table billing.root_cost_receipts enable row level security;
create temp table approved_root(starts timestamptz primary key,digest text) on commit drop;
insert into approved_root values
 ('2026-12-11 16:00Z','fd937f0bd60fb3e38cfd839570ccecb6566c7112cacf82e13cb38089df690ca8'),
 ('2026-12-12 16:00Z','d48e23c0c5cc1ad93f5596d7e3cd647ed0b70891e9043f7e3b371ff225df159b'),
 ('2026-12-24 16:00Z','e29f696423e784acd414c13fbf5ae146c13eec337b925a2a6a368ed644431e2e');
do $grant$
declare issuer uuid; payer uuid; leg uuid; opening bigint;
begin
 perform pg_advisory_xact_lock(hashtextextended('biziops-gnucash-book',0));
 select id into strict issuer from billing.accounts where owner_kind='system' and owner_ref='issuance' and unit='CREDITS';
 select id into strict payer from billing.accounts where owner_kind='organization' and owner_ref='re8ch' and unit='CREDITS';
 opening:=billing.gnc_balance(issuer);
 if billing.gnc_balance(payer)<>98 then raise exception 'changed balance'; end if;
 leg:=billing.gnc_post('adjustment','re8ch:root-cost:grant:687',issuer,payer,20000);
 if billing.gnc_transfer_valid(leg) is not true or billing.gnc_balance(issuer) is distinct from opening-20000
 or billing.gnc_balance(payer) is distinct from 20098::bigint then raise exception 'invalid grant'; end if;
end $grant$;
\ir settle.sql
\ir settle.sql
do $$begin
 if (select count(*) from billing.root_cost_receipts)<>3 or (select sum(atoms) from billing.root_cost_receipts)<>8057
 then raise exception 'unexpected cohort'; end if;
end$$;
\if :{?apply}
\else
\set apply false
\endif
\if :apply
commit;
\else
rollback;
\endif
