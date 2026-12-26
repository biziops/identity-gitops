-- Target re8ch_billing only, after 049_billing_credit_api.sql.
-- Migration-owner functions only. Load source exports from one frozen snapshot,
-- in identity sequence order, before target payment traffic is enabled.
begin;

create table if not exists billing.legacy_wallet_map (
  source_system text not null check (source_system in ('identity','commerce')),
  legacy_wallet_id uuid not null,
  account_id uuid not null references billing.accounts(id),
  source_balance bigint not null,
  imported_at timestamptz not null default now(),
  primary key(source_system,legacy_wallet_id),
  unique(source_system,account_id)
);
create table if not exists billing.legacy_transaction_map (
  source_system text not null check (source_system in ('identity','commerce')),
  legacy_transaction_id uuid not null,
  billing_transaction_id uuid not null unique references billing.transactions(id),
  legacy_kind text not null,
  legacy_source_ref text not null,
  legacy_sequence bigint,
  legacy_previous_hash bytea,
  legacy_entry_hash bytea,
  legacy_created_at timestamptz not null,
  payment_id uuid,
  imported_at timestamptz not null default now(),
  primary key(source_system,legacy_transaction_id),
  unique(source_system,legacy_sequence),
  check ((source_system='identity' and legacy_sequence is not null and legacy_entry_hash is not null)
    or (source_system='commerce' and legacy_sequence is null and legacy_previous_hash is null
      and legacy_entry_hash is null))
);

create trigger billing_legacy_wallet_map_immutable before update or delete on billing.legacy_wallet_map
  for each row execute function billing.reject_journal_mutation();
create trigger billing_legacy_transaction_map_immutable before update or delete on billing.legacy_transaction_map
  for each row execute function billing.reject_journal_mutation();

create or replace function billing.map_legacy_wallet(p_source text,p_legacy_wallet uuid,
  p_owner_kind text,p_owner_ref text,p_source_balance bigint)
returns uuid language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_account billing.accounts; v_existing billing.legacy_wallet_map;
begin
  if p_source not in ('identity','commerce') or p_legacy_wallet is null or
    p_owner_kind not in ('personal','organization','system') or nullif(trim(p_owner_ref),'') is null
    or p_source_balance is null then raise exception 'invalid legacy wallet'; end if;
  if p_owner_kind='personal' and p_owner_ref<>p_owner_ref::uuid::text then
    raise exception 'noncanonical personal owner'; end if;
  perform pg_advisory_xact_lock(hashtextextended('billing:legacy:wallet:'||p_source||':'||p_legacy_wallet::text,0));
  select * into v_existing from billing.legacy_wallet_map
    where source_system=p_source and legacy_wallet_id=p_legacy_wallet;
  if found then
    select * into v_account from billing.accounts where id=v_existing.account_id;
    if v_account.owner_kind<>p_owner_kind or v_account.owner_ref<>p_owner_ref
      or v_existing.source_balance<>p_source_balance then raise exception 'legacy wallet mapping conflict'; end if;
    return v_existing.account_id;
  end if;
  insert into billing.accounts(owner_kind,owner_ref) values(p_owner_kind,p_owner_ref)
    on conflict(owner_kind,owner_ref,unit) do nothing;
  select * into v_account from billing.accounts where owner_kind=p_owner_kind
    and owner_ref=p_owner_ref and unit='CREDITS' for update;
  if p_owner_kind<>'system' and (v_account.balance<>0 or
    exists(select 1 from billing.entries where account_id=v_account.id) or
    exists(select 1 from billing.legacy_wallet_map where account_id=v_account.id and source_system<>p_source)) then
    raise exception 'overlapping wallet authority: reconcile before import';
  end if;
  insert into billing.legacy_wallet_map(source_system,legacy_wallet_id,account_id,source_balance)
    values(p_source,p_legacy_wallet,v_account.id,p_source_balance);
  return v_account.id;
end $$;

create or replace function billing.import_legacy_transfer(p_source text,p_legacy_transaction uuid,
  p_legacy_kind text,p_legacy_source_ref text,p_from_wallet uuid,p_to_wallet uuid,p_amount bigint,
  p_legacy_sequence bigint default null,p_legacy_previous_hash bytea default null,
  p_legacy_entry_hash bytea default null,p_payment uuid default null,
  p_legacy_created_at timestamptz default null)
returns uuid language plpgsql security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_from uuid; v_to uuid; v_kind text; v_tx uuid; v_last_hash bytea;
  v_existing billing.legacy_transaction_map;
