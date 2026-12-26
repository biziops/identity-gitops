-- Apply to re8ch_identity as supabase_auth_admin after the 028 prepare file.
-- A live session needs an unrevoked refresh token as well as a valid lifetime.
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
    ((s.not_after is null or s.not_after > now()) and exists (
      select 1 from auth.refresh_tokens r
      where r.session_id = s.id and not r.revoked
    )) as active,
    s.id::text = nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'session_id', '') as current,
    greatest(0, floor(extract(epoch from (least(coalesce(s.not_after, now()), now()) - s.created_at))))::bigint as duration_seconds
  from auth.sessions s
  where s.user_id = api.current_user_id()
  order by s.created_at desc
  limit 50
$$;
revoke all on function api.my_sessions() from public, anon;
grant execute on function api.my_sessions() to authenticated;
commit;
