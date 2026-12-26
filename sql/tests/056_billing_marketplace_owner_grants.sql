do $$
begin
  if exists(select 1 from pg_roles where rolname='supabase_admin') then
    if not has_schema_privilege('supabase_admin','omni_ledger','usage') then
      raise exception 'supabase_admin lacks OmniLedger schema usage';
    end if;
    if not has_function_privilege('supabase_admin','billing.ensure_omni_account(uuid)','execute')
      or not has_function_privilege('supabase_admin','billing.omni_balance(uuid)','execute')
      or not has_function_privilege('supabase_admin','billing.omni_post(text,text,uuid,uuid,bigint)','execute') then
      raise exception 'supabase_admin lacks OmniLedger helper execution';
    end if;
  end if;
end $$;
