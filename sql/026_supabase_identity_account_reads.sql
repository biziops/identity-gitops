-- Apply to re8ch_identity as supabase_admin after 025. This file grants
-- the GoTrue owner CREATE on api only for the companion auth-owner migration.
begin;
grant usage, create on schema api to supabase_auth_admin;
create or replace function api.my_services()
returns table(product text, product_user_id text, created_at timestamptz)
language sql stable security definer
set search_path = pg_catalog, pg_temp
as $$
  select a.product, a.product_user_id, a.created_at
  from core.product_accounts a
  where a.user_id = api.current_user_id()
  order by a.created_at desc
$$;
revoke all on function api.my_services() from public, anon;
grant execute on function api.my_services() to authenticated;
commit;
