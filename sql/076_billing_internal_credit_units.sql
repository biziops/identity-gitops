-- Internal Credit units have separate OmniLedger ledgers. Cash is pool custody,
-- never a service price or an ordinary transfer across ledgers.
begin transaction isolation level serializable;

create table billing.credit_units (
  unit text primary key check(unit ~ '^[A-Z][A-Z0-9_]{2,31}$'),
  minor_scale integer not null check(minor_scale between 0 and 9),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
insert into billing.credit_units(unit,minor_scale) values('CREDITS',0);
alter table billing.accounts drop constraint accounts_unit_check;
alter table billing.omni_ledgers drop constraint omni_ledgers_unit_check;
alter table billing.accounts add foreign key(unit) references billing.credit_units(unit);
alter table billing.omni_ledgers add foreign key(unit) references billing.credit_units(unit);

create or replace function billing.ensure_omni_account(p_account uuid)
returns uuid language plpgsql security definer set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare a billing.accounts; mapped uuid; ledger uuid;
begin
  select * into strict a from billing.accounts where id=p_account for update;
  select omni_account_id into mapped from billing.omni_accounts where billing_account_id=a.id;
  if found then return mapped; end if;
  select ledger_id into strict ledger from billing.omni_ledgers where unit=a.unit;
  insert into omni_ledger.accounts(ledger_id,debits_allowed_to_exceed_credits,credits_allowed_to_exceed_debits)
    select id,a.owner_kind='system' and a.owner_ref='issuance',not(a.owner_kind='system' and a.owner_ref='issuance')
    from omni_ledger.ledgers where id::uuid=ledger returning id::uuid into mapped;
  insert into billing.omni_accounts(billing_account_id,omni_account_id) values(a.id,mapped);
  return mapped;
end $$;

create or replace function billing.omni_post(p_kind text,p_source_ref text,p_from uuid,p_to uuid,p_amount bigint)
returns uuid language plpgsql security definer set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare old billing.omni_transfer_refs; debit uuid; credit uuid; transfer uuid; a text; b text;
begin
  if current_setting('transaction_isolation')<>'serializable' then
    raise exception 'serializable transaction required' using errcode='25001'; end if;
  if p_kind not in ('purchase','refund','reserve','settle','release','usage','adjustment')
    or nullif(trim(p_source_ref),'') is null or p_from is null or p_to is null or p_from=p_to
    or p_amount is null or p_amount<=0 then raise exception 'invalid transfer' using errcode='22023'; end if;
  select unit into strict a from billing.accounts where id=p_from;
  select unit into strict b from billing.accounts where id=p_to;
  if a<>b then raise exception 'cross-unit transfer requires a funds pool exchange' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('billing-omni:'||p_source_ref,0));
  select * into old from billing.omni_transfer_refs where source_ref=p_source_ref;
  if found then
    if old.kind<>p_kind or old.debit_billing_account_id<>p_from or old.credit_billing_account_id<>p_to or old.amount<>p_amount then
      raise exception 'transfer idempotency conflict' using errcode='23505'; end if;
    return old.transfer_id;
  end if;
  -- Stable ordering avoids lock inversions between wallet and pool operations.
  perform id from billing.accounts where id in(p_from,p_to) order by id for update;
  if not exists(select 1 from billing.accounts where id=p_from and owner_kind='system' and owner_ref='issuance')
    and billing.omni_balance(p_from)<p_amount then
    raise exception 'insufficient Credit balance' using errcode='P0001'; end if;
  if billing.omni_balance(p_to)::numeric+p_amount>9223372036854775807
    or billing.omni_balance(p_from)::numeric-p_amount<(-9223372036854775808)::numeric then
    raise exception 'Credit balance exceeds signed bigint range' using errcode='22003'; end if;
  debit:=billing.ensure_omni_account(p_from); credit:=billing.ensure_omni_account(p_to);
  insert into omni_ledger.transfers(debit_account_id,credit_account_id,amount)
    select d.id,c.id,p_amount from omni_ledger.accounts d,omni_ledger.accounts c
    where d.id::uuid=debit and c.id::uuid=credit returning id::uuid into transfer;
  insert into billing.omni_transfer_refs(source_ref,kind,transfer_id,debit_billing_account_id,credit_billing_account_id,amount)
    values(p_source_ref,p_kind,transfer,p_from,p_to,p_amount);
  return transfer;
end $$;


create function billing.guard_account_identity() returns trigger language plpgsql
set search_path=billing,pg_catalog,pg_temp as $$
begin
 if (new.id,new.owner_kind,new.owner_ref,new.unit) is distinct from (old.id,old.owner_kind,old.owner_ref,old.unit)
   and exists(select 1 from billing.omni_accounts where billing_account_id=old.id) then
  raise exception 'posted account identity is immutable' using errcode='22023'; end if;
 return new;
