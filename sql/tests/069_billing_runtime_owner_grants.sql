do $$
declare v_owner name;
begin
  select pg_get_userbyid(p.proowner) into v_owner
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='payment_api' and p.proname='billing_wallet_history';

  if v_owner<>'supabase_admin' then
    raise exception 'unexpected billing_wallet_history owner: %',v_owner;
  end if;
  if not has_table_privilege(v_owner,'billing.omni_transfer_refs','select') then
    raise exception 'billing wallet history owner lacks transfer history read access';
  end if;
end $$;
