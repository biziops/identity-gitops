-- Preserve every source transfer/ID and unit; switch one transactional authority.
begin transaction isolation level serializable;
select pg_advisory_xact_lock(hashtextextended('biziops-gnucash-book',0));
lock table billing.accounts,billing.credit_units,billing.omni_transfer_refs in access exclusive mode;
set local timezone='UTC';
do $$ declare fingerprint text;backup billing.gnc_migration_backup;begin
 if current_database()='re8ch_billing' then
  select * into strict backup from billing.gnc_migration_backup where singleton;
  select encode(sha256(convert_to(jsonb_build_object('accounts',(select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]'::jsonb) from billing.accounts a),'units',(select coalesce(jsonb_agg(to_jsonb(u) order by unit),'[]'::jsonb) from billing.credit_units u),'sources',(select coalesce(jsonb_agg(to_jsonb(r) order by source_ref),'[]'::jsonb) from billing.omni_transfer_refs r))::text,'UTF8')),'hex') into fingerprint;
  if backup.ledger_hash<>fingerprint or not backup.restored_and_reconciled or not backup.native_engine_checked
   or backup.cutover_sql_sha is distinct from current_setting('biziops.migration_sha',true)
   or backup.prepared_sql_sha is distinct from (select sha256 from billing.schema_revisions where name='081_billing_gnucash_schema.sql') then
   raise exception 'verified backup does not cover this exact ledger and migration';end if;
 end if;
end $$;
-- Freeze the imported baseline for per-account and per-source reconciliation.
create temporary table gnc_before_balances on commit drop as select id,billing.omni_balance(id) balance from billing.accounts;
create schema billing_legacy;
revoke all on schema billing_legacy from public;
create table billing_legacy.gnc_cutover_evidence(
 singleton boolean primary key check(singleton),source_count bigint not null,source_atoms numeric not null,
 imported_count bigint not null,account_count bigint not null,balance_mismatches bigint not null,
 cutover_at timestamptz not null default now()
);
-- Register true production units, never the template's synthetic units/quotes.
do $$ declare a record;r billing.omni_transfer_refs;commodity text;denominator bigint;guid text;posting_number bigint;
begin
 for a in select unit from billing.credit_units order by unit loop perform billing.gnc_unit_ensure(a.unit);end loop;
 for a in select id from billing.accounts order by id loop perform billing.ensure_gnc_account(a.id);end loop;
 for r in select * from billing.omni_transfer_refs order by created_at,source_ref loop
  select u.commodity_guid,c.fraction into strict commodity,denominator from billing.accounts acct join billing.gnc_units u on u.unit=acct.unit join gnucash.commodities c on c.guid=u.commodity_guid where acct.id=r.debit_billing_account_id;
  posting_number:=nextval('billing.gnc_post_sequence');guid:=lpad(to_hex(posting_number),32,'0');
  insert into gnucash.transactions(guid,currency_guid,num,post_date,enter_date,description)
   values(guid,commodity,lpad(posting_number::text,20,'0')||':'||r.kind,r.created_at at time zone 'UTC',r.created_at at time zone 'UTC',left(r.source_ref,2048));
  insert into gnucash.splits(guid,tx_guid,account_guid,memo,action,reconcile_state,value_num,value_denom,quantity_num,quantity_denom)
   values(billing.gnc_guid(),guid,(select account_guid from billing.gnc_accounts where billing_account_id=r.debit_billing_account_id),left(r.source_ref,2048),lpad(posting_number::text,20,'0'),'n',r.amount,denominator,r.amount,denominator),
    (billing.gnc_guid(),guid,(select account_guid from billing.gnc_accounts where billing_account_id=r.credit_billing_account_id),left(r.source_ref,2048),lpad(posting_number::text,20,'0'),'n',-r.amount,denominator,-r.amount,denominator);
  insert into gnucash.slots(obj_guid,name,slot_type,string_val) values(guid,'biziops:source-ref',4,r.source_ref),(guid,'biziops:transfer-id',4,r.transfer_id::text),
   (guid,'notes',4,jsonb_build_object('posting_kind',r.kind,'source_ref_sha256',encode(sha256(convert_to(r.source_ref,'UTF8')),'hex'),'migration','preserved historical source; no synthetic valuation')::text);
  insert into billing.gnc_transfer_refs values(r.source_ref,r.kind,r.transfer_id,guid,r.debit_billing_account_id,r.credit_billing_account_id,r.amount,r.created_at);
 end loop;
 if exists(select 1 from gnc_before_balances b where b.balance<>billing.gnc_balance(b.id)) then raise exception 'per-account historical migration mismatch';end if;
 if exists(select source_ref,kind,transfer_id,debit_billing_account_id,credit_billing_account_id,amount,created_at from billing.omni_transfer_refs except select source_ref,kind,transfer_id,debit_billing_account_id,credit_billing_account_id,amount,created_at from billing.gnc_transfer_refs) then raise exception 'historical source migration mismatch';end if;
 insert into billing_legacy.gnc_cutover_evidence(singleton,source_count,source_atoms,imported_count,account_count,balance_mismatches)
 select true,(select count(*) from billing.omni_transfer_refs),(select coalesce(sum(amount),0) from billing.omni_transfer_refs),(select count(*) from billing.gnc_transfer_refs),(select count(*) from billing.accounts),0;
end $$;

-- Keep the existing API signatures/authorization; rewrite internal ledger calls.
do $$ declare r record;definition text;body text;
begin
 for r in select p.oid,p.proname,p.prosrc,p.provolatile,l.lanname,n.nspname from pg_proc p join pg_namespace n on n.oid=p.pronamespace join pg_language l on l.oid=p.prolang
  where n.nspname in ('billing','payment_api') and p.prosrc~'(billing\.(omni_|ensure_omni)|omni_ledger\.)'
   and p.proname not in ('omni_post','omni_balance','ensure_omni_account','guard_account_identity','billing_ready','credit_unit_register','credit_reconcile','funds_pool_read') loop
  definition:=pg_get_functiondef(r.oid);
  definition:=replace(replace(replace(replace(definition,'billing.omni_post','billing.gnc_post'),'billing.omni_balance','billing.gnc_balance'),'billing.ensure_omni_account','billing.ensure_gnc_account'),'billing.omni_transfer_refs','billing.gnc_transfer_refs');
  definition:=replace(definition,'''omni_ledger'',','''gnucash'',');
  -- Take the sole book fence before domain/account row locks in mutating RPCs.
  if r.lanname='plpgsql' and r.provolatile='v' and r.proname!~'(read|reconcile|history|ready|can_consume)$' then
   body:=r.prosrc;body:=regexp_replace(body,'\mbegin\M','begin perform pg_advisory_xact_lock(hashtextextended(''biziops-gnucash-book'',0));','i');
   body:=replace(replace(replace(replace(body,'billing.omni_post','billing.gnc_post'),'billing.omni_balance','billing.gnc_balance'),'billing.ensure_omni_account','billing.ensure_gnc_account'),'billing.omni_transfer_refs','billing.gnc_transfer_refs');
   definition:=replace(definition,replace(replace(replace(replace(r.prosrc,'billing.omni_post','billing.gnc_post'),'billing.omni_balance','billing.gnc_balance'),'billing.ensure_omni_account','billing.ensure_gnc_account'),'billing.omni_transfer_refs','billing.gnc_transfer_refs'),body);
  end if;
  execute definition;
 end loop;
end $$;
create or replace function payment_api.credit_unit_register(p_unit text,p_minor_scale integer)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=billing,gnucash,pg_catalog,pg_temp as $$
declare old billing.credit_units;
begin
 perform pg_advisory_xact_lock(hashtextextended('biziops-gnucash-book',0));
 select * into old from billing.credit_units where unit=p_unit;
 if found then
  if old.minor_scale<>p_minor_scale then raise exception 'unit scale is immutable' using errcode='23505';end if;
  return to_jsonb(old);
 end if;
 insert into billing.credit_units(unit,minor_scale) values(p_unit,p_minor_scale) returning * into old;
 perform billing.gnc_unit_ensure(p_unit);return to_jsonb(old);
end $$;
create or replace function billing.guard_account_identity() returns trigger language plpgsql set search_path=billing,pg_catalog,pg_temp as $$
begin
 if (new.id,new.owner_kind,new.owner_ref,new.unit) is distinct from (old.id,old.owner_kind,old.owner_ref,old.unit)
  and exists(select 1 from billing.gnc_accounts where billing_account_id=old.id) then raise exception 'posted account identity is immutable' using errcode='22023';end if;
 return new;
end $$;
create or replace function payment_api.billing_ready() returns jsonb language sql stable security definer set search_path=billing,gnucash,payment,pg_catalog,pg_temp as $$
 select jsonb_build_object('ok',coalesce((select writer='gnucash-sql-serializable' from billing.gnc_book_control),false)
  and to_regclass('gnucash.transactions') is not null and to_regclass('billing.gnc_transfer_refs') is not null
  and to_regclass('billing.services') is not null and to_regclass('payment.payments') is not null)
$$;
create function billing.gnc_transfer_valid(p_transfer uuid) returns boolean language sql stable security definer set search_path=billing,gnucash,pg_catalog,pg_temp as $$
 select coalesce((select t.currency_guid=u.commodity_guid and t.guid=r.transaction_guid and exists(select 1 from gnucash.slots z where z.obj_guid=t.guid and z.name='biziops:transfer-id' and z.string_val=r.transfer_id::text)
  and (select count(*) from gnucash.splits s where s.tx_guid=t.guid)=2
  and exists(select 1 from gnucash.splits s where s.tx_guid=t.guid and s.account_guid=(select account_guid from billing.gnc_accounts where billing_account_id=r.debit_billing_account_id) and s.quantity_num=r.amount and s.value_num=r.amount and s.quantity_denom=c.fraction and s.value_denom=c.fraction)
  and exists(select 1 from gnucash.splits s where s.tx_guid=t.guid and s.account_guid=(select account_guid from billing.gnc_accounts where billing_account_id=r.credit_billing_account_id) and s.quantity_num=-r.amount and s.value_num=-r.amount and s.quantity_denom=c.fraction and s.value_denom=c.fraction)
  and exists(select 1 from gnucash.slots s where s.obj_guid=t.guid and s.name='biziops:source-ref' and s.string_val=r.source_ref)
 from billing.gnc_transfer_refs r join gnucash.transactions t on t.guid=r.transaction_guid
 join billing.accounts a on a.id=r.debit_billing_account_id join billing.gnc_units u on u.unit=a.unit join gnucash.commodities c on c.guid=u.commodity_guid where r.transfer_id=p_transfer),false)
$$;
create or replace function payment_api.credit_reconcile(p_actor uuid,p_tenants text[],p_wallet uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='repeatable read' set search_path=billing,gnucash,pg_catalog,pg_temp as $$
declare expected numeric;actual bigint;missing bigint;
begin
 if not billing.can_use(p_wallet,p_actor,p_tenants) then raise exception 'wallet access denied' using errcode='42501';end if;
 select coalesce(sum(case when credit_billing_account_id=p_wallet then amount else -amount end),0),count(*) filter(where not billing.gnc_transfer_valid(transfer_id)) into expected,missing from billing.gnc_transfer_refs where p_wallet in(debit_billing_account_id,credit_billing_account_id);
 actual:=billing.gnc_balance(p_wallet);
 return jsonb_build_object('wallet_id',p_wallet,'unit',(select unit from billing.accounts where id=p_wallet),'journal_balance',expected,'ledger_balance',actual,'difference',actual-expected,'balanced',actual=expected and missing=0,'missing_transfers',missing);
end $$;
create or replace function payment_api.funds_pool_read(p_actor uuid,p_tenants text[],p_pool uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='repeatable read' set search_path=billing,gnucash,pg_catalog,pg_temp as $$
declare pool billing.funds_pools;account record;actual bigint;expected numeric;missing bigint;items jsonb:='[]'::jsonb;balanced boolean:=true;
begin
 select * into strict pool from billing.funds_pools where id=p_pool;
 if not billing.can_use(pool.owner_account_id,p_actor,p_tenants) then raise exception 'pool access denied' using errcode='42501';end if;
 for account in select f.account_id,f.unit,u.minor_scale from billing.funds_pool_accounts f join billing.credit_units u using(unit) where f.pool_id=p_pool order by f.unit loop
  actual:=billing.gnc_balance(account.account_id);
  select coalesce(sum(case when credit_billing_account_id=account.account_id then amount else -amount end),0),count(*) filter(where not billing.gnc_transfer_valid(transfer_id)) into expected,missing from billing.gnc_transfer_refs where account.account_id in(debit_billing_account_id,credit_billing_account_id);
  balanced:=balanced and actual=expected and missing=0;
  items:=items||jsonb_build_array(jsonb_build_object('account_id',account.account_id,'unit',account.unit,'minor_scale',account.minor_scale,'balance_atoms',actual,'journal_balance_atoms',expected,'difference_atoms',actual-expected,'balanced',actual=expected and missing=0,'missing_transfers',missing));
 end loop;
 return jsonb_build_object('pool',to_jsonb(pool),'accounts',items,'balanced',balanced,'external_cash_exchange_enabled',false);
end $$;
create function billing.gnc_account_created() returns trigger language plpgsql security definer set search_path=billing,gnucash,pg_catalog,pg_temp as $$
begin perform billing.ensure_gnc_account(new.id);return new;end $$;
create trigger native_credit_account_created after insert on billing.accounts for each row execute function billing.gnc_account_created();
revoke all on function billing.gnc_account_created() from public;
-- All native ledger objects are append-only. Corrections use linked new posts.
create function billing.gnc_immutable() returns trigger language plpgsql as $$ begin raise exception 'posted native ledger is append-only' using errcode='55000';end $$;
create trigger native_transactions_immutable before update or delete on gnucash.transactions for each row execute function billing.gnc_immutable();
create trigger native_splits_immutable before update or delete on gnucash.splits for each row execute function billing.gnc_immutable();
create trigger native_slots_immutable before update or delete on gnucash.slots for each row execute function billing.gnc_immutable();
create trigger native_refs_immutable before update or delete on billing.gnc_transfer_refs for each row execute function billing.gnc_immutable();
create trigger native_accounts_immutable before update or delete on gnucash.accounts for each row execute function billing.gnc_immutable();
create trigger native_units_immutable before update or delete on gnucash.commodities for each row execute function billing.gnc_immutable();
create function billing.gnc_check_post() returns trigger language plpgsql security definer set search_path=billing,gnucash,pg_catalog,pg_temp as $$
declare tx text;transfer uuid;
begin
 if tg_table_name='transactions' then tx:=new.guid;elsif tg_table_name='splits' then tx:=new.tx_guid;else tx:=new.transaction_guid;end if;
 select transfer_id into transfer from billing.gnc_transfer_refs where transaction_guid=tx;
 if transfer is null or not billing.gnc_transfer_valid(transfer) then raise exception 'native posting integrity mismatch' using errcode='23514';end if;
 return null;
end $$;
create constraint trigger native_transaction_check after insert on gnucash.transactions deferrable initially deferred for each row execute function billing.gnc_check_post();
create constraint trigger native_split_check after insert on gnucash.splits deferrable initially deferred for each row execute function billing.gnc_check_post();
create constraint trigger native_source_check after insert on billing.gnc_transfer_refs deferrable initially deferred for each row execute function billing.gnc_check_post();
-- Old journal/index and extension writes are retained only as frozen evidence.
alter table billing.omni_transfer_refs set schema billing_legacy;
alter table billing.omni_accounts set schema billing_legacy;
alter table billing.omni_ledgers set schema billing_legacy;
create function billing_legacy.retired() returns trigger language plpgsql as $$ begin raise exception 'legacy writer retired; retry current native ledger' using errcode='40001';end $$;
create trigger legacy_refs_retired before insert or update or delete on billing_legacy.omni_transfer_refs for each row execute function billing_legacy.retired();
create trigger legacy_accounts_retired before insert or update or delete on billing_legacy.omni_accounts for each row execute function billing_legacy.retired();
create trigger legacy_units_retired before insert or update or delete on billing_legacy.omni_ledgers for each row execute function billing_legacy.retired();
create trigger legacy_extension_retired before insert or update or delete on omni_ledger.transfers for each row execute function billing_legacy.retired();
revoke insert,update,delete on all tables in schema omni_ledger from re8ch_billing_owner;
revoke insert,update,delete on all tables in schema billing_legacy from re8ch_billing_owner;
drop function billing.omni_post(text,text,uuid,uuid,bigint);
drop function billing.omni_balance(uuid);
drop function billing.ensure_omni_account(uuid);
update billing.gnc_book_control set writer='gnucash-sql-serializable',cutover_at=now();
do $$ declare r record;begin
 for r in select p.oid::regprocedure obj from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='billing' and p.proname like 'gnc_%' loop execute format('alter function %s owner to re8ch_billing_owner',r.obj);end loop;
end $$;
alter sequence billing.gnc_post_sequence owner to re8ch_billing_owner;
revoke all on sequence billing.gnc_post_sequence from public;
revoke all on function billing.gnc_transfer_valid(uuid),billing.gnc_check_post(),billing.gnc_immutable() from public;
-- Every live RPC must now be independent of the retired ledger schema.
do $$ begin
 if exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('billing','payment_api') and p.prosrc~'(billing\.(omni_|ensure_omni)|omni_ledger\.)') then raise exception 'active legacy ledger dependency remains';end if;
 if exists(select 1 from billing.gnc_transfer_refs where not billing.gnc_transfer_valid(transfer_id)) then raise exception 'imported native source integrity mismatch';end if;
end $$;
notify pgrst,'reload schema';
commit;
