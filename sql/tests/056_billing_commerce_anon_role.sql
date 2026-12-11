do $$
begin
  if not exists(select 1 from pg_roles where rolname='billing_commerce_anon') then
    raise exception 'billing anonymous role missing';
  end if;
  if not pg_has_role('re8ch_commerce_pgrst','billing_commerce_anon','SET') then
    raise exception 'PostgREST login cannot set billing anonymous role';
  end if;
end $$;
