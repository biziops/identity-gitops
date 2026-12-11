-- Apply to re8ch_identity as its migration owner. This migration is inert until
-- a dedicated client is bound and GoTrue's custom access-token hook is enabled.
begin;
create table if not exists auth.cimd_client_bindings (
  client_id uuid primary key references auth.oauth_clients(id) on delete cascade,
  metadata_url text not null unique check (metadata_url ~ '^https://[^/?#]+/[^#]*$'),
  resource text not null check (resource ~ '^https://[^/?#]+[^?#]*$'),
  created_at timestamptz not null default now()
);
alter table auth.cimd_client_bindings enable row level security;
revoke all on auth.cimd_client_bindings from public, anon, authenticated;

-- One resource per dedicated UUID prevents resource substitution on code
-- exchange, refresh, and calls made directly to the upstream GoTrue endpoint.
-- This hook never adds groups, roles, tenant membership, or administrator claims.
create or replace function auth.cimd_access_token_hook(event jsonb)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog
as $$
declare
  claims jsonb := event->'claims';
  target text;
begin
  select b.resource into target from auth.cimd_client_bindings b
    where b.client_id::text = claims->>'client_id';
  if target is not null then
    claims := jsonb_set(claims, '{aud}', to_jsonb(target));
  end if;
  return jsonb_build_object('claims', claims);
end;
$$;
revoke all on function auth.cimd_access_token_hook(jsonb) from public, anon, authenticated;
grant usage on schema auth to supabase_auth_admin;
grant execute on function auth.cimd_access_token_hook(jsonb) to supabase_auth_admin;
commit;
