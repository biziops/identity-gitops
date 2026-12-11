begin;

-- Supabase keeps existing SECURITY DEFINER RPC ownership when CREATE OR
-- REPLACE refreshes the function body.  Production RPCs owned by
-- supabase_admin therefore need an explicit, narrow path into the new
-- postgres-owned OmniLedger helpers.  Fresh CI databases normally do not
-- expose that ownership split, so keep the repair conditional and idempotent.
do $$
begin
  if exists(select 1 from pg_roles where rolname='supabase_admin') then
    execute 'grant usage on schema omni_ledger to supabase_admin';
    execute 'grant execute on function billing.ensure_omni_account(uuid), '
      'billing.omni_balance(uuid), '
      'billing.omni_post(text,text,uuid,uuid,bigint) to supabase_admin';
  end if;
end $$;

notify pgrst,'reload schema';
commit;
