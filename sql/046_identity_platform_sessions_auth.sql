-- Apply as supabase_auth_admin before 046_identity_platform_sessions.sql.
-- GoTrue owns session tables with RLS enabled. Expose a boolean for the verified
-- request only; SELECT grants alone do not cross this ownership boundary.
begin;
grant usage on schema auth to supabase_admin;
grant references(id) on auth.sessions, auth.users to supabase_admin;
create or replace function auth.platform_session_active()
returns boolean language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  select exists (
    select 1 from auth.sessions s
    where s.id = nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'session_id', '')::uuid
      and s.user_id = nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub', '')::uuid
      and (s.not_after is null or s.not_after > now())
      -- GoTrue v2.196 supports both legacy token rows and HMAC refresh tokens.
      -- HMAC sessions carry the rotation counter on the session itself.
      and ((s.refresh_token_counter is not null and s.refresh_token_hmac_key is not null)
        or exists (select 1 from auth.refresh_tokens r where r.session_id = s.id and not r.revoked))
  )
$$;
alter function auth.platform_session_active() owner to supabase_auth_admin;
revoke all on function auth.platform_session_active() from public, anon, authenticated;
grant execute on function auth.platform_session_active() to supabase_admin;
commit;
