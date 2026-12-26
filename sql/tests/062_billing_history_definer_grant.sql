begin;
do $$
begin
  if not has_table_privilege('supabase_admin','billing.omni_transfer_refs','SELECT') then
    raise exception 'billing history definer cannot read OmniLedger transfers';
  end if;
end $$;
rollback;
