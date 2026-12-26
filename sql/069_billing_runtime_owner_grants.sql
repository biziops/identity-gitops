begin;

-- billing_wallet_history is SECURITY DEFINER and must execute as a role that
-- can read the OmniLedger transfer reference table. Database restores can
-- preserve the function while assigning it to a role without that grant.
do $$
declare v_owner name;
begin
  select pg_get_userbyid(p.proowner) into v_owner
  from pg_proc p
  join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='payment_api'
    and p.proname='billing_wallet_history'
    and pg_get_function_identity_arguments(p.oid)='p_account uuid, p_actor uuid, p_tenants text[], p_limit integer';

  if v_owner is null then
    raise exception 'payment_api.billing_wallet_history is missing';
  end if;

  if not has_table_privilege(v_owner,'billing.omni_transfer_refs','select') then
    if exists(select 1 from pg_roles where rolname='supabase_admin')
      and has_table_privilege('supabase_admin','billing.omni_transfer_refs','select') then
      alter function payment_api.billing_wallet_history(uuid,uuid,text[],integer)
        owner to supabase_admin;
      v_owner := 'supabase_admin';
    else
      raise exception 'no eligible owner can read billing.omni_transfer_refs';
    end if;
  end if;

  if not has_table_privilege(v_owner,'billing.omni_transfer_refs','select') then
    raise exception 'billing_wallet_history owner % cannot read transfer history',v_owner;
  end if;
end $$;

notify pgrst,'reload schema';
commit;
