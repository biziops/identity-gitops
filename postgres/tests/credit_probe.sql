-- Before the normal fixtures, in the disposable test database only.
insert into billing.accounts(owner_kind,owner_ref,unit)
values ('system','issuance','CREDITS'),('organization','admin','CREDITS');
\set run_id 11111111-1111-4111-8111-111111111111
\ir ../../operations/live/credit_probe.sql
\ir ../../operations/live/credit_probe.sql
\set run_id 22222222-2222-4222-8222-222222222222
\set action grant
\ir ../../operations/live/credit_probe.sql
\ir ../../operations/live/credit_probe.sql
do $$begin
 if (select billing.gnc_balance(id) from billing.accounts where owner_ref='admin') is distinct from 10::bigint
 then raise exception 'incorrect grant balance'; end if;
end$$;
\set action reverse
\ir ../../operations/live/credit_probe.sql
\ir ../../operations/live/credit_probe.sql
\set action grant
\ir ../../operations/live/credit_probe.sql
do $$begin
 if (select count(*) from gnucash.splits)<>8 or exists(select from billing.accounts where billing.gnc_balance(id)<>0)
 then raise exception 'unexpected duplicate or balance'; end if;
end$$;
