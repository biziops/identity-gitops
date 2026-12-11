-- Apply to re8ch_identity as supabase_auth_admin after the companion
-- 026_supabase_identity_account_reads.sql. auth.sessions is GoTrue owned.
begin;
create or replace function api.my_sessions()
returns table(
  id uuid, created_at timestamptz, updated_at timestamptz,
  refreshed_at timestamp, not_after timestamptz,
  ip text, user_agent text, active boolean, current boolean,
  duration_seconds bigint
)
language sql stable security definer
set search_path = pg_catalog, pg_temp
as $$
  select s.id, s.created_at, s.updated_at, s.refreshed_at, s.not_after,
    s.ip::text, s.user_agent,
    (s.not_after is null or s.not_after > now()) as active,
    s.id::text = nullif(current_setting('request.jwt.claim.session_id', true), '') as current,
    greatest(0, floor(extract(epoch from (least(coalesce(s.not_after, now()), now()) - s.created_at))))::bigint as duration_seconds
  from auth.sessions s
  where s.user_id = api.current_user_id()
  order by s.created_at desc
  limit 50
$$;
revoke all on function api.my_sessions() from public, anon;
grant execute on function api.my_sessions() to authenticated;
commit;