end $$;
create trigger credit_account_identity_immutable before update of id,owner_kind,owner_ref,unit on billing.accounts
for each row execute function billing.guard_account_identity();

create function payment_api.credit_unit_register(p_unit text,p_minor_scale integer)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare ledger uuid; old billing.credit_units;
begin
  perform pg_advisory_xact_lock(hashtextextended('credit-unit:'||p_unit,0));
  select * into old from billing.credit_units where unit=p_unit;
  if found then
    if old.minor_scale<>p_minor_scale then raise exception 'unit scale is immutable' using errcode='23505'; end if;
    return to_jsonb(old);
  end if;
  insert into billing.credit_units(unit,minor_scale) values(p_unit,p_minor_scale) returning * into old;
  insert into omni_ledger.ledgers default values returning id::uuid into ledger;
  insert into billing.omni_ledgers(unit,ledger_id) values(p_unit,ledger);
  return to_jsonb(old);
end $$;

create function payment_api.credit_wallet_ensure(p_actor uuid,p_tenants text[],p_owner_kind text,p_owner_ref text,p_unit text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=billing,pg_catalog,pg_temp as $$
declare a billing.accounts;
begin
  if not ((p_owner_kind='personal' and p_owner_ref=p_actor::text) or
    (p_owner_kind='organization' and p_owner_ref=any(coalesce(p_tenants,array[]::text[])))) then
    raise exception 'wallet owner denied' using errcode='42501'; end if;
  if not exists(select 1 from billing.credit_units where unit=p_unit and active) then
    raise exception 'unknown Credit unit' using errcode='22023'; end if;
  insert into billing.accounts(owner_kind,owner_ref,unit) values(p_owner_kind,p_owner_ref,p_unit)
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select * into strict a from billing.accounts where owner_kind=p_owner_kind and owner_ref=p_owner_ref and unit=p_unit;
  return jsonb_build_object('id',a.id,'owner_kind',a.owner_kind,'owner_ref',a.owner_ref,'unit',a.unit,'balance',billing.omni_balance(a.id));
end $$;

create function payment_api.credit_wallet_read(p_actor uuid,p_tenants text[],p_wallet uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='serializable' set search_path=billing,pg_catalog,pg_temp as $$
declare a billing.accounts;
begin
  if not billing.can_use(p_wallet,p_actor,p_tenants) then raise exception 'wallet access denied' using errcode='42501'; end if;
  select * into strict a from billing.accounts where id=p_wallet;
  return jsonb_build_object('id',a.id,'owner_kind',a.owner_kind,'owner_ref',a.owner_ref,'unit',a.unit,'balance',billing.omni_balance(a.id));
end $$;

create table billing.funds_pools (
  id uuid primary key default gen_random_uuid(), owner_account_id uuid not null references billing.accounts(id),
  name text not null check(length(name) between 1 and 120), created_at timestamptz not null default now(), unique(owner_account_id,name)
);
create table billing.funds_pool_accounts (
  pool_id uuid not null references billing.funds_pools(id), unit text not null references billing.credit_units(unit),
  account_id uuid not null unique references billing.accounts(id), primary key(pool_id,unit)
);
create table billing.credit_exchange_quotes (
  id uuid primary key default gen_random_uuid(), pool_id uuid not null references billing.funds_pools(id),
  from_unit text not null references billing.credit_units(unit), to_unit text not null references billing.credit_units(unit),
  numerator bigint not null check(numerator>0), denominator bigint not null check(denominator>0),
  expires_at timestamptz not null, created_at timestamptz not null default now(), check(from_unit<>to_unit)
);
create table billing.credit_exchanges (
  id uuid primary key default gen_random_uuid(), actor uuid not null, idempotency_key text not null,
  quote_id uuid not null references billing.credit_exchange_quotes(id),
  from_account uuid not null references billing.accounts(id), to_account uuid not null references billing.accounts(id),
  amount_in bigint not null check(amount_in>0), amount_out bigint not null check(amount_out>0),
  debit_transfer uuid not null, credit_transfer uuid not null, created_at timestamptz not null default now(),
  unique(actor,idempotency_key)
);
-- This is custody evidence only. It cannot credit a wallet or be called by a
-- measurement writer. The funds operator must verify external evidence first.
create table billing.pool_cash_evidence (
  pool_id uuid not null references billing.funds_pools(id), provider_ref text not null,
  currency text not null check(currency ~ '^[A-Z]{3}$'), amount_minor bigint not null check(amount_minor>0),
  direction text not null check(direction in ('in','out')),
  evidence_sha256 text not null check(evidence_sha256 ~ '^[0-9a-f]{64}$'),
  recorded_at timestamptz not null default now(), primary key(pool_id,provider_ref)
);

create function payment_api.funds_pool_create(p_actor uuid,p_tenants text[],p_owner_account uuid,p_name text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=billing,pg_catalog,pg_temp as $$
declare result billing.funds_pools;
begin
  if not billing.can_use(p_owner_account,p_actor,p_tenants) then raise exception 'pool owner denied' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('pool:'||p_owner_account||':'||p_name,0));
  select * into result from billing.funds_pools where owner_account_id=p_owner_account and name=p_name;
  if found then return to_jsonb(result); end if;
  insert into billing.funds_pools(owner_account_id,name) values(p_owner_account,p_name) returning * into result;
  return to_jsonb(result);
end $$;

create function billing.pool_account(p_pool uuid,p_unit text)
returns uuid language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare account uuid;
begin
  perform id from billing.funds_pools where id=p_pool for update;
  if not found then raise exception 'unknown pool' using errcode='22023'; end if;
  select account_id into account from billing.funds_pool_accounts where pool_id=p_pool and unit=p_unit;
  if found then return account; end if;
  insert into billing.accounts(owner_kind,owner_ref,unit) values('system','funds-pool:'||p_pool,p_unit) returning id into account;
  insert into billing.funds_pool_accounts values(p_pool,p_unit,account);
  return account;
end $$;

create function payment_api.funds_pool_deposit(p_actor uuid,p_tenants text[],p_pool uuid,p_wallet uuid,p_amount bigint,p_key text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=billing,pg_catalog,pg_temp as $$
declare unit text; account uuid; transfer uuid;
begin
  if not billing.can_use(p_wallet,p_actor,p_tenants) then raise exception 'wallet access denied' using errcode='42501'; end if;
  if p_key is null or length(p_key) not between 8 and 100 then raise exception 'invalid idempotency key' using errcode='22023'; end if;
  select a.unit into strict unit from billing.accounts a where id=p_wallet;
  account:=billing.pool_account(p_pool,unit);
  transfer:=billing.omni_post('adjustment','pool-deposit:'||p_pool||':'||p_actor||':'||p_key,p_wallet,account,p_amount);
  return jsonb_build_object('transfer_id',transfer,'unit',unit,'amount',p_amount);
end $$;

create function payment_api.credit_exchange_quote(p_actor uuid,p_tenants text[],p_pool uuid,p_from text,p_to text,p_numerator bigint,p_denominator bigint,p_expires timestamptz)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=billing,pg_catalog,pg_temp as $$
declare pool billing.funds_pools; result billing.credit_exchange_quotes;
begin
  select * into strict pool from billing.funds_pools where id=p_pool;
  if not billing.can_use(pool.owner_account_id,p_actor,p_tenants) then raise exception 'pool owner denied' using errcode='42501'; end if;
  if p_expires<=now() or p_expires>now()+interval '1 day' then raise exception 'invalid quote expiry' using errcode='22023'; end if;
  insert into billing.credit_exchange_quotes(pool_id,from_unit,to_unit,numerator,denominator,expires_at)
    values(p_pool,p_from,p_to,p_numerator,p_denominator,p_expires) returning * into result;
  return to_jsonb(result)||jsonb_build_object('rounding','floor');
end $$;

create function payment_api.credit_exchange_execute(p_actor uuid,p_tenants text[],p_quote uuid,p_from_account uuid,p_to_account uuid,p_amount bigint,p_key text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=billing,pg_catalog,pg_temp as $$
declare quote billing.credit_exchange_quotes; old billing.credit_exchanges; incoming uuid; outgoing uuid;
  amount_out bigint; debit uuid; credit uuid; result billing.credit_exchanges;
begin
  if not billing.can_use(p_from_account,p_actor,p_tenants) or not billing.can_use(p_to_account,p_actor,p_tenants) then
    raise exception 'wallet access denied' using errcode='42501'; end if;
  if p_amount is null or p_amount<=0 or p_key is null or length(p_key) not between 8 and 100 then raise exception 'invalid exchange' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('exchange:'||p_actor||':'||p_key,0));
  select * into old from billing.credit_exchanges where actor=p_actor and idempotency_key=p_key;
  if found then
    if old.quote_id<>p_quote or old.from_account<>p_from_account or old.to_account<>p_to_account or old.amount_in<>p_amount then
      raise exception 'exchange idempotency conflict' using errcode='23505'; end if;
    return to_jsonb(old);
  end if;
  select * into strict quote from billing.credit_exchange_quotes where id=p_quote;
  if quote.expires_at<=now() then raise exception 'exchange quote expired' using errcode='22023'; end if;
  if (select unit from billing.accounts where id=p_from_account)<>quote.from_unit or
     (select unit from billing.accounts where id=p_to_account)<>quote.to_unit then
    raise exception 'exchange unit mismatch' using errcode='22023'; end if;
  amount_out:=floor(p_amount::numeric*quote.numerator/quote.denominator)::bigint;
  if amount_out<=0 then raise exception 'exchange rounds to zero' using errcode='22023'; end if;
  incoming:=billing.pool_account(quote.pool_id,quote.from_unit); outgoing:=billing.pool_account(quote.pool_id,quote.to_unit);
  debit:=billing.omni_post('adjustment','exchange:'||p_actor||':'||p_key||':in',p_from_account,incoming,p_amount);
  credit:=billing.omni_post('adjustment','exchange:'||p_actor||':'||p_key||':out',outgoing,p_to_account,amount_out);
  insert into billing.credit_exchanges(actor,idempotency_key,quote_id,from_account,to_account,amount_in,amount_out,debit_transfer,credit_transfer)
    values(p_actor,p_key,p_quote,p_from_account,p_to_account,p_amount,amount_out,debit,credit) returning * into result;
  return to_jsonb(result);
end $$;

create function payment_api.credit_reconcile(p_actor uuid,p_tenants text[],p_wallet uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='serializable' set search_path=billing,omni_ledger,pg_catalog,pg_temp as $$
declare expected numeric; actual bigint;
begin
  if not billing.can_use(p_wallet,p_actor,p_tenants) then raise exception 'wallet access denied' using errcode='42501'; end if;
  select coalesce(sum(case when credit_billing_account_id=p_wallet then amount else -amount end),0) into expected
    from billing.omni_transfer_refs where p_wallet in(debit_billing_account_id,credit_billing_account_id);
  actual:=billing.omni_balance(p_wallet);
  return jsonb_build_object('wallet_id',p_wallet,'unit',(select unit from billing.accounts where id=p_wallet),
    'journal_balance',expected,'ledger_balance',actual,'difference',actual-expected,'balanced',actual=expected,
    'missing_transfers',(select count(*) from billing.omni_transfer_refs r left join omni_ledger.transfers t on t.id::uuid=r.transfer_id
      where p_wallet in(r.debit_billing_account_id,r.credit_billing_account_id) and t.id is null));
end $$;

-- Business RPC definers own their private objects, without database superuser authority.
do $$ declare object record; begin
 for object in select c.oid::regclass identity from pg_class c join pg_namespace n on n.oid=c.relnamespace
   where n.nspname='billing' and c.relkind='r' loop
   execute format('alter table %s owner to re8ch_billing_owner',object.identity);
 end loop;
 for object in select p.oid::regprocedure identity from pg_proc p join pg_namespace n on n.oid=p.pronamespace
   where (n.nspname='billing') or (n.nspname='payment_api' and p.proname~'^(credit_|funds_pool_)') loop
   execute format('alter function %s owner to re8ch_billing_owner',object.identity);
 end loop;
end $$;
grant usage on schema billing,omni_ledger to re8ch_billing_owner;
-- OmniLedger transfer triggers maintain private balance slots as the definer.
grant select,insert,update on omni_ledger.account_balance_slots to re8ch_billing_owner;
grant select on omni_ledger.account_balances,omni_ledger.accounting_balances to re8ch_billing_owner;
grant select,insert on omni_ledger.ledgers,omni_ledger.accounts,omni_ledger.transfers to re8ch_billing_owner;

revoke all on all tables in schema billing from public;
revoke all on all functions in schema billing from public;
revoke all on all functions in schema payment_api from public;
-- Currency creation is a funds-operator capability, never ordinary account authority.
grant usage on schema payment_api to service_role;
grant execute on function payment_api.credit_unit_register(text,integer) to service_role;
grant execute on function payment_api.credit_wallet_ensure(uuid,text[],text,text,text),
  payment_api.funds_pool_create(uuid,text[],uuid,text),
  payment_api.funds_pool_deposit(uuid,text[],uuid,uuid,bigint,text),
  payment_api.credit_exchange_quote(uuid,text[],uuid,text,text,bigint,bigint,timestamptz),
  payment_api.credit_exchange_execute(uuid,text[],uuid,uuid,uuid,bigint,text) to payment_app_rw;
grant execute on function payment_api.credit_wallet_read(uuid,text[],uuid),payment_api.credit_reconcile(uuid,text[],uuid) to payment_app_ro;
notify pgrst,'reload schema';
commit;
