-- Apply only to re8ch_billing after 053_billing_commerce_pgrst_login.sql.
--
-- The cluster-global commerce_anon role is owned outside this database's
-- migration authority, so supabase_admin cannot delegate it. Create a
-- billing-specific anonymous role that this migration authority owns instead.
-- The role intentionally receives no schema or function privileges; it only
-- lets PostgREST answer its unauthenticated readiness request without exposing
-- Commerce data or RPCs.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'billing_commerce_anon') then
    create role billing_commerce_anon nologin noinherit;
  end if;
end
$$;

grant billing_commerce_anon to re8ch_commerce_pgrst
  with inherit false, set true;