begin
  if p_source not in ('identity','commerce') or p_legacy_transaction is null or p_amount<=0
    or nullif(p_legacy_source_ref,'') is null or p_from_wallet is null or p_to_wallet is null
    or p_from_wallet=p_to_wallet or p_legacy_created_at is null then
    raise exception 'invalid legacy transaction';
  end if;
  if p_source='identity' then
    if p_legacy_sequence is null or p_legacy_entry_hash is null then
      raise exception 'identity journal proof missing'; end if;
    v_kind:=case p_legacy_kind when 'topup' then 'purchase'
      when 'reversal' then 'refund' when 'spend' then 'spend' else null end;
  else
    if p_legacy_sequence is not null or p_legacy_previous_hash is not null
      or p_legacy_entry_hash is not null then
      raise exception 'commerce journal has no sequence proof'; end if;
    v_kind:=case p_legacy_kind when 'purchase' then 'purchase'
      when 'refund' then 'refund' else null end;
  end if;
  if v_kind is null then raise exception 'unsupported legacy transaction kind'; end if;
  perform pg_advisory_xact_lock(hashtextextended('billing:legacy:source:'||p_source,0));
  select * into v_existing from billing.legacy_transaction_map
    where source_system=p_source and legacy_transaction_id=p_legacy_transaction;
  if found then
    if v_existing.legacy_kind<>p_legacy_kind or v_existing.legacy_source_ref<>p_legacy_source_ref or
      v_existing.legacy_sequence is distinct from p_legacy_sequence or
      v_existing.legacy_previous_hash is distinct from p_legacy_previous_hash or
      v_existing.legacy_entry_hash is distinct from p_legacy_entry_hash or
      v_existing.legacy_created_at is distinct from p_legacy_created_at or
      v_existing.payment_id is distinct from p_payment then
      raise exception 'legacy transaction proof conflict'; end if;
  elsif p_source='identity' and p_legacy_sequence <= coalesce((
    select max(legacy_sequence) from billing.legacy_transaction_map where source_system='identity'),0) then
    raise exception 'identity journal out of sequence';
  end if;
  if p_source='identity' then
    if public.digest('re8ch.credits.v1|'||p_legacy_transaction::text||'|'||p_legacy_kind||'|'||
      p_legacy_source_ref||'|'||p_from_wallet::text||'|'||p_to_wallet::text||'|'||
      p_amount::text||'|'||encode(coalesce(p_legacy_previous_hash,''::bytea),'hex'),'sha256')
      <>p_legacy_entry_hash then raise exception 'identity journal hash mismatch'; end if;
    if not found then
      select legacy_entry_hash into v_last_hash from billing.legacy_transaction_map
        where source_system='identity' order by legacy_sequence desc limit 1;
      if p_legacy_previous_hash is distinct from v_last_hash then
        raise exception 'identity journal chain mismatch'; end if;
    end if;
  end if;
  select account_id into v_from from billing.legacy_wallet_map
    where source_system=p_source and legacy_wallet_id=p_from_wallet;
  select account_id into v_to from billing.legacy_wallet_map
    where source_system=p_source and legacy_wallet_id=p_to_wallet;
  if v_from is null or v_to is null then raise exception 'unmapped legacy wallet'; end if;
  v_tx:=billing.post_transfer(v_kind,'legacy:'||p_source||':'||p_legacy_transaction::text,
    v_from,v_to,p_amount,true,p_legacy_created_at);
  if v_existing.billing_transaction_id is not null then
    if v_existing.billing_transaction_id<>v_tx then raise exception 'legacy transaction mapping conflict'; end if;
    return v_tx;
  end if;
  insert into billing.legacy_transaction_map(source_system,legacy_transaction_id,
    billing_transaction_id,legacy_kind,legacy_source_ref,legacy_sequence,
    legacy_previous_hash,legacy_entry_hash,legacy_created_at,payment_id)
    values(p_source,p_legacy_transaction,v_tx,p_legacy_kind,p_legacy_source_ref,
      p_legacy_sequence,p_legacy_previous_hash,p_legacy_entry_hash,p_legacy_created_at,p_payment);
  return v_tx;
end $$;

create or replace function billing.verify_legacy_wallets(p_source text)
returns jsonb language plpgsql stable security definer set search_path=billing,pg_catalog,pg_temp as $$
declare v_result jsonb;
begin
  if p_source not in ('identity','commerce') then raise exception 'invalid source'; end if;
  select jsonb_build_object('source',p_source,'wallets',count(*),
    'owner_wallets',count(*) filter(where a.owner_kind<>'system'),
    'owner_balance_mismatches',count(*) filter(where a.owner_kind<>'system'
      and a.balance is distinct from m.source_balance),
    'owner_source_balance_sum',coalesce(sum(m.source_balance) filter(where a.owner_kind<>'system'),0),
    'owner_target_balance_sum',coalesce(sum(a.balance) filter(where a.owner_kind<>'system'),0),
    'transactions',(select count(*) from billing.legacy_transaction_map where source_system=p_source))
    into v_result from billing.legacy_wallet_map m join billing.accounts a on a.id=m.account_id
    where m.source_system=p_source;
  return v_result;
end $$;

revoke all on all tables in schema billing from public;
revoke all on all functions in schema billing from public;
commit;
